output "state_bucket_name" {
  description = "Name of the bucket that stores Terraform remote state."
  value       = aws_s3_bucket.tfstate.id
}

output "state_bucket_region" {
  description = "Region of the state bucket."
  value       = var.aws_region
}