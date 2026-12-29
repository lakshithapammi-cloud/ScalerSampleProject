# Bootstrap configuration for the Terraform remote state bucket.
# This is a separate configuration on purpose: the bucket that stores
# Terraform state cannot be managed by the configuration whose state
# it stores. Apply this once with a local state file, then leave it.
# Its own state file stays local and may be deleted after apply.

terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region  = var.aws_region
  profile = var.aws_profile
}