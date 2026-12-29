# --- IAM ---------------------------------------------------------------

data "aws_iam_policy_document" "cluster_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "cluster" {
  name               = "${local.name_prefix}-eks-cluster-role"
  assume_role_policy = data.aws_iam_policy_document.cluster_assume.json
}

resource "aws_iam_role_policy_attachment" "cluster_policy" {
  role       = aws_iam_role.cluster.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

# Lets the cluster's service role manage ENIs/security groups on behalf
# of the VPC CNI (required for advanced CNI features such as network
# policy support and security groups for pods).
resource "aws_iam_role_policy_attachment" "cluster_vpc_resource_controller" {
  role       = aws_iam_role.cluster.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSVPCResourceController"
}

data "aws_iam_policy_document" "node_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "node" {
  name               = "${local.name_prefix}-eks-node-role"
  assume_role_policy = data.aws_iam_policy_document.node_assume.json
}

# Required for nodes to join the cluster and run the kubelet.
resource "aws_iam_role_policy_attachment" "node_worker" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
}

# Required for the VPC CNI to assign pod IPs from the subnets.
resource "aws_iam_role_policy_attachment" "node_cni" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
}

# Grants the nodes read-only access to ECR so they can pull our images.
resource "aws_iam_role_policy_attachment" "node_ecr_read" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

# --- Security groups ---------------------------------------------------

# EKS creates the cluster security group itself; we reference it via
# aws_eks_cluster.main.vpc_config[0].cluster_security_group_id below.

# Security group attached to the worker nodes.
resource "aws_security_group" "node" {
  name        = "${local.name_prefix}-eks-node-sg"
  description = "Worker nodes of the task-board EKS cluster"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "${local.name_prefix}-eks-node-sg" }
}

# Pods on different nodes must reach each other (CNI routing).
resource "aws_security_group_rule" "node_self" {
  type              = "ingress"
  security_group_id = aws_security_group.node.id
  description       = "Node-to-node (pod-to-pod) traffic"

  from_port = 0
  to_port   = 0
  protocol  = "-1"
  self      = true
}

# Control plane <-> node communication: kubelet API, exec/logs, probes.
# The cluster SG exists only after the cluster is created, hence the
# explicit depends_on.
resource "aws_security_group_rule" "node_from_cluster" {
  type                     = "ingress"
  security_group_id        = aws_security_group.node.id
  description              = "Traffic from the control plane ENIs"
  from_port                = 0
  to_port                  = 0
  protocol                 = "-1"
  source_security_group_id = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id

  depends_on = [aws_eks_cluster.main]
}

resource "aws_security_group_rule" "cluster_from_node" {
  type                     = "ingress"
  security_group_id        = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
  description              = "Traffic from the worker nodes"
  from_port                = 0
  to_port                  = 0
  protocol                 = "-1"
  source_security_group_id = aws_security_group.node.id

  depends_on = [aws_eks_cluster.main]
}

resource "aws_security_group_rule" "node_egress_all" {
  type              = "egress"
  security_group_id = aws_security_group.node.id
  description       = "Outbound via NAT gateway"

  from_port   = 0
  to_port     = 0
  protocol    = "-1"
  cidr_blocks = ["0.0.0.0/0"]
}

# --- Launch template for the node group --------------------------------

# Managed node groups cannot take security groups directly; they take
# them through a launch template. Keeping the launch template minimal
# (no AMI, no instance type) lets the node group choose both.
resource "aws_launch_template" "node" {
  name_prefix   = "${local.name_prefix}-node-"
  description   = "Worker node settings for the task-board EKS cluster"
  ebs_optimized = true

  # Without this, EKS attaches only its own cluster SG to the nodes and
  # they cannot reach RDS (the DB SG trusts this node SG).
  vpc_security_group_ids = [aws_security_group.node.id]

  block_device_mappings {
    device_name = "/dev/xvda"

    ebs {
      volume_size = 20
      volume_type = "gp3"
      encrypted   = true
    }
  }

  metadata_options {
    http_tokens                 = "required"
    http_endpoint               = "enabled"
    http_put_response_hop_limit = 2
  }

  tag_specifications {
    resource_type = "instance"

    tags = { Name = "${local.name_prefix}-eks-node" }
  }
}

# --- Cluster ------------------------------------------------------------

resource "aws_eks_cluster" "main" {
  name     = "${local.name_prefix}-eks"
  role_arn = aws_iam_role.cluster.arn
  version  = var.kubernetes_version

  vpc_config {
    subnet_ids = aws_subnet.node[*].id

    endpoint_private_access = true
    endpoint_public_access  = true
    public_access_cidrs     = [local.admin_cidr]
  }

  depends_on = [
    aws_iam_role_policy_attachment.cluster_policy,
    aws_iam_role_policy_attachment.cluster_vpc_resource_controller,
  ]
}

# --- Add-ons ------------------------------------------------------------

data "aws_eks_addon_version" "vpc_cni" {
  addon_name         = "vpc-cni"
  kubernetes_version = aws_eks_cluster.main.version
  most_recent        = true
}

data "aws_eks_addon_version" "coredns" {
  addon_name         = "coredns"
  kubernetes_version = aws_eks_cluster.main.version
  most_recent        = true
}

data "aws_eks_addon_version" "kube_proxy" {
  addon_name         = "kube-proxy"
  kubernetes_version = aws_eks_cluster.main.version
  most_recent        = true
}

data "aws_eks_addon_version" "metrics_server" {
  addon_name         = "metrics-server"
  kubernetes_version = aws_eks_cluster.main.version
  most_recent        = true
}

resource "aws_eks_addon" "vpc_cni" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "vpc-cni"
  addon_version               = data.aws_eks_addon_version.vpc_cni.version
  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  # The VPC CNI does not enforce NetworkPolicies unless told to.
  # Without this, Kubernetes stores the policies but blocks nothing.
  configuration_values = jsonencode({
    enableNetworkPolicy = "true"
  })
}

resource "aws_eks_addon" "coredns" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "coredns"
  addon_version               = data.aws_eks_addon_version.coredns.version
  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  # The addon only reaches ACTIVE once its pods can schedule, so it
  # must wait for the nodes.
  depends_on = [aws_eks_node_group.main]
}

resource "aws_eks_addon" "kube_proxy" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "kube-proxy"
  addon_version               = data.aws_eks_addon_version.kube_proxy.version
  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"
}

# Required for `kubectl top` and for the HPA to read CPU metrics.
resource "aws_eks_addon" "metrics_server" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "metrics-server"
  addon_version               = data.aws_eks_addon_version.metrics_server.version
  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  depends_on = [aws_eks_node_group.main]
}

# --- Managed node group -------------------------------------------------

resource "aws_eks_node_group" "main" {
  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "${local.name_prefix}-nodes"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = aws_subnet.node[*].id

  # x86 AMI to match the instance types in var.node_instance_types
  # (m7i-flex.large / t3.small).
  ami_type = "AL2023_x86_64_STANDARD"

  capacity_type  = "ON_DEMAND"
  instance_types = var.node_instance_types

  scaling_config {
    min_size     = var.node_min
    desired_size = var.node_desired
    max_size     = var.node_max
  }

  update_config {
    max_unavailable = 1
  }

  launch_template {
    id      = aws_launch_template.node.id
    version = "$Latest"
  }

  labels = {
    workload = "task-board"
  }

  depends_on = [
    aws_iam_role_policy_attachment.node_worker,
    aws_iam_role_policy_attachment.node_cni,
    aws_iam_role_policy_attachment.node_ecr_read,
  ]
}