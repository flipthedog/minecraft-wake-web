locals {
  website_buckets = { for k in keys(var.servers) : k => lookup(var.public_bucket_names, k, "${var.public_bucket_name}-${k}") }
}

# One website bucket per server
resource "aws_s3_bucket" "site" {
  for_each = local.website_buckets
  bucket   = each.value
}

resource "aws_s3_bucket_website_configuration" "site" {
  for_each = aws_s3_bucket.site
  bucket   = each.value.id

  index_document {
    suffix = "index.html"
  }

  error_document {
    key = "index.html"
  }
}

resource "aws_s3_bucket_public_access_block" "site" {
  for_each = aws_s3_bucket.site
  bucket   = each.value.id

  block_public_acls       = false
  block_public_policy     = false
  ignore_public_acls      = false
  restrict_public_buckets = false
}

# Bucket policy to allow public read access
resource "aws_s3_bucket_policy" "site" {
  for_each = aws_s3_bucket.site
  bucket   = each.value.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "PublicReadGetObject"
        Effect    = "Allow"
        Principal = "*"
        Action    = "s3:GetObject"
        Resource  = "${each.value.arn}/*"
      }
    ]
  })

  depends_on = [aws_s3_bucket_public_access_block.site]
}

resource "local_file" "index_html" {
  for_each = local.website_buckets

  content = templatefile("${path.module}/site/index.html.tpl", {
    api_url             = "https://${aws_api_gateway_rest_api.minecraft_api.id}.execute-api.${data.aws_region.current.id}.amazonaws.com/${aws_api_gateway_stage.prod.stage_name}/start/${each.key}"
    server_name         = each.key
    turnstile_site_key  = var.turnstile_site_key
  })

  filename = "${path.module}/site/index-${each.key}.html"
}

# Upload the generated index.html
resource "aws_s3_object" "index" {
  for_each    = local.website_buckets
  bucket       = aws_s3_bucket.site[each.key].id
  key          = "index.html"
  source       = local_file.index_html[each.key].filename
  content_type = "text/html"
  etag         = local_file.index_html[each.key].content_md5
}

# Output the website URLs keyed by server
output "website_urls" {
  value = { for k, cfg in aws_s3_bucket_website_configuration.site : k => "http://${cfg.website_endpoint}" }
}
