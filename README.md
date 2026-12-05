# Enterprise Cloud Platform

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
.\start.ps1 -Mode LocalStack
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
.\stop.ps1 -Mode LocalStack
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

## Kubernetes security platform

Windows PowerShell (creates or reuses the kind cluster, applies the security baseline, and runs smoke tests):

```powershell
.\start.ps1 -Mode Kubernetes
```

Stop Kubernetes workloads without deleting the cluster or persistent volumes:

```powershell
.\stop.ps1 -Mode Kubernetes
```

The lightweight LocalStack demo and the Calico/OpenBao security cluster are separate execution modes. Start both explicitly with `.\start.ps1 -Mode All`; stop both with `.\stop.ps1 -Mode All`. Both lifecycle entry points default to `Kubernetes`. Use `-Mode LocalStack` for the Compose/Terraform demo, and `-Mode All` only when you intend to operate both environments.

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
start.ps1 / stop.ps1           Central Windows lifecycle entry points\nscripts/                       Internal deployment, validation and LocalStack helpers\nautomation/scripts/             LocalStack foundation helpers
.github/workflows/             Continuous integration
```

## Operational notes

- `/healthz` is process liveness; `/readyz` checks S3, DynamoDB and SQS dependencies.
- API inputs are validated; artifact keys reject path traversal.
- The demo API has no authentication and is intended only for a trusted local environment. Do not expose it publicly.
- LocalStack state persists in a Docker volume until `make clean`.
- The optional security-enabled cluster profile in `kubernetes/config/kind-config.yaml` disables kindnet and installs Calico. Use `start.ps1 -Mode Kubernetes` and the live verifier in `security/BASELINE.md`; do not assume NetworkPolicy enforcement on the separate lightweight demo cluster.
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


## Security baseline

See [Security baseline](security/BASELINE.md) for the supported Calico-enabled kind deployment, PostgreSQL persistent storage, OpenBao TLS/KV provisioning, least-privilege NetworkPolicies, live enforcement tests, and known integration boundaries.
