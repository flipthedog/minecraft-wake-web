variable "name" {
    description = "Name prefix for resources"
    type        = string
    default     = "minecraft-terraform"
}

variable "region" {
  description = "AWS region to deploy resources in"
  type        = string
  default     = "us-east-2"
}

variable "public_bucket_name" {
  description = "Name of the S3 bucket for the Minecraft wake website"
  type        = string
}

# Optional override map for per-server website buckets. If empty, bucket names
# default to "${var.public_bucket_name}-${server}".
variable "public_bucket_names" {
  description = "Map of website bucket names keyed by server name"
  type        = map(string)
  default     = {}
}

variable "instance_type" {
  description = "EC2 instance type of the Minecraft server"
  type        = string
  default     = "t3.small"
}

variable "mc_port" {
  description = "Port number for the Minecraft server"
  type        = number
  default     = 25565
}

variable "allowed_cidrs" {
  description = "List of CIDR blocks allowed to access the Minecraft server"
  type        = list(string)
  default     = [""] // Replace with actual CIDR blocks to allow connection with SSH to the server
}

variable "mc_root_dir" {
  description = "Root directory for Minecraft server files"
  type        = string
  default     = "/opt/minecraft/server"
}

variable "tags" {
  description = "Any extra tags to assign to objects"
  type        = map(string)
  default     = {}
}

variable "backup_bucket_object_versioning" {
  description = "Enable object versioning in backup bucket (default = true). Note this may incur more cost."
  type        = bool
  default     = true
}

variable "backup_bucket_name" {
  description = "Name of the S3 bucket for backing up Minecraft server data"
  type        = string
  default     = "minecraft-backup-bucket"
}

variable "vpc_id" {
  description = "VPC for security group"
  type        = string
  default     = ""
}

variable "subnet_id" {
  description = "VPC subnet id to place the instance"
  type        = string
  default     = ""
}

variable "associate_public_ip_address" {
  description = "Whether to associate a public IP address with the instance"
  type        = bool
  default     = true
}

variable "shutdown_timer" {
  description = "Shutdown timer in seconds, do not lower below 300"
  type        = number
  default     = 1000
}

variable "minecraft_ram" {
  description = "Amount of RAM (in MB) allocated to the Minecraft server, do not configure higher than your instance type allows"
  type        = number
  default     = 1300
}

variable "backup_frequency" {
  description = "Frequency of backups in minutes"
  type        = number
  default     = 15
}

variable "api_throttle_rate_limit" {
  description = "Steady-state request rate limit for the public API stage"
  type        = number
  default     = 0.2
}

variable "api_throttle_burst_limit" {
  description = "Burst request limit for the public API stage"
  type        = number
  default     = 1
}

variable "lambda_reserved_concurrency" {
  description = "Hard concurrency cap for the start-server Lambda"
  type        = number
  default     = 1
}

variable "turnstile_site_key" {
  description = "Cloudflare Turnstile site key embedded in the public website"
  type        = string
}

variable "turnstile_secret_key" {
  description = "Cloudflare Turnstile secret key used by Lambda to verify challenge tokens"
  type        = string
  sensitive   = true
}

variable "turnstile_allowed_hostnames" {
  description = "Allowed Turnstile hostnames returned by verification; leave empty to skip hostname checks"
  type        = list(string)
  default     = []
}

# Map of Minecraft servers to create. Each key is the server name used for
# resource naming, API routing, backup prefixes, and SSM parameter scoping.
variable "servers" {
  description = "Map of minecraft servers to create"
  type = map(object({
    instance_type               = string
    mc_port                     = number
    minecraft_ram               = number
    backup_frequency            = number
    allowed_cidrs               = optional(list(string), ["0.0.0.0/0"])
    subnet_id                   = optional(string)
    backup_bucket_name          = optional(string)
    associate_public_ip_address = optional(bool, true)
    server_properties_file      = optional(string)
    ops_json_file               = optional(string)
    whitelist_json_file         = optional(string)
    server_download_url         = optional(string)
    tags                        = optional(map(string), {})
    region                      = string
  }))
  default = {}
}
