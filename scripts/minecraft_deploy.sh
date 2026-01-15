#!/bin/bash
set -e

# This is a userdata EC2 script that will run once on instance launch to set up
# a Minecraft server with backup capabilities.

# Variables from Terraform
MC_ROOT="${mc_root_dir}"
MC_BUCKET="${backup_bucket_name}"
JAVA_MX="${minecraft_ram}M"
JAVA_MS="${minecraft_ram}M"
BACKUP_FREQ="${backup_frequency}"  # in minutes
BACKUP_NAME="${backup_name}"
MC_VERSION="latest"
MINECRAFT_JAR="server.jar"

# Install dependencies
rpm -ivh https://corretto.aws/downloads/latest/amazon-corretto-21-aarch64-linux-jdk.rpm || true

yum install -y amazon-cloudwatch-agent jq

# Configure CloudWatch Logs agent
cat > /opt/aws/amazon-cloudwatch-agent/etc/config.json <<CWCONFIG
{
  "logs": {
    "logs_collected": {
      "files": {
        "collect_list": [
          {
            "file_path": "/var/log/cloud-init-output.log",
            "log_group_name": "/minecraft/cloud-init",
            "log_stream_name": "{instance_id}"
          },
          {
            "file_path": "${mc_root_dir}/logs/latest.log",
            "log_group_name": "/minecraft/server",
            "log_stream_name": "{instance_id}",
            "timezone": "UTC"
          }
        ]
      }
    }
  }
}
CWCONFIG

# Start CloudWatch agent
/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config \
  -m ec2 \
  -s \
  -c file:/opt/aws/amazon-cloudwatch-agent/etc/config.json


# Create minecraft user
adduser minecraft

# Create Minecraft root directory
mkdir -p $MC_ROOT
chown minecraft:minecraft $MC_ROOT

# Create backup script
cat > $MC_ROOT/minecraft_backup.sh <<'BACKUPSCRIPT'
#!/bin/bash
export PATH=/usr/local/bin:/usr/bin:/bin
export HOME=/home/minecraft
export AWS_DEFAULT_REGION=us-east-2

exec >> $MC_ROOT/logs/backup.log 2>&1
echo "=== Backup started at $(date) ==="

BACKUP_FILE="/tmp/minecraft-backup-${BACKUP_NAME}-$(date +%Y%m%d-%H%M%S).tar.gz"
S3_BACKUP_PREFIX="s3://$MC_BUCKET/backups/$BACKUP_NAME"
cd $MC_ROOT || exit 1
echo "Creating tar: $BACKUP_FILE"

tar --ignore-failed-read --warning=no-file-changed \
    -czf "$BACKUP_FILE" --exclude="*.log" .

echo "Tar exit code: $?"

if [ ! -f "$BACKUP_FILE" ]; then
  echo "ERROR: Backup file not created"
  exit 1
fi

echo "Uploading to S3 at $S3_BACKUP_PREFIX ..."
/usr/bin/aws s3 cp "$BACKUP_FILE" "$S3_BACKUP_PREFIX/"
AWS_EXIT=$?
echo "S3 upload exit: $AWS_EXIT"

if [ $AWS_EXIT -eq 0 ]; then
  echo "Upload succeeded"
  rm -f "$BACKUP_FILE"
  echo "Backup file deleted"
else
  echo "S3 upload FAILED"
fi

echo "=== Backup completed at $(date) ==="
BACKUPSCRIPT

chmod +x $MC_ROOT/minecraft_backup.sh
chown minecraft:minecraft $MC_ROOT/minecraft_backup.sh

# Create logs directory
mkdir -p $MC_ROOT/logs
chown minecraft:minecraft $MC_ROOT/logs

# After creating MC_ROOT and before downloading server.jar
# Check if there's a backup in S3 and restore it (scoped to this server's folder)
LATEST_BACKUP=$(aws s3 ls "$S3_BACKUP_PREFIX/" | sort | tail -n 1 | awk '{print $4}')
if [[ -n "$LATEST_BACKUP" ]]; then
  echo "Restoring from backup: $LATEST_BACKUP"
  aws s3 cp "$S3_BACKUP_PREFIX/$LATEST_BACKUP" /tmp/restore.tar.gz
  tar -xzf /tmp/restore.tar.gz -C $MC_ROOT
  rm /tmp/restore.tar.gz
  chown -R minecraft:minecraft $MC_ROOT
fi

# Pre-populate server.properties if it doesn't exist
if [[ ! -f "$MC_ROOT/server.properties" ]]; then
    cat > $MC_ROOT/server.properties <<PROPS
${server_properties}
PROPS
fi

# Pre-populate ops.json if it doesn't exist
if [[ ! -f "$MC_ROOT/ops.json" ]]; then
    cat > $MC_ROOT/ops.json <<OPS
${ops_json}
OPS
fi

# Download server if not in S3
if [[ ! -e "$MC_ROOT/$MINECRAFT_JAR" ]]; then
    wget -O $MC_ROOT/version_manifest.json https://launchermeta.mojang.com/mc/game/version_manifest.json
    MC_VERS=$(jq -r '.["latest"]["release"]' $MC_ROOT/version_manifest.json)
    VERSIONS_URL=$(jq -r '.["versions"][] | select(.id == "'$MC_VERS'") | .url' $MC_ROOT/version_manifest.json)
    SERVER_URL=$(curl -s $VERSIONS_URL | jq -r '.downloads.server.url')
    wget -O $MC_ROOT/$MINECRAFT_JAR $SERVER_URL
fi

# Accept EULA
cat > $MC_ROOT/eula.txt <<EULA
eula=true
EULA

# Create systemd service
cat > /etc/systemd/system/minecraft.service <<SYSTEMD
[Unit]
Description=Minecraft Server
After=network.target

[Service]
Type=simple
User=minecraft
WorkingDirectory=$MC_ROOT
ExecStart=/usr/bin/java -Xmx$JAVA_MX -Xms$JAVA_MS -jar $MINECRAFT_JAR nogui
Restart=on-abort

[Install]
WantedBy=multi-user.target
SYSTEMD

cat > /etc/cron.d/minecraft <<CRON
SHELL=/bin/bash
*/$BACKUP_FREQ * * * * minecraft $MC_ROOT/minecraft_backup.sh
CRON

# Set ownership
chown -R minecraft:minecraft $MC_ROOT

# Install monitor script
wget -O /tmp/deployment.sh https://raw.githubusercontent.com/aws-samples/cost-optimize-minecraft-server-on-ec2/refs/heads/main/deployment.sh
bash /tmp/deployment.sh

# Start service
systemctl daemon-reload
systemctl enable minecraft
systemctl start minecraft
