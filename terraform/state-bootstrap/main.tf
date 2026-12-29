resource "aws_s3_bucket" "tfstate" {
  bucket = var.bucket_name

  # Keep the bucket itself after `terraform destroy` in the main
  # configuration; it is deleted manually at the very end (Task 6.2).
  # force_destroy stays false so an accidental empty-bucket delete
  # does not take a non-empty state bucket with it.
}

# Recover earlier state versions if an apply corrupts the current one.
resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  versioning_configuration {
    status = "Enabled"
  }
}

# Encrypt every stored state at rest with SSE-S3 (AES-256).
resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

# Refuse any public access to the state bucket.
resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Terraform >= 1.10 uses S3 native state locking: it writes a
# "<key>.tflock" object guarded by a conditional PUT, so no DynamoDB
# table is required. Versioning above covers accidental lock deletion.