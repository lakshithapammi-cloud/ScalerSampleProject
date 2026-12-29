data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  name_prefix = var.project_name
  azs         = slice(data.aws_availability_zones.available.names, 0, var.az_count)

  # Subnet layout inside 10.0.0.0/16:
  #   10.0.0.0/24   public (NAT gateway)
  #   10.0.10.0/24  private - worker nodes, AZ 1
  #   10.0.11.0/24  private - worker nodes, AZ 2
  #   10.0.20.0/24  private - database,      AZ 1
  #   10.0.21.0/24  private - database,      AZ 2
  public_subnets = ["10.0.0.0/24"]
  node_subnets   = ["10.0.10.0/24", "10.0.11.0/24"]
  db_subnets     = ["10.0.20.0/24", "10.0.21.0/24"]

  # Restrict the EKS public API endpoint to the caller's IP unless an
  # explicit CIDR override is provided.
  admin_cidr = var.admin_cidr != "" ? var.admin_cidr : "${chomp(data.http.my_ip.response_body)}/32"
}