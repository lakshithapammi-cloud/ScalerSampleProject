# Deploys the task-board stack to the EKS cluster.
# Reads database settings from the Terraform outputs - nothing secret
# is written to disk or committed.
#
# Usage:  .\k8s\apply.ps1
#         (run from the repository root after `terraform apply`)

$ErrorActionPreference = 'Stop'

# ---- 1. Namespaces -----------------------------------------------------
kubectl apply -f k8s/namespaces.yaml

# ---- 2. Values from Terraform ------------------------------------------
$out = terraform -chdir=terraform/main output -json | ConvertFrom-Json

$dbHost = ($out.rds_endpoint.value -split ':')[0]   # hostname without port
$dbPort = ($out.rds_endpoint.value -split ':')[1]
$dbName = $out.rds_db_name.value
$dbUser = $out.rds_username.value

# The password is sensitive: `terraform output` prompts/prints it only
# as a sensitive value, so it is fetched explicitly and kept in memory.
$dbPassword = terraform -chdir=terraform/main output -raw db_password

# ---- 3. ConfigMap (non-sensitive) --------------------------------------
kubectl create configmap task-board-db-config -n task-board `
  --from-literal=DB_HOST="$dbHost" `
  --from-literal=DB_PORT="$dbPort" `
  --from-literal=DB_NAME="$dbName" `
  --from-literal=DB_SSLMODE="require" `
  --dry-run=client -o yaml | kubectl apply -f -

# ---- 4. Secret (sensitive) ---------------------------------------------
kubectl create secret generic task-board-db -n task-board `
  --from-literal=DB_USER="$dbUser" `
  --from-literal=DB_PASSWORD="$dbPassword" `
  --dry-run=client -o yaml | kubectl apply -f -

# ---- 5. Workload -------------------------------------------------------
kubectl apply -f k8s/service.yaml
kubectl apply -f k8s/deployment.yaml

Write-Host 'Waiting for the deployment to become ready...'
kubectl rollout status deployment/task-board -n task-board --timeout=300s

# ---- 6. Network policies (after the workload is proven healthy) --------
kubectl apply -f k8s/netpol-default-deny.yaml
kubectl apply -f k8s/netpol-allow-app.yaml

# ---- 7. Autoscaling ----------------------------------------------------
kubectl apply -f k8s/hpa.yaml

Write-Host 'Done. Verify with:'
Write-Host '  kubectl get pods,svc,hpa,networkpolicy -n task-board'
