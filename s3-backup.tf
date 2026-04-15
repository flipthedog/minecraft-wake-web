// provision an S3 bucket for backing up Minecraft server data

resource "aws_s3_bucket" "mc_backup_bucket" {
  bucket = var.backup_bucket_name
}

resource "aws_s3_bucket_versioning" "mc_backup_bucket_versioning" {
  bucket = aws_s3_bucket.mc_backup_bucket.id
  versioning_configuration {
    status = var.backup_bucket_object_versioning ? "Enabled" : "Suspended"
  }
}

# Retain current + two newest noncurrent versions (3 total) and expire older
resource "aws_s3_bucket_lifecycle_configuration" "mc_backup_lifecycle" {
  bucket = aws_s3_bucket.mc_backup_bucket.id

  rule {
    id     = "retain-3-versions"
    status = "Enabled"

    noncurrent_version_expiration {
      newer_noncurrent_versions = 2
      noncurrent_days           = 3
    }
  }
}
