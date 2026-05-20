# Minecraft server module
# Contains specific configuration for a single Minecraft server instance

locals {
  name_prefix      = "${var.project_prefix}-${var.name}"
  log_group_server = "/minecraft/${var.name}/server"
  log_group_init   = "/minecraft/${var.name}/cloud-init"

  default_server_properties = <<EOF
motd=${var.name} Minecraft Server
server-port=${var.mc_port}
enable-command-block=false
EOF

  default_ops_json = "[]"

  server_properties_path = try(coalesce(var.server_properties_file, ""), "")
  ops_json_path          = try(coalesce(var.ops_json_file, ""), "")
  whitelist_json_path    = try(coalesce(var.whitelist_json_file, ""), "")

  server_properties = local.server_properties_path != null && local.server_properties_path != "" && fileexists(local.server_properties_path) ? file(local.server_properties_path) : (
    fileexists("${path.root}/config/server.properties") ? file("${path.root}/config/server.properties") : local.default_server_properties
  )

  ops_json = local.ops_json_path != null && local.ops_json_path != "" && fileexists(local.ops_json_path) ? file(local.ops_json_path) : (
    fileexists("${path.root}/config/ops.json") ? file("${path.root}/config/ops.json") : local.default_ops_json
  )
  
  whitelist_json = local.whitelist_json_path != null && local.whitelist_json_path != "" && fileexists(local.whitelist_json_path) ? file(local.whitelist_json_path) : (
    fileexists("${path.root}/config/whitelist.json") ? file("${path.root}/config/whitelist.json") : "[]"
  )

}

data "aws_ami" "amazon_linux2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023*"]
  }

  filter {
    name   = "architecture"
    values = [data.aws_ec2_instance_type.selected.supported_architectures[0]]
  }
}

data "aws_ec2_instance_type" "selected" {
  instance_type = var.instance_type
}

module "ec2_security_group" {
  source = "git@github.com:terraform-aws-modules/terraform-aws-security-group.git?ref=master"

  name        = "${local.name_prefix}-ec2"
  description = "Allow TCP ${var.mc_port}"
  vpc_id      = var.vpc_id

  ingress_with_cidr_blocks = [
    {
      from_port   = var.mc_port
      to_port     = var.mc_port
      protocol    = "tcp"
      description = "Minecraft server port"
      cidr_blocks = "0.0.0.0/0"
    },
    {
      from_port   = 22
      to_port     = 22
      protocol    = "tcp"
      description = "SSH access"
      cidr_blocks = join(",", var.allowed_cidrs)
    }
  ]

  egress_rules = ["all-all"]
  tags         = var.tags
}

resource "aws_iam_role" "ec2" {
  name               = "${local.name_prefix}-allow-ec2-to-s3"
  assume_role_policy = <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Action": "sts:AssumeRole",
      "Principal": {
        "Service": "ec2.amazonaws.com"
      },
      "Effect": "Allow",
      "Sid": ""
    }
  ]
}
EOF
}

resource "aws_iam_instance_profile" "mc" {
  name = "${local.name_prefix}-instance-profile"
  role = aws_iam_role.ec2.name
}

resource "aws_iam_role_policy" "s3" {
  name = "${local.name_prefix}-allow-ec2-to-s3"
  role = aws_iam_role.ec2.id
  policy = <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:ListBucket"],
      "Resource": ["arn:aws:s3:::${var.backup_bucket_name}"]
    },
    {
      "Effect": "Allow",
      "Action": ["s3:PutObject", "s3:GetObject", "s3:DeleteObject"],
      "Resource": ["arn:aws:s3:::${var.backup_bucket_name}/*"]
    }
  ]
}
EOF
}

resource "aws_iam_role_policy_attachment" "cloudwatch" {
  role       = aws_iam_role.ec2.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.ec2.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_cloudwatch_log_group" "server" {
  name              = local.log_group_server
  retention_in_days = var.log_retention_days
}

resource "aws_cloudwatch_log_group" "cloud_init" {
  name              = local.log_group_init
  retention_in_days = var.log_retention_days
}

module "ec2" {
  source = "git::https://github.com/terraform-aws-modules/terraform-aws-ec2-instance.git?ref=master"
  name   = "${local.name_prefix}-public"

  ami                  = data.aws_ami.amazon_linux2023.id
  instance_type        = var.instance_type
  iam_instance_profile = aws_iam_instance_profile.mc.id

  user_data_base64 = base64gzip(templatefile("${path.root}/scripts/minecraft_deploy.sh", {
    mc_root_dir               = var.mc_root_dir
    backup_bucket_name        = var.backup_bucket_name
    minecraft_ram             = var.minecraft_ram
    mc_port                   = var.mc_port
    backup_frequency          = var.backup_frequency
    backup_name               = var.name
    server_properties         = local.server_properties
    ops_json                  = local.ops_json
    server_download_url       = var.server_download_url
    cloudwatch_log_group_init = local.log_group_init
    cloudwatch_log_group_srv  = local.log_group_server
    aws_region                = var.region
  }))

  subnet_id                   = var.subnet_id
  vpc_security_group_ids      = [module.ec2_security_group.security_group_id]
  associate_public_ip_address = var.associate_public_ip_address
  root_block_device = {
    size = var.ebs_volume_size
  }
  user_data_replace_on_change = true

  tags = merge(var.tags, {
    "Name" = "${local.name_prefix}-public"
  })
}

resource "aws_eip" "mc_eip" {
  instance = module.ec2.id
  domain   = "vpc"
}

resource "aws_ssm_parameter" "instance_id" {
  name  = "/minecraft/${var.name}/instance_id"
  type  = "String"
  value = module.ec2.id
}

resource "aws_ssm_parameter" "minecraft_ram" {
  name  = "/minecraft/${var.name}/ram"
  type  = "String"
  value = tostring(var.minecraft_ram)
}

resource "aws_ssm_parameter" "shutdown_timer" {
  name  = "/minecraft/${var.name}/shutdown_timer"
  type  = "String"
  value = tostring(var.shutdown_timer)
}
