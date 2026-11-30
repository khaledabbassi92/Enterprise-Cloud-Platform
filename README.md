# Enterprise Cloud Platform

<<<<<<< HEAD
A reproducible local cloud-foundation project. This implementation deliberately starts with **Milestone 1** and makes it independently runnable before adding Kubernetes and application services.

## What it provisions

- LocalStack in Docker Compose
- Terraform-managed S3 bucket, SQS queue, and DynamoDB table
- PowerShell scripts for startup, readiness, validation, and shutdown
- GitHub Actions workflow for Terraform formatting and validation

All cloud resources are local emulations. This does not create AWS resources or incur AWS charges.

## Prerequisites

- Docker Desktop with the Docker engine running
- Docker Compose v2 (`docker compose version`)
- Terraform 1.6 or newer (`terraform version`)
- PowerShell 7 recommended (Windows PowerShell 5.1 should also work)

## Windows PowerShell: start from the repository root

```powershell
Copy-Item .env.example .env
docker compose -f infrastructure/docker/compose.yaml config
docker compose -f infrastructure/docker/compose.yaml up -d
.\automation\scripts\wait-for-localstack.ps1
terraform -chdir=infrastructure/terraform init
terraform -chdir=infrastructure/terraform fmt -check
terraform -chdir=infrastructure/terraform validate
terraform -chdir=infrastructure/terraform plan
terraform -chdir=infrastructure/terraform apply -auto-approve
.\automation\scripts\validate-foundation.ps1
```

To inspect created resources:

```powershell
aws --endpoint-url=http://localhost:4566 s3 ls
aws --endpoint-url=http://localhost:4566 sqs list-queues
aws --endpoint-url=http://localhost:4566 dynamodb list-tables
```

AWS CLI is optional for the project scripts; install it only if you want to run the inspection commands above. The scripts validate Terraform outputs and LocalStack health without requiring AWS CLI.

## Stop

```powershell
docker compose -f infrastructure/docker/compose.yaml down
```

This keeps the named LocalStack volume. To delete local state and all emulated resources:

```powershell
docker compose -f infrastructure/docker/compose.yaml down -v
```

## Troubleshooting

- If Docker commands fail, start Docker Desktop and wait until its engine is ready.
- If port 4566 is already occupied, stop the process using it or change the host port in `infrastructure/docker/compose.yaml` and update `LOCALSTACK_ENDPOINT` in `.env`.
- If Terraform reports an endpoint/connection error, run `.\automation\scripts\wait-for-localstack.ps1` and retry `terraform apply`.
- If Terraform state is out of sync after deleting the LocalStack volume, run `terraform -chdir=infrastructure/terraform destroy -auto-approve` (while LocalStack is running), then apply again.

## Scope and next milestones

This ZIP implements and validates the infrastructure foundation only. Kubernetes networking, FastAPI/PostgreSQL/Redis, identity/security integrations, and observability are intentionally not represented as completed features yet. They should be added as subsequent milestones and integrated against this working foundation.
=======
A local-first cloud platform engineering lab that provisions AWS-compatible infrastructure, runs a containerized API, and deploys the same workload to a local Kubernetes cluster.

**Design goals:** zero cloud spend, reproducible setup, infrastructure as code, automated tests, security guardrails, and operational documentation.

> This is a learning and portfolio platform. LocalStack emulates selected AWS APIs; it is not a substitute for validating behavior, IAM, networking, availability, or costs in a real AWS account.

## Architecture

```mermaid
flowchart TB
  Dev[Developer workstation] --> Compose[Docker Compose]
  Dev --> TF[Terraform]
  Dev --> Kind[kind Kubernetes]
  TF --> LS[LocalStack]
  Compose --> API[Platform API]
  API --> LS
  Kind --> KAPI[Platform API Pod]
  KAPI --> KLS[LocalStack Service]
  API --> S3[(S3-compatible artifacts)]
  API --> DDB[(DynamoDB-compatible metadata)]
  API --> SQS[(SQS-compatible events)]
  GH[GitHub Actions] --> Tests[Tests and static checks]
```

## Stack

| Layer | Implementation |
|---|---|
| API | Python 3.12, FastAPI, boto3 |
| Local cloud services | LocalStack: S3, DynamoDB, SQS |
| Infrastructure as Code | Terraform AWS provider |
| Containers | Docker and Compose |
| Orchestration | kind and Kubernetes |
| Observability | Prometheus metrics endpoint; optional Prometheus/Grafana profile |
| Quality | pytest, Ruff, Terraform validation, Checkov, Trivy |
| CI | GitHub Actions |

## Prerequisites

- Docker Desktop or Docker Engine + Compose plugin
- Terraform >= 1.5
- Python >= 3.11 for local tests
- Optional: `kind` and `kubectl` for Kubernetes

No AWS account or cloud credentials are required. Terraform uses LocalStack endpoints and dummy credentials.

## Quick start

### Windows PowerShell

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\scripts\start.ps1
```

### Linux / macOS

```bash
make up
```

These commands start LocalStack, wait for health, apply Terraform resources locally, and start the API.

### Verify

- API: <http://localhost:8000>
- Interactive API docs: <http://localhost:8000/docs>
- Liveness: <http://localhost:8000/healthz>
- Readiness: <http://localhost:8000/readyz>
- Prometheus metrics: <http://localhost:8000/metrics>
- LocalStack health: <http://localhost:4566/_localstack/health>

```bash
curl http://localhost:8000/v1/platform
curl -X POST http://localhost:8000/v1/artifacts \
  -H "Content-Type: application/json" \
  -d '{"key":"demo/hello.txt","content":"hello from the platform"}'
curl http://localhost:8000/v1/artifacts
curl -X POST http://localhost:8000/v1/events \
  -H "Content-Type: application/json" \
  -d '{"event_type":"deployment.completed","payload":{"environment":"local"}}'
```

### Stop

```bash
make down
# or
.\scripts\stop.ps1
```

`down` preserves LocalStack data. `make clean` removes containers and named volumes.

## Tests and quality

```bash
make test
make lint
make validate
make integration  # requires make up first
make security  # requires Checkov
```

Run tests without Docker:

```bash
python -m venv .venv
# Windows: .venv\Scripts\Activate.ps1
# Linux/macOS: source .venv/bin/activate
pip install -r requirements-dev.txt
pytest -q
ruff check .
```

The default test suite uses a fake cloud adapter and does not require LocalStack, Docker, Terraform, or AWS credentials. An optional real-service integration test is enabled with `RUN_LOCALSTACK_TESTS=1` after the platform has started and Terraform has provisioned resources.

## Terraform

```bash
terraform -chdir=infrastructure/terraform init
terraform -chdir=infrastructure/terraform fmt -check -recursive
terraform -chdir=infrastructure/terraform validate
terraform -chdir=infrastructure/terraform plan
terraform -chdir=infrastructure/terraform apply
```

Terraform state is local and ignored by Git. **Do not point this configuration at real AWS without removing LocalStack endpoint overrides, dummy credentials, and reviewing security and cost implications.**

## Kubernetes (optional)

```bash
make deploy-kind
# Windows PowerShell: .\\scripts\\deploy-kind.ps1
```

The cluster profile runs its own LocalStack instance and initializes its S3, DynamoDB, and SQS resources with a LocalStack ready hook. The deployment script builds and loads the API image into kind before applying manifests. The API is exposed at http://localhost:8080.

```bash
kind delete cluster --name enterprise-platform
```

## Observability

The API exposes Prometheus metrics at `/metrics`. Prometheus is preconfigured to scrape the API, and Grafana provisions a Prometheus data source plus a starter dashboard. Start optional Prometheus and Grafana:

```bash
docker compose --profile observability up -d
```

- Prometheus: <http://localhost:9090>
- Grafana: <http://localhost:3000> (demo credentials `admin` / `admin`; change immediately if exposing beyond localhost)

## Layout

```text
app/                         FastAPI application and AWS service adapter
tests/                       Unit and API tests
infrastructure/terraform/    LocalStack-backed S3, DynamoDB and SQS
kubernetes/app/               API Deployment and Service
kubernetes/local/             LocalStack deployment for kind
kubernetes/config/             kind cluster configuration
kubernetes/namespaces/         Namespace, quotas and limits
kubernetes/networking/         Network policies
monitoring/                    Prometheus configuration
scripts/                       Windows and shell lifecycle helpers
.github/workflows/             Continuous integration
```

## Operational notes

- `/healthz` is process liveness; `/readyz` checks S3, DynamoDB and SQS dependencies.
- API inputs are validated; artifact keys reject path traversal.
- The demo API has no authentication and is intended only for a trusted local environment. Do not expose it publicly.
- LocalStack state persists in a Docker volume until `make clean`.
- Kubernetes NetworkPolicies require a CNI that enforces them. kind's default CNI is retained; install a policy-capable CNI before relying on these policies.
- The cluster uses one control-plane node and two workers; reduce worker count on low-memory machines if needed.

## Troubleshooting

| Symptom | Action |
|---|---|
| Docker unavailable | Start Docker Desktop / Docker Engine |
| LocalStack unhealthy | `docker compose logs localstack` |
| Terraform cannot connect | Confirm LocalStack is healthy on port 4566 |
| API reports missing resources | Run Terraform apply in `infrastructure/terraform` |
| kind API cannot reach LocalStack | Check the LocalStack deployment in `development` |
| Port already allocated | Change published ports in `docker-compose.yml` |

## License

MIT. See [LICENSE](LICENSE).
>>>>>>> origin/main
