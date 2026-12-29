# Task 3.1 Evidence: in-memory storage fails on Kubernetes

Command history and output captured on 2026-12-29 against the v1 image
(2 replicas, no database).

## Setup

```bash
kubectl create deployment task-board-v1 \
  --image=248754609861.dkr.ecr.ap-south-1.amazonaws.com/devops-task-board:v1 \
  -n task-board --replicas=2

kubectl rollout status deployment/task-board-v1 -n task-board
# deployment "task-board-v1" successfully rolled out
kubectl get pods -n task-board -o wide
# task-board-v1-78dcb7cd4b-fxjdm   Running   10.0.11.215   ip-10-0-11-240
# task-board-v1-78dcb7cd4b-pd8br   Running   10.0.10.13    ip-10-0-10-124
```

## Inconsistency across replicas

A task was created through pod 1 only (port-forward to the pod), then both
pods were queried separately:

```bash
kubectl port-forward pod/task-board-v1-78dcb7cd4b-fxjdm 18081:8080 -n task-board
kubectl port-forward pod/task-board-v1-78dcb7cd4b-pd8br 18082:8080 -n task-board

POST /api/tasks {"title":"Created on Pod 1"}      # via pod 1
# {"id":4,"title":"Created on Pod 1","done":false}
```

Pod 1 list:

```json
[{"id":1,"title":"Build Docker image","done":true},
 {"id":2,"title":"Deploy application to Kubernetes","done":false},
 {"id":3,"title":"Configure Prometheus monitoring","done":false},
 {"id":4,"title":"Created on Pod 1","done":false}]
```

Pod 2 list:

```json
[{"id":1,"title":"Build Docker image","done":true},
 {"id":2,"title":"Deploy application to Kubernetes","done":false},
 {"id":3,"title":"Configure Prometheus monitoring","done":false}]
```

Pod 2 never sees the task created on pod 1. Each replica keeps its own
process-memory list, so the answer depends on which pod handles the request.

## Data loss on restart

```bash
kubectl rollout restart deployment/task-board-v1 -n task-board
kubectl rollout status deployment/task-board-v1 -n task-board
# deployment "task-board-v1" successfully rolled out
```

Task list after restart (any pod):

```json
[{"id":1,"title":"Build Docker image","done":true},
 {"id":2,"title":"Deploy application to Kubernetes","done":false},
 {"id":3,"title":"Configure Prometheus monitoring","done":false}]
```

Task id=4 is gone. Process memory is wiped when the pod is replaced, so
everything users created disappeared.

## Why this happens

Both problems have the same root cause: the task list lives in the
process memory of each Pod (`TASKS` list in `app.py`). Kubernetes treats
Pods as disposable: they are rescheduled on other nodes, replaced during
rollouts, and scaled out and in. Any state kept in the process dies with
the Pod, and N replicas means N independent copies of the state.
The fix (Task 3.2) is to move the data into a database that outlives
every Pod - RDS for PostgreSQL - and have all replicas share it.
