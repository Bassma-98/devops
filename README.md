# DevOps Task

## Run locally

```bash
docker compose up -d --build
curl http://localhost:8080/
curl http://localhost:8080/health
curl http://localhost:8080/metrics
docker compose logs app
docker compose down
```

## Test

```bash
npm ci
npm run lint
npm run test:coverage
```

## Configuration

| Variable | Default | Purpose |
|---|---|---|
| `PORT` | `8080` | Listen port (Compose and the Dockerfile expect 8080) |
| `LOG_LEVEL` | `info` | pino log level |
| `APP_ENV` | `development` | Environment name added to each log line |
| `APP_VERSION` | `package.json` version | Returned by `GET /` |
| `ENABLE_DEBUG_ROUTES` | `false` | Adds `/debug/error` to simulate errors |

## Container image

- Pin the base image: run `docker buildx imagetools inspect node:24-alpine3.23`, then set
  `NODE_IMAGE=node:24-alpine3.23@sha256:<digest>` in the Dockerfile.
- Final image size: 258 MB on disk (64.8 MB compressed).
