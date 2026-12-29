variable "aws_region" {
  description = "AWS Region for all resources."
  type        = string
  default     = "ap-south-1"
}

variable "aws_profile" {
  description = "AWS CLI profile used to authenticate Terraform."
  type        = string
  default     = "lakshitha"
}

variable "bucket_name" {
  description = "Globally unique name of the Terraform state bucket."
  type        = string
  default     = "task-board-tfstate-248754609861-ap-south-1"
}