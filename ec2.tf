data "aws_vpc" "default" {
  default = true
}

module "label" {
  source = "git::https://github.com/cloudposse/terraform-terraform-label.git?ref=main"
  
  name = var.name
  tags = var.tags
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [var.vpc_id != "" ? var.vpc_id : data.aws_vpc.default.id]
  }
}

locals {
  vpc_id             = var.vpc_id != "" ? var.vpc_id : data.aws_vpc.default.id
  subnet_id          = var.subnet_id != "" ? var.subnet_id : data.aws_subnets.default.ids[0]
}

module "minecraft_server" {
  for_each = var.servers
  source   = "./modules/minecraft_server"

  project_prefix              = var.name
  name                        = each.key
  vpc_id                      = local.vpc_id
  subnet_id                   = coalesce(try(each.value.subnet_id, null), local.subnet_id)
  instance_type               = each.value.instance_type
  mc_port                     = each.value.mc_port
  ebs_volume_size             = try(each.value.ebs_volume_size, 8)
  allowed_cidrs               = try(each.value.allowed_cidrs, ["0.0.0.0/0"])
  mc_root_dir                 = var.mc_root_dir
  backup_bucket_name          = each.value.backup_bucket_name
  minecraft_ram               = each.value.minecraft_ram
  backup_frequency            = each.value.backup_frequency
  associate_public_ip_address = try(each.value.associate_public_ip_address, true)
  server_properties_file      = try(each.value.server_properties_file, "")
  ops_json_file               = try(each.value.ops_json_file, "")
  server_download_url         = try(each.value.server_download_url, "")
  shutdown_timer              = var.shutdown_timer
  region                      = var.region
  tags                        = merge(module.label.tags, try(each.value.tags, {}))
}
