variable "project_prefix" {
  description = "Prefix for naming resources across servers"
  type        = string
}

variable "name" {
  description = "Server key used for naming and SSM scoping"
  type        = string
}

variable "vpc_id" {
  description = "VPC for security group"
  type        = string
}

variable "subnet_id" {
  description = "Subnet to place the instance"
  type        = string
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
}

variable "mc_port" {
  description = "Minecraft server port"
  type        = number
}

variable "ebs_volume_size" {
  description = "Root EBS volume size in GiB"
  type        = number
  default     = 8
}

variable "allowed_cidrs" {
  description = "CIDRs allowed for SSH"
  type        = list(string)
}

variable "mc_root_dir" {
  description = "Root directory for Minecraft server files"
  type        = string
  default    = "/opt/minecraft/server"
}

variable "backup_bucket_name" {
  description = "Shared S3 bucket for backups"
  type        = string
}

variable "minecraft_ram" {
  description = "RAM in MB for the server"
  type        = number
}

variable "backup_frequency" {
  description = "Backup frequency in minutes"
  type        = number
}

variable "associate_public_ip_address" {
  description = "Whether to associate a public IP"
  type        = bool
  default     = true
}

variable "server_properties_file" {
  description = "Path to server.properties for this server"
  type        = string
  default     = ""
}

variable "ops_json_file" {
  description = "Path to ops.json for this server"
  type        = string
  default     = ""
}

variable "whitelist_json_file" {
  description = "Path to whitelist.json for this server"
  type        = string
  default     = ""
}

variable "server_download_url" {
  description = "Optional direct URL to server.jar"
  type        = string
  default     = ""
}

variable "shutdown_timer" {
  description = "Shutdown timer in seconds"
  type        = number
  default    = 1000  # Do not lower below 300
}

variable "tags" {
  description = "Extra tags"
  type        = map(string)
  default     = {}
}

variable "region" {
  description = "AWS region (for user_data AWS_DEFAULT_REGION)"
  type        = string
  default     = "us-east-2"
}

variable "log_retention_days" {
  description = "CloudWatch log retention"
  type        = number
  default     = 7
}
