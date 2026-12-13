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

## CI/CD Pipeline

GitHub Actions is used to automate code validation, Docker image building, security scanning, and image publishing.

**Workflow file:** `.github/workflows/ci-cd.yml`

### Pipeline Triggers

The pipeline runs automatically on:
- Pull requests.
- Pushes to the `main` branch.

### Pipeline Jobs

| Job | Description |
|---|---|
| Lint and Test | Installs dependencies using `npm ci`, runs ESLint, unit tests, and test coverage checks. |
| Dockerfile and Shell Script Lint | Validates the Dockerfile using Hadolint and shell scripts using ShellCheck. |
| Build Docker Image and Scan | Builds the Docker image and scans it for critical vulnerabilities using Trivy. |
| Build and Push Multi-Architecture Image | Builds and publishes Docker images for `linux/amd64` and `linux/arm64`. |

### Container Registry

Docker images are published to GitHub Container Registry (GHCR).

**Image name:**

`ghcr.io/bassma-98/devops`

The pipeline publishes two image tags:

- `1.0.0` — application version.
- Git commit SHA — identifies the source code revision used for the build.

The publishing job runs only after all preceding jobs succeed and when code is pushed to the `main` branch.

### Screenshots

 Pipeline evidence is available in the `screenshots/` directory, including:
- Local lint and test results.
- Test coverage report.
- Successful GitHub Actions pipeline.
- Published Docker image in GHCR.
