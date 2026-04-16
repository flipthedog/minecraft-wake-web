// provision an S3 bucket for backing up Minecraft server data

locals {
  backup_bucket_names = toset([
    for _, server in var.servers : server.backup_bucket_name
  ])
}

resource "aws_s3_bucket" "mc_backup_bucket" {
  for_each = local.backup_bucket_names
  bucket   = each.value
}

resource "aws_s3_bucket_versioning" "mc_backup_bucket_versioning" {
  for_each = aws_s3_bucket.mc_backup_bucket
  bucket   = each.value.id
  versioning_configuration {
    status = var.backup_bucket_object_versioning ? "Enabled" : "Suspended"
  }
}

# Retain current + two newest noncurrent versions (3 total) and expire older
resource "aws_s3_bucket_lifecycle_configuration" "mc_backup_lifecycle" {
  for_each = aws_s3_bucket.mc_backup_bucket
  bucket   = each.value.id

  rule {
    id     = "retain-3-versions"
    status = "Enabled"

    noncurrent_version_expiration {
      newer_noncurrent_versions = 2
      noncurrent_days           = 3
    }
  }
}
