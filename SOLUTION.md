# DevOps Task Board — Solution

Deploy the DevOps Task Board (Python) to Amazon EKS with Terraform and
RDS for PostgreSQL. Tasks move from in-process memory into PostgreSQL so
that data survives restarts and every replica returns the same list.

## What was built

| Task | Result |
|---|---|
| 1. Dockerize | `Dockerfile` (python:3.12-slim, non-root UID 10001, port 8080, HEALTHCHECK) + `.dockerignore`; images `v1` and `v2` pushed to ECR |
| 2. Terraform | `terraform/state-bootstrap` (S3 state bucket, one-time) and `terraform/main` (VPC, EKS 1.37, RDS PostgreSQL, ECR, budget) |
| 3. RDS storage | `app.py` rewritten for PostgreSQL (psycopg, parameterized SQL, `/readyz` 503, retry thread) |
| 4. Kubernetes | Manifests in `k8s/`: namespaces, ConfigMap/Secret pattern, Deployment (2 replicas, probes, resources), ClusterIP Service, 4 NetworkPolicies, HPA (2-5 @ 60%) |
| 5. Validation | All 8 checks pass — see `docs/evidence-task5.md` |
| 6. Documentation | This file, `docs/architecture.md`, evidence files |

Question answers (Tasks 2 and 4) are at the bottom.

## Prerequisites

- AWS CLI v2 configured with a profile that can create VPC, EC2, EKS,
  IAM, RDS, S3, and Budget resources.
- Terraform >= 1.10 (S3 native state locking via `use_lockfile`).
- Docker, kubectl (1.28+), and Git.

## Setup

```bash
cd terraform/state-bootstrap
terraform init && terraform apply -auto-approve    # creates the state bucket
cd ../main
terraform init                                     # picks up the S3 backend
terraform plan -out plan.tfplan
terraform apply plan.tfplan                        # ~20 minutes (EKS + RDS)

aws eks update-kubeconfig --region ap-south-1 --name task-board-eks
kubectl get nodes                                  # 2 nodes, Ready
```

Build and push the image:

```bash
aws ecr get-login-password --region ap-south-1 | docker login --username AWS \
  --password-stdin 248754609861.dkr.ecr.ap-south-1.amazonaws.com
docker build -t 248754609861.dkr.ecr.ap-south-1.amazonaws.com/devops-task-board:v2 .
docker push 248754609861.dkr.ecr.ap-south-1.amazonaws.com/devops-task-board:v2
```

Deploy the application (PowerShell):

```powershell
.\k8s\apply.ps1     # namespaces, ConfigMap, Secret (from terraform outputs), Deployment, Service, netpols, HPA
```

`apply.ps1` fetches the RDS endpoint and DB credentials from Terraform
outputs and creates the Secret with `kubectl create secret`; nothing
sensitive is committed. `k8s/secret.example.yaml` and
`k8s/configmap.example.yaml` document the structure with placeholders.

## Verification

```bash
kubectl get pods,svc,hpa,networkpolicy -n task-board
kubectl logs deploy/task-board -n task-board
kubectl port-forward -n task-board svc/task-board 8080:80   # then open http://localhost:8080
```

Full check-by-check evidence (persistence, consistency, failed rollout,
netpol allow/block, egress, readiness, autoscaling):
`docs/evidence-task5.md`. The earlier in-memory behavior is recorded in
`docs/evidence-task3-1.md`.

Two acceptance proofs worth calling out:

- RDS is reachable from the cluster but not from outside:
  `Test-NetConnection <rds-endpoint> -Port 5432` → `TcpTestSucceeded :
  False` from a laptop, while a pod in `tools` TCP-connects to 5432
  successfully.
- NetworkPolicy is actually enforced: the VPC CNI add-on runs with
  `enableNetworkPolicy = "true"`; a request from the `default`
  namespace times out while one from `tools` returns 200.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `kubectl` to the API times out after `apply` | The EKS public endpoint allow-list pins your current IP; a DHCP change (reconnect) breaks access | Re-run `terraform apply` in `terraform/main` to refresh the caller-IP rule |
| Node group never becomes active; nodes stuck `NotReady` | Node security group not attached to the launch template (nodes can't reach DNS or the cluster) | Ensure the node SG is in `vpc_security_group_ids` of the launch template (it is, in `eks.tf`), then roll the node group |
| Pods `CreateContainerConfigError` | Non-numeric `USER` in Dockerfile or missing env values | Use a numeric UID (10001) and make sure ConfigMap/Secret exist before the Deployment |
| Pods crash-loop with `connection refused` on startup | DB unreachable before the table exists | Expected transient state; app retries in a background thread and turns ready once connected |
| HPA shows `<unknown>/60%` | metrics-server not ready yet, or no CPU request set | Wait a minute; `deployment.yaml` sets the CPU request so HPA math works |
| Deleting the DB egress netpol does not flip readiness | Pool keeps established TCP connections alive (VPC CNI does not cut them) | Restart the Deployment to force fresh connections — this is how the readiness check is demonstrated |
| `terraform apply` rejects `t3.medium` | AWS SCP on this account only allows Free-Tier-eligible instance types | `locals.tf` defaults to `["m7i-flex.large", "t3.small"]` for this environment |

## Teardown

```bash
cd terraform/main
terraform destroy          # EKS, nodes, NAT, EIP, RDS (skip_final_snapshot=true, no deletion protection), ECR
```

The ECR repository has `force_delete = true`, so leftover images do not
block destruction. The remote state bucket is *not* removed by
`terraform destroy` — delete `task-board-tfstate-248754609861-ap-south-1`
last (e.g. empty it and run `aws s3 rb`), and only after the destroy
succeeded.

Verify in the console that the cluster, EC2 instances, NAT gateway,
Elastic IP, and RDS instance are gone.

## Question answers

### Task 2.1 — What could go wrong if two people run `terraform apply` at the same time without state locking?

Two concurrent applies can read the same state snapshot and both try to
create the same resource (name collisions → "resource already exists"
failures), or write state at the same moment so one apply's state
overwrites the other's (lost resources — Terraform no longer tracks
them, so they leak and are not cleaned up by later applies/destroys).
Correlated plans can also deadlock: each holds resources the other
waits for, and neither has the latest state. With `use_lockfile = true`
the second apply fails fast with a "state lock" error instead of
corrupting anything.

### Task 4.2 — Kubernetes Secrets are base64-encoded. Is that encryption? Who can read a Secret in your cluster?

No — base64 is a reversible encoding, not encryption; anyone with the
manifest can decode it by hand. It exists so binary-safe values fit in
YAML. Real protection comes from RBAC and etcd encryption at rest. In
this cluster, a Secret is readable by anyone with
`get`/`list`/`watch` on Secrets in the namespace — by default that
means cluster-admin and the namespace's default service account in
tight setups, but practically: whoever holds `kubectl` credentials with
that RBAC (here, the cluster's admin user). Pods that mount or inject
the Secret see the plaintext values. The hardening path is least
privilege RBAC, etcd encryption with KMS, and (ideally) external secret
management — which is why the real credentials are only created at
deploy time (`kubectl create secret`), never committed.

### Task 4.5 — The RDS security group already restricts access to the database. What does the egress NetworkPolicy add?

Defense in depth on the other side of the connection. The RDS SG is
enforced at the database; the egress netpol is enforced at the pods and
answers a different question: what the *application* may connect to,
not who may connect to the database. If an app pod is compromised, the
egress policy stops it from exfiltrating data to other VPC CIDRs, the
internet, or cluster-internal services, and can only reach cluster DNS
and the database subnets. The DB SG can't express that constraint at
all — it has no view of pod egress. Together they pin the flow to
"task-board pods → database, port 5432, nothing else."

## Repository layout

```text
.
|-- devops-task-board/        app code (app.py -> PostgreSQL) + frontend + requirements.txt
|-- terraform/
|   |-- state-bootstrap/      one-time S3 state bucket
|   `-- main/                 VPC, EKS, RDS, ECR (real infrastructure)
|-- k8s/                      manifests + apply.ps1
|-- docs/
|   |-- architecture.md       diagram + request flow
|   |-- evidence-task3-1.md   v1 in-memory failure demo
|   `-- evidence-task5.md     all 8 validation checks
|-- test/                     original tests (not part of the assessment)
|-- Dockerfile, .dockerignore, .gitignore, SOLUTION.md, readme.md
```

`.gitignore` covers `*.tfstate*`, `*.tfvars`, `.terraform/`, `node_modules/`,
and local overrides; `.terraform.lock.hcl` **is** committed (per the
assessment's pinning requirement).
