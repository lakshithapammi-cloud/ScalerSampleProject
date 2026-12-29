terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }

  # Remote state: versioned, encrypted, public-access-blocked bucket
  # created by terraform/state-bootstrap. Native S3 locking (Terraform
  # >= 1.10) writes a "<key>.tflock" object, so no DynamoDB is needed.
  backend "s3" {
    bucket       = "task-board-tfstate-248754609861-ap-south-1"
    key          = "task-board/terraform.tfstate"
    region       = "ap-south-1"
    profile      = "lakshitha"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region  = var.aws_region
  profile = var.aws_profile

  default_tags {
    tags = {
      Project     = "devops-task-board"
      ManagedBy   = "terraform"
      Environment = "assessment"
    }
  }
}

# The caller's public IP, used to restrict the EKS API endpoint.
# Override with var.admin_cidr if checkip.amazonaws.com is unreachable.
data "http" "my_ip" {
  url = "https://checkip.amazonaws.com"
}