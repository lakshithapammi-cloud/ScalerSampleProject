output "cluster_name" {
  description = "Name of the EKS cluster."
  value       = aws_eks_cluster.main.name
}

output "region" {
  description = "Region the stack was deployed to."
  value       = var.aws_region
}

output "rds_endpoint" {
  description = "Hostname:port of the RDS instance."
  value       = aws_db_instance.main.endpoint
}

output "rds_db_name" {
  description = "Name of the application database."
  value       = aws_db_instance.main.db_name
}

output "rds_username" {
  description = "Master username of the RDS instance."
  value       = aws_db_instance.main.username
}

output "db_password" {
  description = "Master password of the RDS instance (also in the S3 state file - protect the bucket)."
  value       = random_password.db_master.result
  sensitive   = true
}

output "ecr_repository_url" {
  description = "URL of the application ECR repository."
  value       = aws_ecr_repository.app.repository_url
}

output "db_subnet_cidrs" {
  description = "CIDRs of the database subnets (used by the egress NetworkPolicy)."
  value       = aws_subnet.db[*].cidr_block
}

output "vpc_id" {
  description = "ID of the VPC."
  value       = aws_vpc.main.id
}