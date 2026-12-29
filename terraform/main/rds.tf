# Generate the master password instead of hardcoding it. RDS rejects
# "/", "@", '"' and spaces, so restrict the special characters.
resource "random_password" "db_master" {
  length           = 24
  special          = true
  override_special = "!#$%*+-=?^_"
}

resource "aws_db_subnet_group" "main" {
  name        = "${local.name_prefix}-db-subnet-group"
  description = "Private database subnets for the task-board RDS instance"
  subnet_ids  = aws_subnet.db[*].id
}

# Only the worker nodes' security group may open port 5432.
resource "aws_security_group" "db" {
  name        = "${local.name_prefix}-db-sg"
  description = "PostgreSQL access for the task-board RDS instance"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "${local.name_prefix}-db-sg" }
}

resource "aws_security_group_rule" "db_ingress_from_nodes" {
  type                     = "ingress"
  security_group_id        = aws_security_group.db.id
  description              = "PostgreSQL from EKS worker nodes only"
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.node.id
}

# Pick the latest supported PostgreSQL minor for major version 17.
resource "aws_db_instance" "main" {
  identifier     = "${local.name_prefix}-db"
  engine         = "postgres"
  engine_version = var.db_engine_version
  instance_class = var.db_instance_class

  allocated_storage = var.db_allocated_storage
  storage_type      = "gp3"
  storage_encrypted = true

  db_name  = var.db_name
  username = var.db_username
  password = random_password.db_master.result

  db_subnet_group_name = aws_db_subnet_group.main.name

  vpc_security_group_ids = [aws_security_group.db.id]

  publicly_accessible = false
  multi_az            = false

  # Assessment-only settings: teardown without a final snapshot or a
  # deletion-protection wall.
  skip_final_snapshot = true
  deletion_protection = false

  backup_retention_period = 1

  auto_minor_version_upgrade = true
}