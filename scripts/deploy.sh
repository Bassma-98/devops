#!/usr/bin/env bash
# Deploy an image tag on this host; restore the previous image if /health fails.
# Usage: deploy.sh <tag>
set -euo pipefail

# shellcheck source=/dev/null
source "${APP_ENV_FILE:-/etc/app.env}"

tag=${1:?usage: deploy.sh <tag>}
image="${IMAGE_REPO}:${tag}"
retries=${HEALTH_RETRIES:-30}
delay=${HEALTH_DELAY:-2}

start() {
  docker stop app >/dev/null 2>&1 || true
  docker rm -f app >/dev/null 2>&1 || true
  docker run -d --name app --restart unless-stopped \
    -p "${APP_PORT}:8080" \
    -e PORT=8080 -e APP_ENV="${APP_ENV}" \
    --read-only --tmpfs /tmp \
    --cap-drop ALL --security-opt no-new-privileges \
    --memory 256m --cpus 0.5 \
    --log-driver awslogs \
    --log-opt awslogs-region="${AWS_REGION}" \
    --log-opt awslogs-group="${LOG_GROUP}" \
    --log-opt awslogs-stream="app-$(date +%s)" \
    "$1"
}

healthy() {
  for ((i = 0; i < retries; i++)); do
    if curl -fsS --max-time 2 "http://127.0.0.1:${APP_PORT}/health" >/dev/null; then
      return 0
    fi
    sleep "$delay"
  done
  return 1
}

previous=$(docker inspect -f '{{.Config.Image}}' app 2>/dev/null || true)

# Pull before touching the running container: a bad tag causes no downtime.
docker pull "$image"

if start "$image" && healthy; then
  echo "DEPLOYED $image"
  exit 0
fi

echo "FAILED health check for $image" >&2
if [[ -n "$previous" ]]; then
  if start "$previous" && healthy; then
    echo "ROLLED BACK to $previous" >&2
  else
    echo "ROLLBACK to $previous ALSO FAILED" >&2
  fi
fi
exit 1
