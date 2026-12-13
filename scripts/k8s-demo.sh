#!/usr/bin/env bash
# Run from the repo root: creates a k3d cluster, deploys 1.0.0, rolls to 1.1.0
# and back while sending requests, and saves the output to k8s-demo.log.
set -euo pipefail

cluster=devops
ns=devops-task
repo=ghcr.io/bassma-98/devops
url=http://localhost:8081

exec > >(tee k8s-demo.log) 2>&1

run() {
  echo "\$ $*"
  "$@"
}

for v in 1.0.0 1.1.0; do
  run docker build -q --build-arg APP_VERSION="$v" -t "$repo:$v" .
done

k3d cluster list "$cluster" >/dev/null 2>&1 ||
  run k3d cluster create "$cluster" -p "8081:80@loadbalancer"
run k3d image import "$repo:1.0.0" "$repo:1.1.0" -c "$cluster"

[[ -f k8s/secret.env ]] || cp k8s/secret.env.example k8s/secret.env
run kubectl apply -k k8s/
run kubectl -n "$ns" rollout status deployment/app --timeout=180s

for _ in $(seq 1 60); do
  curl -fs "$url/health" >/dev/null && break
  sleep 2
done
sleep 10
run curl -fsS "$url/"
echo

results=$(mktemp)
(
  while true; do
    curl -s -o /dev/null --max-time 2 -w '%{http_code}\n' "$url/" >>"$results" || true
    sleep 0.2
  done
) &
load=$!
trap 'kill "$load" 2>/dev/null || true' EXIT

run kubectl -n "$ns" set image deployment/app app="$repo:1.1.0"
run kubectl -n "$ns" rollout status deployment/app --timeout=180s
sleep 10
run curl -fsS "$url/"
echo

run kubectl -n "$ns" rollout undo deployment/app
run kubectl -n "$ns" rollout status deployment/app --timeout=180s
sleep 10
run curl -fsS "$url/"
echo

sleep 5
kill "$load"
total=$(wc -l <"$results")
failed=$(grep -cv '^200$' "$results" || true)
echo "Requests during update and rollback: $total, failed: $failed"

run kubectl -n "$ns" rollout history deployment/app
run kubectl -n "$ns" get deploy,pods,svc,ingress,hpa
