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

## Kubernetes

### Running the demo

Prerequisites: Docker, kubectl and k3d. Run this from the repository root:

```bash
./scripts/k8s-demo.sh
```

The script builds versions `1.0.0` and `1.1.0` locally, creates a k3d cluster, deploys the application, performs a rolling update and then rolls back. It also sends requests during the update and rollback to check whether any fail.

The application is available at `http://localhost:8081` through the Traefik Ingress. Without Ingress, use port-forwarding:

```bash
kubectl -n devops-task port-forward svc/app 8081:80
```

To delete the cluster when finished:

```bash
k3d cluster delete devops
```

### Kubernetes resources

The `k8s/` directory contains:

- Deployment with two replicas and a rolling update configuration.
- Liveness and readiness probes using `/health`.
- CPU and memory requests and limits.
- Non-root container running as UID `1000`, with a read-only root filesystem.
- Service and Ingress for application access.
- ConfigMap and Secret for configuration.
- PodDisruptionBudget to help maintain availability during voluntary disruptions.
- HorizontalPodAutoscaler that scales between 2 and 5 replicas to keep average CPU use around 70% of the requested CPU.

### Rolling update and rollback

The Deployment uses `maxUnavailable: 0`, so existing pods remain available while replacement pods start and pass their readiness checks. A five-second `preStop` delay gives Kubernetes time to stop sending traffic to a pod before it terminates.

The application updated from `1.0.0` to `1.1.0` and then rolled back to `1.0.0` (setup and repeated "Waiting" lines removed):

```text
$ curl -fsS http://localhost:8081/
{"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}
$ kubectl -n devops-task set image deployment/app app=ghcr.io/bassma-98/devops:1.1.0
deployment.apps/app image updated
$ kubectl -n devops-task rollout status deployment/app --timeout=180s
deployment "app" successfully rolled out
$ curl -fsS http://localhost:8081/
{"message":"Hello from DevOps Task!","status":"running","version":"1.1.0"}
$ kubectl -n devops-task rollout undo deployment/app
deployment.apps/app rolled back
$ kubectl -n devops-task rollout status deployment/app --timeout=180s
deployment "app" successfully rolled out
$ curl -fsS http://localhost:8081/
{"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}
Requests during update and rollback: 273, failed: 0
```

### Autoscaling

![Kubernetes autoscaling](screenshots/Kubernetes.png)

### Secrets

The `k8s/secret.env` file is ignored by Git and is used by Kustomize to generate a Kubernetes Secret. Only `secret.env.example` is included in the repository. The current value is a placeholder because the application does not require a secret yet.

### Production considerations for Amazon EKS

For a production deployment on Amazon EKS, I would make these changes:

- Use AWS Load Balancer Controller to provision an Application Load Balancer, with TLS certificates from ACM.
- Store secrets in AWS Secrets Manager and use External Secrets Operator to make them available in Kubernetes.
- Use Karpenter or Cluster Autoscaler to manage node capacity.
- Use EKS Pod Identity or IAM Roles for Service Accounts to grant workloads AWS permissions.
- Distribute nodes and pods across multiple Availability Zones.
