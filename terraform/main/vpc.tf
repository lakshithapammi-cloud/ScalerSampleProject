resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "${local.name_prefix}-vpc" }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${local.name_prefix}-igw" }
}

# --- Public subnet: hosts the NAT gateway only -------------------------

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = local.public_subnets[0]
  availability_zone       = local.azs[0]
  map_public_ip_on_launch = true

  tags = { Name = "${local.name_prefix}-public-az1" }
}

# --- Private subnets for EKS worker nodes (one per AZ) -----------------

resource "aws_subnet" "node" {
  count = length(local.node_subnets)

  vpc_id            = aws_vpc.main.id
  cidr_block        = local.node_subnets[count.index]
  availability_zone = local.azs[count.index]

  tags = {
    Name = "${local.name_prefix}-nodes-az${count.index + 1}"

    # Tells EKS (and AWS LB controllers) how the subnet is used.
    "kubernetes.io/cluster/${local.name_prefix}-eks" = "shared"
  }
}

# --- Private subnets for the RDS instance (one per AZ) -----------------

resource "aws_subnet" "db" {
  count = length(local.db_subnets)

  vpc_id            = aws_vpc.main.id
  cidr_block        = local.db_subnets[count.index]
  availability_zone = local.azs[count.index]

  tags = { Name = "${local.name_prefix}-db-az${count.index + 1}" }
}

# --- NAT gateway: outbound-only internet access for the nodes ----------

resource "aws_eip" "nat" {
  domain = "vpc"

  depends_on = [aws_internet_gateway.main]

  tags = { Name = "${local.name_prefix}-nat-eip" }
}

resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public.id

  depends_on = [aws_internet_gateway.main]

  tags = { Name = "${local.name_prefix}-nat" }
}

# --- Routing -----------------------------------------------------------

# Public subnet: internet-bound traffic goes to the internet gateway.
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = { Name = "${local.name_prefix}-public-rt" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# Worker node subnets: internet-bound traffic goes to the NAT gateway.
# The VPC's implicit local route (10.0.0.0/16) still applies, which is
# how the nodes reach the RDS subnets.
resource "aws_route_table" "nodes" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }

  tags = { Name = "${local.name_prefix}-nodes-rt" }
}

resource "aws_route_table_association" "nodes" {
  count = length(aws_subnet.node)

  subnet_id      = aws_subnet.node[count.index].id
  route_table_id = aws_route_table.nodes.id
}

# Database subnets: a route table with no external routes. No internet
# access in either direction - exactly what a private database needs.
resource "aws_route_table" "db" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${local.name_prefix}-db-rt" }
}

resource "aws_route_table_association" "db" {
  count = length(aws_subnet.db)

  subnet_id      = aws_subnet.db[count.index].id
  route_table_id = aws_route_table.db.id
}