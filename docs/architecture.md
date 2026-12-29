# Architecture

```text
                              Users / Devs
                                   |
                            (kubectl via public
                             EKS API, restricted
                             to caller IP)
                                   |
+----------------------------------v---------------------------------+
|  AWS VPC  10.0.0.0/16  (Terraform, ap-south-1)                     |
|                                                                    |
|  AZ-1a                    AZ-1b                                    |
|  +--------------------+   +--------------------+                   |
|  | Public 10.0.0.0/24 |   |                    |                   |
|  |  +- Internet GW    |   |                    |                   |
|  |  +- NAT Gateway    |<--+--------------------+ (shared)         |
|  +--------------------+   +--------------------+                   |
|                                                                    |
|  AZ-1a                    AZ-1b                                    |
|  +--------------------+   +--------------------+                   |
|  | Node 10.0.10.0/24  |   | Node 10.0.11.0/24  |  <- EKS nodes    |
|  | DB   10.0.20.0/24  |   | DB   10.0.21.0/24  |  <- RDS subnets |
|  +--------------------+   +--------------------+                   |
|                                                                    |
|  EKS cluster: task-board-eks (K8s 1.37, standard support)          |
|  +------------------------------------------------------------------+
|  |  ns: task-board                  ns: tools                       |
|  |                                                                  |
|  |  Deployment task-board            curl / loadgen Pods            |
|  |  +- Pod 1  +- Pod 2  ... Pod N          |                        |
|  |     |  HPA: min 2, max 5, cpu 60%       |                        |
|  |     |                                   |                        |
|  |  Service: task-board (ClusterIP 80->8080) <---- netpol allows    |
|  |     ^                                  |    ingress from ns      |
|  |     |______ netpol: ingress only from ns:tools on 8080           |
|  |                                                                  |
|  |  Pod egress netpols: DNS (53) -> kube-system,                    |
|  |  5432 -> 10.0.20.0/24 + 10.0.21.0/24 only                        |
|  +------------------------------------------------------------------+
|                       | TCP 5432 (sg-to-sg)                         |
|                       v                                             |
|  RDS PostgreSQL 17  db.t4g.micro  taskboard                        |
|  - private, no public access, encrypted 20 GB                      |
|  - SG allows 5432 only from the node security group                |
|  - subnet group: the two DB subnets                                |
+--------------------------------------------------------------------+

  Images: ECR  248754609861.dkr.ecr.ap-south-1.amazonaws.com/devops-task-board (v1, v2)
  State:  S3  task-board-tfstate-248754609861-ap-south-1 (versioned, encrypted, locked)
```

Traffic path of one API request:

1. A client pod in `tools` sends a request to
   `task-board.task-board.svc.cluster.local:80` (ClusterIP, head of the
   Service maps 80 -> 8080).
2. The ingress NetworkPolicy admits it (namespace `tools`, port 8080).
   Pods from any other namespace are dropped.
3. kube-proxy load-balances across the current `task-board` pods; the
   HPA keeps 2-5 replicas around 60% CPU.
4. The Pod reads settings from the ConfigMap and DB credentials from the
   Secret (injected as environment variables) and runs a parameterized
   SQL query.
5. The egress netpol permits the connection only to the two DB subnet
   CIDRs on 5432; the RDS security group additionally requires the node
   security group as the source.
6. Tasks live in PostgreSQL, so every Pod answers with the same data and
   nothing is lost on restart.
