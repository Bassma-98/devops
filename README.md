# DevOps Task

A small Node.js web service that is tested, scanned, containerised, deployed to AWS EC2 and run on a local Kubernetes cluster.



| Step | What you do | Status |
|---|---|---|
| [1](#step-1-application-and-containerisation) | Run the app, tests and Docker image | Done |
| [2](#step-2-cicd-pipeline) | Check and publish the image with GitHub Actions | Done |
| [3](#step-3-aws-infrastructure-with-terraform) | Create an AWS server and deploy to it | Done |
| [4](#step-4-kubernetes) | Deploy to a local Kubernetes cluster | Done |
| [5](#Observability stack) | Prometheus, Grafana, Loki, Alloy, Node Exporter, cAdvisor | Done |
| [6](#step-6-health-check-script) | Monitor a server with `system_health.sh` | Done |

Also see [Architecture](#architecture), [Deployment and rollback](#deployment-and-rollback-strategy), [Design decisions](#design-decisions), [Security](#security-considerations), [Cost](#cost-estimate) and [Troubleshooting](#troubleshooting).

## Architecture

### Commit to EC2

```mermaid
flowchart LR
  dev[Commit / Pull request] --> ci["CI: ESLint, tests, coverage,<br/>Hadolint, ShellCheck"]
  ci --> scan[Docker build + Trivy scan]
  scan -->|push to main| reg["GHCR<br/>amd64 + arm64"]
  reg -->|OIDC + SSM| ec2["EC2: deploy.sh<br/>health check, rollback"]
  ec2 --> cw[CloudWatch Logs]
  tf[Terraform] --> ec2
  tf --> state[(S3 state)]
```

### Kubernetes

```mermaid
flowchart LR
  user[Client] --> ing[Traefik Ingress] --> svc[Service] --> pods["Deployment<br/>2 to 5 pods"]
  cm[ConfigMap] --> pods
  sec[Secret] --> pods
  hpa[HPA on CPU] --> pods
```

The application already exposes Prometheus metrics at `/metrics` and writes JSON logs to stdout. The stack that collects them is built in Step 5 (#step-5-observability-stack).

## Before  starting

| Tool | Needed for | Check it is installed |
|---|---|---|
| Git | All steps | `git --version` |
| Docker with Compose | Steps 1, 2, 4 | `docker compose version` |
| Node.js 24 (22 or later works) and npm | Step 1 | `node --version` |
| AWS CLI and an AWS account | Step 3 | `aws --version` |
| Terraform 1.10+ | Step 3 | `terraform version` |
| kubectl and k3d | Step 4 | `kubectl version --client` and `k3d version` |

Get the code:

```bash
git clone https://github.com/Bassma-98/devops.git
cd devops
```

All commands start from this folder unless a step says otherwise.

## Step 1: Application and containerisation

### 1.1 Run the tests

```bash
npm ci                  # install exact dependency versions
npm run lint            # check code style
npm test                # run unit tests
npm run test:coverage   # fails below 80% line coverage
```

![Tests and coverage](screenshots/01-tests.png)

### 1.2 Run the app with Docker Compose

```bash
docker compose up -d --build            # build and start
docker compose ps                       # wait for "healthy"
curl http://localhost:8080/
curl http://localhost:8080/health
curl http://localhost:8080/metrics
docker compose logs app                 # JSON logs
docker image ls devops-task-app         # image size
docker compose down                     # stop
```

![Compose and image](screenshots/01-compose-and-image.png)

| Endpoint | Purpose |
|---|---|
| `GET /` | Message, status and version |
| `GET /health` | Liveness and readiness check; returns 503 during shutdown |
| `GET /metrics` | Request count, error count and latency histogram |

### 1.3 Configuration

| Variable | Default | Purpose |
|---|---|---|
| `PORT` | `8080` | Listen port (Compose and the Dockerfile expect 8080) |
| `LOG_LEVEL` | `info` | pino log level |
| `APP_ENV` | `development` | Environment name added to each log line |
| `APP_VERSION` | `package.json` version | Returned by `GET /` |
| `ENABLE_DEBUG_ROUTES` | `false` | Adds `/debug/error` to simulate errors |

Invalid `PORT` or `LOG_LEVEL` values stop the app at startup. On `SIGTERM` the app stops accepting connections, finishes running requests and exits, with a 10-second limit.

### 1.4 What the Dockerfile does

- Multi-stage build on `node:24-alpine3.23`, pinned by digest.
- Runs as UID `1000`, with npm removed from the final image.
- Includes a `HEALTHCHECK`, OCI labels and an allow-list `.dockerignore`.
- Final size: 258 MB on disk (64.8 MB compressed).

## Step 2: CI/CD pipeline

Workflows: `.github/workflows/ci-cd.yml` and `.github/workflows/deploy.yml`.

| Job | Pull request | Push to `main` | What it does |
|---|---|---|---|
| Lint and Test | Yes | Yes | ESLint, unit tests, coverage |
| Dockerfile and Shell Script Lint | Yes | Yes | Hadolint and ShellCheck |
| Build Docker Image and Scan | Yes | Yes | Fails on fixable CRITICAL vulnerabilities (Trivy) |
| Build and Push | No | Yes | `linux/amd64` and `linux/arm64` with layer caching, pushed to GHCR |
| Deploy to EC2 | No | Yes, if `EC2_INSTANCE_ID` is set | Deploys over SSM with health check and rollback |

### 2.1 Run the same checks on your machine (optional)

```bash
docker run --rm -i hadolint/hadolint < Dockerfile
shellcheck scripts/*.sh
docker compose build
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock aquasec/trivy image \
  --severity CRITICAL --ignore-unfixed --exit-code 1 devops-task-app:local
```

### 2.2 Trigger the pipeline

```bash
git checkout -b my-change
# edit files
git add .
git commit -m "Describe the change"
git push -u origin my-change
```

Open a pull request on GitHub, wait for the checks to pass, then merge. Merging publishes `ghcr.io/bassma-98/devops` with two tags: the version from `package.json` and the Git commit SHA.

In a fork, change the image name in `terraform/variables.tf` and `scripts/k8s-demo.sh`. After the first publish, make the GHCR package public (**Packages > your package > Package settings**) so EC2 can pull it.

### Evidence

Pull request checks:

![Pull request checks](screenshots/pr-checks.png)

Pipeline run on `main`, including the deploy:

![Pipeline and deploy](screenshots/pipeline-deploy.png)

Deploy job log:

![Deploy log](screenshots/deploy-log.png)

## Step 3: AWS infrastructure with Terraform

**This creates real AWS resources that can cost money. Destroy them when you finish (3.8).**

Terraform in `terraform/` creates:

- A `t3.micro` EC2 instance in the default VPC, with IMDSv2 required and an encrypted disk.
- A security group allowing the app port in and HTTPS out. There is no SSH.
- An instance role for SSM and for writing to one CloudWatch log group.
- A deploy role that GitHub Actions assumes through OIDC.
- A CloudWatch log group (14 days for staging, 90 for production).

### 3.1 Log in to AWS

Use an IAM user or IAM Identity Center with MFA, not the root account. `devops` is the name of the AWS CLI profile.

```bash
export AWS_PROFILE=devops
export AWS_REGION=us-east-1
aws sts get-caller-identity          # confirms who you are
```

If you signed in with `aws login` and Terraform cannot find your credentials, run:

```bash
eval "$(aws configure export-credentials --format env)"
```

### 3.2 One-time setup

To use another account or repository, first change the bucket name in `terraform/envs/*.backend.hcl` and `github_oidc_subject_prefix` in `terraform/envs/*.tfvars`.

```bash
# S3 bucket for Terraform state
terraform -chdir=terraform/bootstrap init
terraform -chdir=terraform/bootstrap apply -var state_bucket=<bucket-name>

# Lets GitHub Actions log in to AWS. Skip if the account already has it.
aws iam create-open-id-connect-provider \
  --url https://token.actions.githubusercontent.com \
  --client-id-list sts.amazonaws.com
```

### 3.3 Create the server

The image tag `1.0.0` must already exist in GHCR (Step 2).

```bash
cd terraform
terraform init -reconfigure -backend-config=envs/production.backend.hcl
terraform plan -var-file=envs/production.tfvars -out=prod.tfplan
terraform apply prod.tfplan
```

For staging, use `staging` in place of `production`. Each environment has its own state file.

### 3.4 Check the app

Wait a few minutes for the server to install Docker, then:

```bash
curl "$(terraform output -raw app_url)/health"    # {"status":"ok"}
```

### 3.5 Connect the pipeline

In GitHub, open **Settings > Secrets and variables > Actions > Variables** and add these repository variables:

| Variable | Value |
|---|---|
| `AWS_REGION` | `us-east-1` |
| `AWS_DEPLOY_ROLE_ARN` | `terraform output -raw deploy_role_arn` |
| `EC2_INSTANCE_ID` | `terraform output -raw instance_id` |

No secrets need to be added manually: AWS access uses GitHub OIDC, and GHCR uses the built-in `GITHUB_TOKEN`. The next merge to `main` deploys to the server.

### 3.6 Check the logs

```bash
aws logs describe-log-groups --log-group-name-prefix /devops-task/production/app \
  --query 'logGroups[*].[logGroupName,retentionInDays]' --output table

aws logs tail /devops-task/production/app --since 10m
```

### 3.7 Test automatic rollback

This deploys `nginx`, which has no `/health` endpoint, so the script must restore the previous image. The app is unavailable while the test runs.

```bash
ID=$(terraform output -raw instance_id)

cat > /tmp/rollback.json <<'EOF'
{"commands":["sed 's|^IMAGE_REPO=.*|IMAGE_REPO=nginx|' /etc/app.env > /tmp/bad.env","APP_ENV_FILE=/tmp/bad.env /usr/local/bin/deploy.sh alpine; echo exit=$?; curl -s http://127.0.0.1:8080/health"]}
EOF

CMD=$(aws ssm send-command --instance-ids "$ID" --document-name AWS-RunShellScript \
  --parameters file:///tmp/rollback.json --query Command.CommandId --output text)

sleep 100

aws ssm get-command-invocation --command-id "$CMD" --instance-id "$ID" \
  --query '[StandardOutputContent,StandardErrorContent]' --output text
```

Expected: `exit=1`, a `{"status":"ok"}` from the restored app, and `ROLLED BACK to ...`.


### 3.8 Destroy

```bash
terraform destroy -var-file=envs/production.tfvars
terraform state list                  # should print nothing
cd ..
```

Then delete the `EC2_INSTANCE_ID` variable in GitHub. The state bucket remains; to remove it, empty all object versions in the S3 console and delete the bucket.

### Evidence

`terraform plan`:

![Terraform plan](screenshots/terraform-plan.png)

`terraform apply`:

![Terraform apply](screenshots/terraform-apply.png)

Remote state in a versioned S3 bucket (locking uses the S3 lock file):

![State in S3](screenshots/s3-state.png)

EC2 instance:

![EC2 instance](screenshots/ec2-instance.png)

CloudWatch log retention and application logs:

![CloudWatch retention](screenshots/cloudwatch-retention.png)

![CloudWatch logs](screenshots/cloudwatch-logs.png)

## Step 4: Kubernetes

### 4.1 Run everything with one command

```bash
./scripts/k8s-demo.sh
```

The script builds versions `1.0.0` and `1.1.0`, creates a k3d cluster, deploys the app, performs a rolling update and rolls back, while sending requests throughout. Output is saved to `k8s-demo.log`.

### 4.2 Or run it step by step

```bash
docker build --build-arg APP_VERSION=1.0.0 -t ghcr.io/bassma-98/devops:1.0.0 .
docker build --build-arg APP_VERSION=1.1.0 -t ghcr.io/bassma-98/devops:1.1.0 .

k3d cluster create devops -p "8081:80@loadbalancer"
k3d image import ghcr.io/bassma-98/devops:1.0.0 ghcr.io/bassma-98/devops:1.1.0 -c devops

cp k8s/secret.env.example k8s/secret.env
kubectl apply -k k8s/
kubectl -n devops-task rollout status deployment/app
curl http://localhost:8081/                        # version 1.0.0

# Rolling update
kubectl -n devops-task set image deployment/app app=ghcr.io/bassma-98/devops:1.1.0
kubectl -n devops-task rollout status deployment/app
curl http://localhost:8081/                        # version 1.1.0

# Rollback
kubectl -n devops-task rollout undo deployment/app
kubectl -n devops-task rollout status deployment/app
curl http://localhost:8081/                        # version 1.0.0

# Inspect
kubectl -n devops-task get deploy,pods,svc,ingress,hpa
```

Without Ingress, use port-forwarding:

```bash
kubectl -n devops-task port-forward svc/app 8081:80
```

Delete the cluster when finished:

```bash
k3d cluster delete devops
```

### 4.3 What is deployed

The `k8s/` directory (Kustomize) contains:

- A Deployment with two replicas and a rolling update (`maxSurge: 1`, `maxUnavailable: 0`).
- Liveness and readiness probes on `/health`.
- CPU and memory requests and limits.
- A non-root container (UID `1000`) with a read-only root filesystem and no Linux capabilities.
- A Service, Ingress, ConfigMap, Secret and PodDisruptionBudget.
- A HorizontalPodAutoscaler (2 to 5 replicas, 70% CPU target).

### 4.4 Rolling update and rollback output

Old pods stay available until new pods pass readiness checks. A 5-second `preStop` delay lets traffic drain before a pod stops.

Output of the demo (setup and repeated "Waiting" lines removed):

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

### 4.5 Autoscaling

```bash
kubectl -n devops-task get hpa     # CPU shows a percentage after a minute or two
```

![Kubernetes autoscaling](screenshots/Kubernetes.png)

### 4.6 Secrets

`k8s/secret.env` is ignored by Git, and Kustomize generates a Secret from it. Only `secret.env.example` is committed. The value is a placeholder, because the app does not need a secret yet.

### 4.7 Production changes for Amazon EKS

- AWS Load Balancer Controller for an Application Load Balancer, with TLS certificates from ACM.
- AWS Secrets Manager with External Secrets Operator.
- Karpenter or Cluster Autoscaler for node capacity.
- EKS Pod Identity or IAM Roles for Service Accounts for AWS permissions.
- Nodes and pods spread across multiple Availability Zones.

## Step 5: Observability Stack

This step adds a complete local monitoring and logging stack using Prometheus, Grafana, Loki, Grafana Alloy, Node Exporter and cAdvisor.

### 5.1 Architecture

The monitoring stack collects application metrics, host metrics, container metrics and application logs.

```mermaid
flowchart TD
    app["Node.js Application"]

    app -->|" /metrics "| prom["Prometheus"]
    app -->|"JSON logs to stdout"| alloy["Grafana Alloy"]

    node["Node Exporter"] -->|"Host metrics"| prom
    cadvisor["cAdvisor"] -->|"Container metrics"| prom

    alloy -->|"Container logs"| loki["Loki"]

    prom --> grafana["Grafana"]
    loki --> grafana

    grafana --> dashboards["Application, Host & Container Dashboards"]
    prom --> alerts["4 Prometheus Alert Rules"]
```

### 5.2 Components

| Component | Purpose |
|---|---|
| Prometheus | Collects and stores metrics from the application, Node Exporter and cAdvisor |
| Grafana | Displays metrics and logs through provisioned dashboards |
| Loki | Stores and makes container logs searchable |
| Grafana Alloy | Discovers Docker containers and forwards their logs to Loki |
| Node Exporter | Exposes host CPU, memory, disk and network metrics |
| cAdvisor | Exposes container resource usage metrics |

### 5.3 Start the monitoring stack

The monitoring configuration is maintained in `docker-compose.monitoring.yml`.

Create the shared internal Docker network if it does not already exist:

```bash
docker network create --driver bridge --internal devops-monitoring
```

Create a `.env` file in the project root containing Grafana credentials:

```env
GRAFANA_ADMIN_USER=admin
GRAFANA_ADMIN_PASSWORD=your-strong-password
```

Protect the credentials:

```bash
chmod 600 .env
```

The `.env` file is excluded from Git.

Start the application and monitoring stack:

```bash
docker compose up -d --build
docker compose -f docker-compose.monitoring.yml up -d
```

Check the running containers:

```bash
docker compose ps
docker compose -f docker-compose.monitoring.yml ps
```

Open Grafana:

`http://localhost:3000`

Sign in using the credentials configured in `.env`.

### 5.4 Metrics collection

Prometheus uses a 15-second scrape interval and collects metrics from three targets:

| Job | Target | Metrics |
|---|---|---|
| app | `app:8080` | Application metrics from `/metrics` |
| node | `node-exporter:9100` | Host resource metrics |
| cadvisor | `cadvisor:8080` | Container resource metrics |

Prometheus retains metrics for 7 days.

The application exposes request counts, HTTP error counts and request latency histograms.

### 5.5 Log collection

Grafana Alloy uses Docker service discovery to collect logs from containers.

Application logs are written as JSON to stdout. Alloy parses the application log fields, including `level` and request `path`, and forwards the logs to Loki.

The `level` field is used as a label. The request path remains a parsed field rather than a label to avoid unnecessary label cardinality.

Loki retains logs for 7 days.

Logs can be explored in Grafana using the Loki datasource.

### 5.6 Grafana dashboards

Three dashboards are provisioned from JSON files in `monitoring/grafana/dashboards/`.

**Application dashboard**

- HTTP request rate.
- HTTP error rate.
- p50, p95 and p99 request latency.
- Application logs alongside application metrics.

![Application dashboard](screenshots/Step-5-application-1.png)

![Application dashboard - additional panels](screenshots/Step-5-application-2.png)

**Host dashboard**

- CPU usage.
- Memory usage.
- Disk usage.
- Network activity.

![Host dashboard](screenshots/Step-5-host.png)

**Container dashboard**

- Per-container CPU usage.
- Per-container memory usage.
- Memory usage relative to the configured container limit.

![Container dashboard](screenshots/Step-5-container.png)

**Loki logs**

![Loki logs in Grafana Explore](screenshots/Step-5-loki.png)

### 5.7 Alert rules

Four alert rules are configured in `monitoring/prometheus/alerts.yml`.

| Alert | Condition | Evaluation duration |
|---|---|---|
| ApplicationDown | Application scrape target is down | 1 minute |
| HighErrorRate | HTTP 5xx error rate exceeds 5% | 5 minutes |
| HostDiskUsageHigh | Host root filesystem usage exceeds 80% | 5 minutes |
| ContainerMemoryNearLimit | Container memory usage exceeds 90% of its limit | 2 minutes |

The `for` duration prevents alerts from firing because of brief fluctuations.

Why these values:

- **ApplicationDown (1 minute):** an outage is urgent, but waiting about four scrapes ignores a short restart.
- **HighErrorRate (5%, 5 minutes):** ignores isolated failures and catches a sustained problem.
- **HostDiskUsageHigh (80%, 5 minutes):** leaves time to clean up before the disk fills.
- **ContainerMemoryNearLimit (90%, 2 minutes):** warns before an out-of-memory kill. The wait is short because memory can grow quickly.

Rules are evaluated by Prometheus and can be inspected through its Alerts and Rules pages.

### 5.8 Security and resource considerations

- Only Grafana is published to the host, on port 3000.
- Prometheus, Loki, Alloy, Node Exporter and cAdvisor remain on the internal monitoring network.
- Grafana credentials are supplied through environment variables rather than committed configuration files.
- All monitoring images use explicit version tags.
- Prometheus and Loki data are stored in Docker volumes.
- Alloy requires read-only access to the Docker socket to discover containers and collect their logs.
- Node Exporter uses read-only host filesystem mounts and host PID access to collect host metrics.
- cAdvisor requires privileged access and host filesystem mounts to collect container resource metrics.

These host-level mounts and permissions are necessary for the monitoring components to collect their respective metrics.

### 5.9 Troubleshooting an application error spike

When the Application dashboard shows an increase in HTTP errors:

1. Open the Application dashboard in Grafana and inspect the request rate, error rate and latency panels.
2. Open the Loki logs panel or Grafana Explore.
3. Filter application logs using the `service="app"` selector.
4. Inspect the log level, request path and error messages to identify the affected endpoint.
5. Check the application container logs:

```bash
docker compose logs --tail=100 app
```

6. Check application health:

```bash
curl -i http://localhost:8080/health
```

7. Check the Prometheus alert status and investigate the relevant application errors before considering a restart or rollback.

This workflow connects application metrics with the corresponding logs to help identify the source of an error spike.

## Step 6: Health check script

`scripts/system_health.sh` reports CPU usage, memory usage, disk usage of mounted filesystems (`tmpfs` and `devtmpfs` excluded), load average and the top 5 processes by memory.

It needs Linux and `jq` (`sudo apt-get install -y jq`).

```mermaid
flowchart TD
  cron["cron, every 5 minutes"] --> args
  manual[Manual run] --> args[Read flags]
  args -->|invalid option or missing command| crit([Exit 2])
  args --> collect["Collect CPU, memory, disk,<br/>load, top 5 processes"]
  collect --> check{Any threshold exceeded?}
  check -->|yes| warn["Print WARNING to stderr"]
  check -->|no| report["Build text or JSON report"]
  warn --> report
  report --> rotate["Rotate log if 1 MiB or larger"]
  rotate --> log["Print report and append to health_log.txt"]
  log --> code{Warning raised?}
  code -->|no| ok([Exit 0])
  code -->|yes| w([Exit 1])
```

### 6.1 Run it

```bash
./scripts/system_health.sh          # text report
./scripts/system_health.sh --json   # JSON report
./scripts/system_health.sh --help   # all options
```

Each run prints the report and appends it to `health_log.txt` in the current directory.

### 6.2 Thresholds and exit codes

| Flag | Default | Warns when |
|---|---|---|
| `--cpu` | 90 | CPU usage is above this percentage |
| `--mem` | 85 | Memory usage is above this percentage |
| `--disk` | 80 | Any reported filesystem is above this percentage |

| Exit code | Meaning |
|---|---|
| `0` | Healthy |
| `1` | A threshold was exceeded; `[WARNING]` is printed to stderr |
| `2` | Critical: the script could not run correctly, for example an invalid option or a missing command |

To test the warnings:

```bash
./scripts/system_health.sh --cpu 0 --mem 0 --disk 0
echo $?   # 1
```

### 6.3 Log rotation

When `health_log.txt` reaches 1 MiB, the next run renames it to `health_log.txt.1`. Up to five old files are kept.

### 6.4 Run every 5 minutes

Run `crontab -e` and add this line, replacing the path with your clone:

```cron
*/5 * * * * cd /path/to/devops && ./scripts/system_health.sh >/dev/null 2>&1
```

The `cd` makes the log land in the repository folder. Check it with `crontab -l` and `tail health_log.txt`. Cron output is discarded, so warnings and exit codes are not sent anywhere; only the measurements are logged.

### Evidence

Text report (exit code 0):

![Health check](screenshots/step-6a-health-check.png)

JSON report:

![JSON output, first part](screenshots/step-6b-json-output.png)

![JSON output, second part](screenshots/step-6b2-json-output.png)

Warnings (exit code 1):

![Warning test](screenshots/step-6c-warning-test.png)

ShellCheck with no warnings:

![ShellCheck](screenshots/step-6d-shellcheck.png)

Log rotation:

![Log rotation](screenshots/step-6e-log-rotation.png)

Cron schedule and a scheduled run:

![Cron schedule](screenshots/step-6f-cron-schedule.png)

![Cron execution](screenshots/step-6g-cron-execution.png)

Invalid option (exit code 2):

![Critical exit code](screenshots/step-6h-critical-exit-code.png)

## Deployment and rollback strategy

**Release:** open a pull request, wait for the checks, then merge. The push to `main` builds the image, pushes it and deploys that commit SHA to production. Staging can be provisioned with the same code, but the pipeline does not deploy to it.

**On the server,** `scripts/deploy.sh`:

1. Pulls the new image first, so a bad tag causes no downtime.
2. Replaces the running container.
3. Checks `/health`, with up to 30 attempts.
4. If the check fails, starts the previous image again and reports failure to the pipeline.

The container is replaced in place, so each EC2 deploy has a few seconds of downtime. The zero-downtime demonstration applies to Kubernetes.

**Manual rollback** to an earlier commit:

```bash
aws ssm send-command --instance-ids <instance-id> \
  --document-name AWS-RunShellScript \
  --parameters "commands=['/usr/local/bin/deploy.sh <previous-sha>']"
```

The automatic rollback test is in [step 3.7](#37-test-automatic-rollback).

## Design decisions

| Decision | Reason | Trade-off |
|---|---|---|
| Alpine instead of distroless | Has a shell for debugging and is simple to build | Larger, with more packages to patch |
| Single EC2 instance instead of ECS or EKS | Meets the task at the lowest cost and complexity | No high availability or autoscaling |
| SSM instead of SSH | No open port 22 and no keys to manage | Depends on the SSM agent |
| GHCR instead of ECR | Works with the built-in `GITHUB_TOKEN` | The package must be public for EC2 to pull it |
| Commit SHA and version tags | SHA identifies exactly what is running | The version tag is overwritten until `package.json` is updated |
| GitHub OIDC | No long-lived AWS keys in GitHub | Needs a one-time provider and trust policy |
| S3 lock file for state | No DynamoDB table needed | Requires Terraform 1.10+ |
| Route pattern as the metric label | Keeps cardinality low | Unknown URLs are grouped as `unmatched` |

## Security considerations

- **Secrets:** none are committed. The pipeline uses OIDC and `GITHUB_TOKEN`.
- **Scanning:** Trivy blocks fixable CRITICAL vulnerabilities. Unfixed ones are ignored (`ignore-unfixed: true`).
- **IAM:** the instance can write only to its own log group, plus the AWS managed SSM policy. The deploy role can send commands only to this instance, but `AWS-RunShellScript` allows any shell command on it.
- **Container:** non-root, read-only filesystem, all capabilities dropped, resource limits.
- **Network:** the demo opens port 8080 to `0.0.0.0/0` over plain HTTP, including `/metrics`. Production needs a load balancer with TLS, restricted access to `/metrics` and narrower CIDRs.

## Cost estimate

Approximate on-demand prices in `us-east-1`, before tax and Free Tier. Check current AWS pricing before relying on them.

| Item | Current setup, per month |
|---|---|
| EC2 `t3.micro` (730 hours) | $7.60 |
| Public IPv4 address | $3.65 |
| 10 GB gp3 disk | $0.80 |
| CloudWatch Logs (about 1 GB) | $0.55 |
| S3 state | under $0.10 |
| **Total** | **about $13** |

A highly available version with two instances and an Application Load Balancer would cost about $50 per month at low traffic, mainly for the load balancer, the second instance and extra public IPv4 addresses.

## Troubleshooting

| Problem | Fix |
|---|---|
| `ExpiredToken` from Terraform | Log in again, then repeat 3.1 |
| `curl` to EC2 fails just after `apply` | Wait a few minutes; the server is still installing Docker |
| EC2 cannot pull the image | Make the GHCR package public and check that the tag exists |
| Deploy job is skipped | Set `EC2_INSTANCE_ID`, then merge to `main` again |
| Deploy job fails after `destroy` | Delete `EC2_INSTANCE_ID` |
| HPA shows `<unknown>` | Wait a minute or two for metrics |
| Port 8080 or 8081 already in use | Stop the other program or container |

## What I would improve with more time

- Write `system_health.sh` with a systemd timer.
- Put the app behind a load balancer with TLS, across two Availability Zones.
- Deploy to staging first, with manual approval for production.
- Fail the pipeline if a version tag already exists.
- Replace `AWS-RunShellScript` with a custom SSM document that only runs `deploy.sh`.
- Create the OIDC provider in the Terraform bootstrap.
- Send `system_health.sh` warnings to Slack or Discord.

## Use of AI tools

I used AI tools (Claude) to check the repository against the task requirements and to draft this documentation.
