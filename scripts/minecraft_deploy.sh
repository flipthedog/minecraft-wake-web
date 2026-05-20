#!/bin/bash
set -e

# This is a userdata EC2 script that will run once on instance launch to set up
# a Minecraft server with backup capabilities.

# Variables from Terraform
MC_ROOT="${mc_root_dir}"
MC_BUCKET="${backup_bucket_name}"
JAVA_MX="${minecraft_ram}M"
JAVA_MS="${minecraft_ram}M"
MC_PORT="${mc_port}"
BACKUP_FREQ="${backup_frequency}"  # in minutes
BACKUP_NAME="${backup_name}"
S3_BACKUP_PREFIX="s3://$MC_BUCKET/backups/$BACKUP_NAME"
S3_BACKUP_KEY="$S3_BACKUP_PREFIX/latest.tar.gz"
S3_BACKUP_KEY_TAR="$S3_BACKUP_PREFIX/latest.tar"
S3_BACKUP_PREFIX_KEY="backups/$BACKUP_NAME/"
MINECRAFT_JAR="server.jar"
TECHNIC_SERVER_ZIP_URL="${server_download_url}"

# Install dependencies -- This is for an ARM instance (t4g)
# Forge/Technic modpacks (e.g. 1.12.2) require Java 8.
# Vanilla Minecraft 1.17+ requires Java 17+; recent releases require Java 25.
# Install with package-manager-first fallback so provisioning never silently
# continues without Java.
install_java() {
  local desired_major="$1"
  local rpm_url=""
  local rpm_tmp="/tmp/amazon-corretto-$${desired_major}.rpm"
  local pkgs=()

  if [ "$desired_major" = "8" ]; then
    pkgs=(
      java-1.8.0-amazon-corretto-headless
      java-1.8.0-amazon-corretto
    )
    rpm_url="https://corretto.aws/downloads/latest/amazon-corretto-8-aarch64-linux-jdk.rpm"
  else
    pkgs=(
      java-25-amazon-corretto-headless
      java-25-amazon-corretto
      java-21-amazon-corretto-headless
      java-21-amazon-corretto
      java-17-amazon-corretto-headless
      java-17-amazon-corretto
    )
    rpm_url="https://corretto.aws/downloads/latest/amazon-corretto-25-aarch64-linux-jdk.rpm"
  fi

  for pkg in "$${pkgs[@]}"; do
    if yum install -y "$pkg"; then
      return 0
    fi
  done

  if curl -fsSL --retry 5 --retry-all-errors --retry-delay 2 -o "$rpm_tmp" "$rpm_url"; then
    rpm -Uvh "$rpm_tmp"
    rm -f "$rpm_tmp"
    return 0
  fi

  return 1
}

if [ -n "$TECHNIC_SERVER_ZIP_URL" ]; then
  install_java 8 || { echo "ERROR: failed to install Java 8"; exit 1; }
else
  install_java 25 || { echo "ERROR: failed to install Java runtime for vanilla server"; exit 1; }
fi

JAVA_BIN="$(command -v java || true)"
if [ -z "$JAVA_BIN" ]; then
  JAVA_BIN="$(find /usr/lib/jvm -type f -name java 2>/dev/null | head -1 || true)"
fi
if [ -z "$JAVA_BIN" ]; then
  echo "ERROR: Java installation appears to have succeeded, but no java executable was found"
  exit 1
fi
echo "Java runtime detected at $JAVA_BIN"

yum install -y amazon-cloudwatch-agent jq cronie net-tools unzip

# Configure CloudWatch Logs agent
cat > /opt/aws/amazon-cloudwatch-agent/etc/config.json <<CWCONFIG
{
  "logs": {
    "logs_collected": {
      "files": {
        "collect_list": [
          {
            "file_path": "/var/log/cloud-init-output.log",
            "log_group_name": "${cloudwatch_log_group_init}",
            "log_stream_name": "{instance_id}"
          },
          {
            "file_path": "${mc_root_dir}/logs/latest.log",
            "log_group_name": "${cloudwatch_log_group_srv}",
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


# Create minecraft user (idempotent)
if ! id -u minecraft >/dev/null 2>&1; then
  adduser minecraft
fi

# Create Minecraft root directory
mkdir -p $MC_ROOT
chown minecraft:minecraft $MC_ROOT

# Create backup script at $MC_ROOT/minecraft_backup.sh
cat > $MC_ROOT/minecraft_backup.sh <<'BACKUPSCRIPT'
#!/bin/bash
set -e

export PATH=/usr/local/bin:/usr/bin:/bin
export HOME=/home/minecraft
export AWS_DEFAULT_REGION=${aws_region}

MC_ROOT="${mc_root_dir}"
MC_BUCKET="${backup_bucket_name}"
BACKUP_NAME="${backup_name}"
S3_BACKUP_PREFIX="s3://$MC_BUCKET/backups/$BACKUP_NAME"
S3_BACKUP_KEY="$S3_BACKUP_PREFIX/latest.tar.gz"
LOCK_FILE="/tmp/minecraft-backup-$BACKUP_NAME.lock"

TAR_TIMEOUT="1200"
UPLOAD_TIMEOUT="900"

exec >> $MC_ROOT/logs/backup.log 2>&1
echo "=== Backup started at $(date) ==="

exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  echo "Another backup is already running; skipping"
  exit 0
fi

BACKUP_FILE="/tmp/minecraft-backup-$BACKUP_NAME-$(date +%Y%m%d-%H%M%S).tar.gz"
S3_TIMESTAMP_KEY="$S3_BACKUP_PREFIX/$(basename "$BACKUP_FILE")"

cd $MC_ROOT || exit 1
# Back up only mutable game state to keep IO/CPU low on small instances.
backup_targets=()

for path in world world_nether world_the_end config \
  server.properties ops.json whitelist.json banned-ips.json banned-players.json \
  usercache.json eula.txt; do
  if [ -e "$path" ]; then
    backup_targets+=("$path")
  fi
done

if [ $${#backup_targets[@]} -eq 0 ]; then
  echo "ERROR: No backup targets found"
  exit 1
fi

if ! timeout "$TAR_TIMEOUT" ionice -c3 nice -n 19 \
  tar --ignore-failed-read --warning=no-file-changed \
  --use-compress-program='gzip -1' \
  -cf "$BACKUP_FILE" "$${backup_targets[@]}"; then
  echo "ERROR: Tar creation timed out or failed"
  rm -f "$BACKUP_FILE"
  exit 1
fi

if [ ! -s "$BACKUP_FILE" ]; then
  echo "ERROR: Backup file not created or empty"
  exit 1
fi

timeout "$UPLOAD_TIMEOUT" ionice -c3 nice -n 19 /usr/bin/aws s3 cp "$BACKUP_FILE" "$S3_TIMESTAMP_KEY" \
  && timeout "$UPLOAD_TIMEOUT" ionice -c3 nice -n 19 /usr/bin/aws s3 cp "$BACKUP_FILE" "$S3_BACKUP_KEY" \
  && echo "Upload succeeded" \
  || { echo "S3 upload FAILED"; rm -f "$BACKUP_FILE"; exit 1; }

rm -f "$BACKUP_FILE"
echo "=== Backup completed at $(date) ==="
BACKUPSCRIPT

chmod +x $MC_ROOT/minecraft_backup.sh
chown minecraft:minecraft $MC_ROOT/minecraft_backup.sh

# Create logs directory
mkdir -p $MC_ROOT/logs
chown minecraft:minecraft $MC_ROOT/logs

# After creating MC_ROOT and before downloading server.jar
# Restore latest backup if present. If latest is missing, fall back to newest
# object under backups/$BACKUP_NAME/.
RESTORE_SOURCE=""

object_exists() {
  local s3_uri="$1"
  local key
  key="$${s3_uri#s3://$MC_BUCKET/}"
  aws s3api head-object --bucket "$MC_BUCKET" --key "$key" >/dev/null 2>&1
}

if object_exists "$S3_BACKUP_KEY"; then
  RESTORE_SOURCE="$S3_BACKUP_KEY"
elif object_exists "$S3_BACKUP_KEY_TAR"; then
  RESTORE_SOURCE="$S3_BACKUP_KEY_TAR"
else
  LATEST_KEY=$(aws s3api list-objects-v2 \
    --bucket "$MC_BUCKET" \
    --prefix "$S3_BACKUP_PREFIX_KEY" \
    --query 'reverse(sort_by(Contents,&LastModified))[0].Key' \
    --output text 2>/dev/null || true)
  if [ -n "$LATEST_KEY" ] && [ "$LATEST_KEY" != "None" ]; then
    RESTORE_SOURCE="s3://$MC_BUCKET/$LATEST_KEY"
  fi
fi

if [ -n "$RESTORE_SOURCE" ]; then
  echo "Restoring from backup at $RESTORE_SOURCE"
  RESTORE_FILE="/tmp/restore.$(basename "$RESTORE_SOURCE")"
  if aws s3 cp "$RESTORE_SOURCE" "$RESTORE_FILE"; then
    if [[ "$RESTORE_FILE" == *.tar.gz ]]; then
      if tar -tzf "$RESTORE_FILE" >/dev/null 2>&1; then
        tar -xzf "$RESTORE_FILE" -C $MC_ROOT
        echo "Backup restore completed"
      else
        echo "Backup restore skipped: gzip archive failed integrity check"
      fi
    elif tar -tf "$RESTORE_FILE" >/dev/null 2>&1; then
      tar -xf "$RESTORE_FILE" -C $MC_ROOT
      echo "Backup restore completed"
    else
      echo "Backup restore skipped: archive failed integrity check"
    fi
  else
    echo "Backup restore skipped: failed to download $RESTORE_SOURCE"
  fi
  rm -f "$RESTORE_FILE"
  chown -R minecraft:minecraft $MC_ROOT
else
  echo "No backup found at $S3_BACKUP_KEY/$S3_BACKUP_KEY_TAR or under $S3_BACKUP_PREFIX"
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

if [ -n "$TECHNIC_SERVER_ZIP_URL" ]; then
  # --- Modpack (Technic/Forge) server setup ---
  # Download and extract the Technic modpack server files into a temp directory,
  # then copy only the mod-related content so a restored world/config is preserved.
  TECHNIC_ZIP="/tmp/technic-server.zip"
  TECHNIC_TMP="/tmp/technic-server"

  echo "Downloading Technic server: $TECHNIC_SERVER_ZIP_URL"
  wget -O "$TECHNIC_ZIP" "$TECHNIC_SERVER_ZIP_URL"
  mkdir -p "$TECHNIC_TMP"
  unzip -o "$TECHNIC_ZIP" -d "$TECHNIC_TMP"
  rm -f "$TECHNIC_ZIP"

  # Copy mod directories (overwrite to always run the correct pack version)
  for dir in mods config libs coremods; do
    if [ -d "$TECHNIC_TMP/$dir" ]; then
      rm -rf "$MC_ROOT/$dir"
      cp -r "$TECHNIC_TMP/$dir" "$MC_ROOT/"
    fi
  done

  # Copy the Forge server JAR(s)
  find "$TECHNIC_TMP" -maxdepth 1 -name "forge-*.jar" -exec cp {} "$MC_ROOT/" \;
  find "$TECHNIC_TMP" -maxdepth 1 -name "minecraft_server.*.jar" -exec cp {} "$MC_ROOT/" \;
  rm -rf "$TECHNIC_TMP"

  # Identify the Forge JAR to use as the server entry point
  MINECRAFT_JAR=$(find "$MC_ROOT" -maxdepth 1 -name "forge-*.jar" ! -name "*installer*" | head -1 | xargs -r basename)
  if [ -z "$MINECRAFT_JAR" ]; then
    MINECRAFT_JAR=$(find "$MC_ROOT" -maxdepth 1 -name "*.jar" ! -name "*installer*" | head -1 | xargs -r basename)
  fi
  echo "$MINECRAFT_JAR" > "$MC_ROOT/.jarname"
  chown minecraft:minecraft "$MC_ROOT/.jarname"
  echo "Using server JAR: $MINECRAFT_JAR"
else
  # --- Vanilla server setup ---
  # Always download latest server.jar (ignores any server.jar restored from backup)
  wget -O $MC_ROOT/version_manifest.json https://launchermeta.mojang.com/mc/game/version_manifest.json
  MC_VERS=$(jq -r '.["latest"]["release"]' $MC_ROOT/version_manifest.json)
  VERSIONS_URL=$(jq -r '.["versions"][] | select(.id == "'$MC_VERS'") | .url' $MC_ROOT/version_manifest.json)
  SERVER_URL=$(curl -s $VERSIONS_URL | jq -r '.downloads.server.url')
  wget -O $MC_ROOT/$MINECRAFT_JAR $SERVER_URL
  echo "$MINECRAFT_JAR" > "$MC_ROOT/.jarname"
  chown minecraft:minecraft "$MC_ROOT/.jarname"
  echo "Downloaded Minecraft server version $MC_VERS"
fi

# Accept EULA
cat > $MC_ROOT/eula.txt <<EULA
eula=true
EULA

# Build start script so RAM can be controlled via SSM with safe fallbacks.
cat > $MC_ROOT/start <<'STARTSCRIPT'
#!/bin/bash
set -e

export PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin

RAM_PARAM="/minecraft/${backup_name}/ram"
DEFAULT_RAM="${minecraft_ram}M"

ram_value=""
if ram_value=$(aws ssm get-parameter --name "$RAM_PARAM" --query "Parameter.Value" --output text 2>/dev/null); then
  :
else
  ram_value=""
fi

if [[ "$ram_value" =~ ^[0-9]+$ ]] && [ "$ram_value" -gt 0 ]; then
  max_mb="$ram_value"
else
  max_mb="${minecraft_ram}"
fi

mem_total_mb=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 0)
if [[ "$mem_total_mb" =~ ^[0-9]+$ ]] && [ "$mem_total_mb" -gt 0 ]; then
  # Keep headroom for kernel page cache and backup IO/compression tasks.
  safe_cap_mb=$((mem_total_mb * 80 / 100))
  if [ "$safe_cap_mb" -lt 512 ]; then
    safe_cap_mb=512
  fi
  if [ "$max_mb" -gt "$safe_cap_mb" ]; then
    max_mb="$safe_cap_mb"
  fi
fi

min_mb=$((max_mb / 2))
if [ "$min_mb" -lt 512 ]; then
  min_mb=512
fi

ram_max="$${max_mb}M"
ram_min="$${min_mb}M"

JARNAME=$(cat "$(dirname "$0")/.jarname" 2>/dev/null || echo "server.jar")
JAVA_BIN="$(command -v java 2>/dev/null || true)"
if [ -z "$JAVA_BIN" ]; then
  JAVA_BIN="$(find /usr/lib/jvm -type f -name java 2>/dev/null | head -1 || true)"
fi
if [ -z "$JAVA_BIN" ]; then
  echo "ERROR: java executable not found" >&2
  exit 1
fi

exec "$JAVA_BIN" -Xmx"$ram_max" -Xms"$ram_min" -jar "$JARNAME" nogui
STARTSCRIPT
chmod +x $MC_ROOT/start
chown minecraft:minecraft $MC_ROOT/start

# Stop script uses the FIFO created by minecraft.socket.
cat > $MC_ROOT/stop <<'STOPSCRIPT'
#!/bin/bash
set -e

if [ -p /run/minecraft.stdin ]; then
  timeout 5s /bin/bash -lc 'echo "/stop" > /run/minecraft.stdin' || true
fi
STOPSCRIPT
chmod +x $MC_ROOT/stop
chown minecraft:minecraft $MC_ROOT/stop

# Monitor script checks active player connections and shuts down the host after
# a configurable period of inactivity.
cat > $MC_ROOT/monitor <<'MONITORSCRIPT'
#!/bin/bash
set -e

exec >> /opt/minecraft/server/logs/monitor.log 2>&1
echo "=== Monitor started at $(date) ==="

TIMER_PARAM="/minecraft/${backup_name}/shutdown_timer"
DEFAULT_SHUTDOWN_TIMER=900
MC_PORT="${mc_port}"

shutdown_timer="$DEFAULT_SHUTDOWN_TIMER"
if shutdown_timer=$(aws ssm get-parameter --name "$TIMER_PARAM" --query "Parameter.Value" --output text 2>/dev/null); then
  :
else
  shutdown_timer="$DEFAULT_SHUTDOWN_TIMER"
fi

if [[ "$shutdown_timer" =~ ^[0-9]+$ ]] && [ "$shutdown_timer" -ge 300 ]; then
  SHUTDOWN_TIMER="$shutdown_timer"
else
  SHUTDOWN_TIMER="$DEFAULT_SHUTDOWN_TIMER"
fi

lastdisconnect=0

get_active_connections() {
  if command -v ss >/dev/null 2>&1; then
    ss -Htan state established "( sport = :$MC_PORT )" 2>/dev/null \
      | awk '$4 !~ /127\.0\.0\.1:/ && $4 !~ /\[::1\]:/ {count++} END {print count+0}'
    return
  fi

  if command -v netstat >/dev/null 2>&1; then
    netstat -ant 2>/dev/null \
      | awk -v port=":$MC_PORT" '$4 ~ port && $6 == "ESTABLISHED" && $4 !~ /127\.0\.0\.1:/ && $4 !~ /\[::1\]:/ {count++} END {print count+0}'
    return
  fi

  echo 0
}

while true; do
  now=$(date +%s)
  connections=$(get_active_connections)

  if ! [[ "$connections" =~ ^[0-9]+$ ]]; then
    connections=0
  fi

  if [ "$connections" -gt 0 ]; then
    lastdisconnect=0
  else
    if [ "$lastdisconnect" -eq 0 ]; then
      lastdisconnect="$now"
    else
      elapsed=$((now - lastdisconnect))
      if [ "$elapsed" -ge "$SHUTDOWN_TIMER" ]; then
        echo "No active players for $elapsed seconds; stopping minecraft and powering off"
        /usr/bin/systemctl stop minecraft --no-block || true
        sleep 10
        /usr/sbin/shutdown -h now || /usr/bin/systemctl poweroff -i || true
        break
      fi
    fi
  fi

  sleep 30
done
MONITORSCRIPT
chmod +x $MC_ROOT/monitor
chown minecraft:minecraft $MC_ROOT/monitor

# Create systemd units for the Minecraft server and monitor.
cat > /etc/systemd/system/minecraft.service <<SYSTEMD
[Unit]
Description=Minecraft Server
After=network.target

[Service]
User=minecraft
WorkingDirectory=$MC_ROOT
ExecStart=$MC_ROOT/start
ExecStopPost=-$MC_ROOT/minecraft_backup.sh
TimeoutStopSec=120
Restart=on-failure
Sockets=minecraft.socket
StandardInput=socket
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
SYSTEMD

cat > /etc/systemd/system/minecraft.socket <<SOCKET
[Unit]
PartOf=minecraft.service

[Socket]
ListenFIFO=%t/minecraft.stdin

[Install]
WantedBy=sockets.target
SOCKET

cat > /etc/systemd/system/monitor_minecraft.service <<MONITORUNIT
[Unit]
Description=Monitor Minecraft server for inactivity
Wants=network-online.target

[Service]
User=root
WorkingDirectory=$MC_ROOT
ExecStart=$MC_ROOT/monitor
Restart=always
RestartSec=10
StandardInput=null

[Install]
WantedBy=multi-user.target
MONITORUNIT

mkdir -p /etc/cron.d
cat > /etc/cron.d/minecraft <<CRON
SHELL=/bin/bash
*/$BACKUP_FREQ * * * * minecraft $MC_ROOT/minecraft_backup.sh
CRON
chmod 0644 /etc/cron.d/minecraft

# Set ownership
chown -R minecraft:minecraft $MC_ROOT

# Start service
systemctl daemon-reload
systemctl enable crond
systemctl start crond
systemctl enable minecraft.socket
systemctl start minecraft.socket
systemctl enable minecraft
systemctl start minecraft
systemctl enable monitor_minecraft.service
systemctl start monitor_minecraft.service
