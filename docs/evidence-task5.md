# Task 5 Evidence: validation checks

All checks were executed against the live stack on 2026-12-29
(EKS `task-board-eks` in ap-south-1, app image `v2`, RDS PostgreSQL).
The request path used for most checks is a curl pod in the `tools`
namespace talking to the ClusterIP Service
(`http://task-board.task-board.svc.cluster.local`).

Note on quoting: task-creating POSTs were sent through
`sh -c "echo <base64> | base64 -d | curl -d @- ..."` so that PowerShell
would not mangle the JSON body.

---

## 1. Persistence

Create a task, restart the Deployment, list again.

```bash
# create
kubectl run mk1 --rm -i --restart=Never --image=curlimages/curl:latest -n tools -- \
  sh -c "echo <b64> | base64 -d | curl -s -X POST -H 'Content-Type: application/json' \
  --data-binary @- http://task-board.task-board.svc.cluster.local/api/tasks"
{"id": 1, "title": "Persistence check task", "done": false}

kubectl run ls1 ... -- curl -s http://task-board.../api/tasks
{"tasks": [{"id": 1, "title": "Persistence check task", "done": false}]}

kubectl rollout restart deployment/task-board -n task-board
deployment "task-board" successfully rolled out

kubectl run ls2 ... -- curl -s http://task-board.../api/tasks
{"tasks": [{"id": 1, "title": "Persistence check task", "done": false}]}
```

**Expected result: PASS.** The task survived the restart because it lives
in RDS, not in any Pod's memory.

## 2. Consistency

Port-forward to each Pod separately and query.

```bash
kubectl port-forward pod/task-board-6f97d96df4-hm27x 18096:8080 -n task-board
kubectl port-forward pod/task-board-6f97d96df4-jrctr 18097:8080 -n task-board
...
```

```
pod task-board-6f97d96df4-hm27x -> {"id":1,"title":"Persistence check task","done":false}
pod task-board-6f97d96df4-jrctr -> {"id":1,"title":"Persistence check task","done":false}
pod task-board-d758d7699-sl6p9  -> {"id":1,"title":"Persistence check task","done":false}
pod task-board-d758d7699-w67fg  -> {"id":1,"title":"Persistence check task","done":false}
```

(Four pods were checked because the check ran during a rolling update.)

**Expected result: PASS.** Every replica returns the identical list from
PostgreSQL. Contrast with the v1 behavior in `evidence-task3-1.md`.

## 3. Failed rollout

```bash
# point DB_HOST at a hostname that does not resolve
kubectl patch configmap task-board-db-config -n task-board --type merge \
  --patch-file badcm.json      # {"data":{"DB_HOST":"wrong-db-host.invalid"}}
kubectl rollout restart deployment/task-board -n task-board
```

After 45 s:

```
NAME                         READY   STATUS    RESTARTS   AGE
task-board-c4949b566-tsthf   0/1     Running   0          47s    <- new pod
task-board-d758d7699-sl6p9   1/1     Running   0          2m47s  <- old pod
task-board-d758d7699-w67fg   1/1     Running   0          2m53s  <- old pod
```

Request through the Service during the stalled rollout:

```
http-status:200     (old pods keep serving)
```

**Expected result: PASS.** The new Pods run (liveness `/healthcheck` does
not depend on the DB) but never become ready (readiness `/readyz` is
503). Because the Deployment uses `maxUnavailable: 0`, the rollout
stalls and the old Pods keep serving traffic.

Recovery:

```bash
kubectl patch configmap ... --patch-file goodcm.json   # correct DB_HOST
kubectl rollout restart deployment/task-board -n task-board
deployment "task-board" successfully rolled out
NAME                          READY   STATUS    RESTARTS   AGE
task-board-7c7967cb46-9qjng   1/1     Running   0          15s
task-board-7c7967cb46-rdzwx   1/1     Running   0          9s
task-board-c4949b566-tsthf    0/1     Terminating   0      98s
```

## 4. Network policy: allowed (tools -> app)

```bash
kubectl run ok1 --rm -i --restart=Never --image=curlimages/curl:latest -n tools -- \
  sh -c 'curl -s -o /dev/null -w "from-tools:%{http_code}\n" --max-time 8 \
  http://task-board.task-board.svc.cluster.local/healthcheck'
from-tools:200
```

**Expected result: PASS** (ingress from the `tools` namespace on 8080 is
allowed by `task-board-allow-ingress-from-tools`).

## 5. Network policy: blocked (default -> app)

```bash
kubectl run blocked1 --rm -i --restart=Never --image=curlimages/curl:latest -n default -- \
  sh -c 'curl -s -o /dev/null -w "from-default:%{http_code}\n" --max-time 8 \
  http://task-board.task-board.svc.cluster.local/healthcheck; echo curl-exit:$?'
from-default:000
curl-exit:28     # 28 = operation timed out
```

**Expected result: PASS.** The request times out - the default-deny
policy blocks everything that is not explicitly allowed. (Enabled by the
VPC CNI `enableNetworkPolicy = "true"` setting; without it, nothing
would be blocked.)

## 6. Egress policy

From inside an application pod:

```bash
kubectl exec task-board-7c7967cb46-9qjng -n task-board -- python -c "..."
BLOCKED-AS-EXPECTED: URLError [Errno 101] Network is unreachable
# https://www.example.com is not reachable

# but the database still works:
kubectl exec ... -- python -c "urllib.request.urlopen('http://127.0.0.1:8080/readyz')"
readyz: 200
```

**Expected result: PASS.** App pods may only talk to cluster DNS and to
the two database subnets; the internet is unreachable from them.

## 7. Readiness (DB unreachable)

The first attempt (delete the egress rule only) showed pods staying
ready, because the connection pool holds already-established TCP
connections that the VPC CNI does not cut off. A restart makes every
pod open fresh connections, which reproduces the intended scenario:

```bash
kubectl delete networkpolicy task-board-allow-egress-db -n task-board
kubectl rollout restart deployment/task-board -n task-board
```

```
NAME                          READY   STATUS    RESTARTS   AGE
task-board-7c7967cb46-9qjng   1/1     Running   0          3m23s
task-board-7c7967cb46-rdzwx   1/1     Running   0          3m17s
task-board-ccc9f6886-trf74    0/1     Running   0          42s    <- cannot reach DB

# 60 seconds later: still Running, still 0 restarts
task-board-ccc9f6886-trf74    0/1     Running   0          104s

# healthcheck through the Service keeps working:
healthcheck-during-block:200
```

Recovery (`kubectl apply -f k8s/netpol-allow-app.yaml` + restart):

```
task-board-574d9586-8j2p4     1/1     Running   0          16s
task-board-574d9586-wd8jv     1/1     Running   0          9s
```

**Expected result: PASS.** Unreachable database makes Pods report not
ready; the liveness probe does not restart them (they keep serving
`/healthcheck` with RESTARTS staying 0). Removing the block restores
readiness.

## 8. Autoscaling

Load generated from the `tools` namespace against the Service, so traffic
reaches all replicas (16 parallel curl loops, ~8 minutes):

```bash
kubectl run loadgen -n tools --image=curlimages/curl:latest -- \
  sh -c 'for i in $(seq 1 16); do (while true; do curl -s -o /dev/null \
    --max-time 5 http://task-board.task-board.svc.cluster.local/healthcheck; done) & done; sleep 480'
```

HPA during load (scale-out):

```
18:31:10  task-board  cpu: 25%/60%  2  5  4   <- scaled out from 2 to 4
18:32:14  task-board  cpu: 52%/60%  2  5  4
18:35:26  task-board  cpu: 52%/60%  2  5  4   (load spread across 4 pods)
```

After the load stopped (scale-in; note the several-minute stabilization):

```
18:40:02  task-board  cpu: 1%/60%   2  5  4
18:44:42  task-board  cpu: 1%/60%   2  5  3   <- scale-in begins
18:45:28  task-board  cpu: 1%/60%   2  5  2   <- back at minimum
```

**Expected result: PASS.** HPA scaled 2 -> 4 under load and back to the
minimum of 2 afterwards, keeping average CPU around the 60% target.
