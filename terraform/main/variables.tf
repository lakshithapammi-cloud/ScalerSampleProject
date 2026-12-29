variable "aws_region" {
  description = "AWS Region for every resource in this configuration."
  type        = string
  default     = "ap-south-1"
}

variable "aws_profile" {
  description = "AWS CLI profile used to authenticate Terraform."
  type        = string
  default     = "lakshitha"
}

variable "project_name" {
  description = "Name prefix applied to all resources."
  type        = string
  default     = "task-board"
}

variable "vpc_cidr" {
  description = "CIDR block of the VPC."
  type        = string
  default     = "10.0.0.0/16"
}

variable "az_count" {
  description = "Number of Availability Zones to use."
  type        = number
  default     = 2
}

variable "kubernetes_version" {
  description = "EKS Kubernetes version (must be in standard support)."
  type        = string
  default     = "1.37"
}

variable "node_instance_types" {
  description = "Instance types for the EKS managed node group. The assessment spec says t3.medium, but the AWS free plan only permits free-tier-eligible types (t3.medium is rejected by the plan SCP). m7i-flex.large has the same 2 vCPU / 4 GiB as t3.medium; t3.small is the capacity fallback. Keep every type on the same CPU architecture as the node group's ami_type."
  type        = list(string)
  default     = ["m7i-flex.large", "t3.small"]
}

variable "node_min" {
  description = "Minimum number of worker nodes."
  type        = number
  default     = 2
}

variable "node_desired" {
  description = "Desired number of worker nodes."
  type        = number
  default     = 2
}

variable "node_max" {
  description = "Maximum number of worker nodes."
  type        = number
  default     = 3
}

variable "db_engine_version" {
  description = "PostgreSQL engine version for the RDS instance."
  type        = string
  default     = "17.12"
}

variable "db_instance_class" {
  description = "RDS instance class."
  type        = string
  default     = "db.t4g.micro"
}

variable "db_name" {
  description = "Name of the initial PostgreSQL database."
  type        = string
  default     = "taskboard"
}

variable "db_username" {
  description = "Master username for the RDS instance."
  type        = string
  default     = "taskboardadmin"
}

variable "db_allocated_storage" {
  description = "Allocated storage for the RDS instance, in GB."
  type        = number
  default     = 20
}

variable "admin_cidr" {
  description = "CIDR allowed to reach the EKS API endpoint. Defaults to the caller's public IP."
  type        = string
  default     = ""
}