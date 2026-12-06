# Enterprise Cloud Platform

A local-first platform engineering project with two deliberately separate execution profiles: a lightweight LocalStack cloud-service demo and a security-focused Kubernetes platform. The Kubernetes profile is the primary integrated platform and is operated through one root lifecycle entry point.

**Design goals:** zero cloud spend, reproducible setup, infrastructure as code, automated tests, security guardrails, and operational documentation.

> This is a learning and portfolio platform. LocalStack emulates selected AWS APIs; it is not a substitute for validating behavior, IAM, networking, availability, or costs in a real AWS account.

## Architecture

The repository contains two distinct profiles. They are not the same API deployed twice.

### Primary profile — Kubernetes security platform

```mermaid
flowchart TB
  Operator[Operator workstation] --> Start[start.ps1]
  Start --> Cluster[kind cluster]
  Cluster --> Calico[Calico CNI and NetworkPolicy]
  Cluster --> Gateway[NGINX TLS gateway]
  Gateway --> API[Security-enabled FastAPI]
  API --> DB[(PostgreSQL)]
  API --> Redis[(Redis)]
  API --> Bao[OpenBao KV v2 via AppRole]
  Stop[stop.ps1] --> Shutdown[Controlled platform shutdown]
  Shutdown --> Cluster
```

The root `start.ps1` orchestrates the complete Kubernetes profile: cluster creation or recovery, Calico, persistent storage, namespaces, PostgreSQL, Redis, OpenBao, NetworkPolicies, API, gateway and smoke tests. Supporting scripts under `scripts/` are implementation components, not separate operator entry points.

### Secondary profile — LocalStack cloud-service demo

```mermaid
flowchart TB
  Operator[Operator workstation] --> Compose[Docker Compose]
  Operator --> TF[Terraform]
  Compose --> LS[LocalStack]
  TF --> LS
  API[Lightweight FastAPI demo] --> LS
  LS --> S3[(S3-compatible bucket)]
  LS --> DDB[(DynamoDB-compatible table)]
  LS --> SQS[(SQS-compatible queue)]
```

This profile demonstrates Terraform and boto3 integration with selected AWS-compatible APIs. It is independent of the primary Kubernetes security profile.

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
- Docker Desktop running
- PowerShell 5.1 or later
- `kind`, `kubectl` and OpenSSL for the primary Kubernetes profile
- Python and Terraform for the optional LocalStack profile

No AWS account or cloud credentials are required. Terraform uses LocalStack endpoints and dummy credentials.

## Quick start — primary Kubernetes platform

On Windows, from the repository root:

```powershell
Set-ExecutionPolicy -Scope Process Bypass -Force
.\start.ps1
```

No additional command is required to start Kubernetes components individually. The root entry point creates or reuses the configured kind cluster, installs the required cluster networking and storage components, deploys the platform services, configures OpenBao and NetworkPolicies, deploys the API and gateway, and runs the configured smoke tests.

### Verify

```powershell
kubectl get nodes
kubectl get pods,pvc -n platform
kubectl get pods,pvc -n secrets
kubectl get networkpolicies -A
```

- Gateway HTTP: <http://localhost:8080>
- Gateway HTTPS: <https://localhost:8443>
- API health: <https://localhost:8443/health/ready> (trust the local self-signed certificate)
- OpenBao: internal cluster service on TCP 8200; not exposed as a public endpoint.

### Controlled shutdown

```powershell
.\stop.ps1
```

This performs an orderly shutdown of platform workloads and stops the kind node containers. It preserves the kind cluster definition and persistent-volume data. It does **not** delete the cluster or its data.

Kubernetes does not provide a native command to pause an entire kind cluster while retaining its state. `kind delete cluster` is destructive; it removes the cluster and its local persistent data. The root shutdown script coordinates workload scale-down and the underlying Docker node-container shutdown.

### Optional LocalStack profile

The lightweight cloud-service demo remains a separate profile:

```powershell
.\start.ps1 -Mode LocalStack
# controlled shutdown of that profile
.\stop.ps1 -Mode LocalStack
```

Use `-Mode All` only when you explicitly want both independent profiles running at the same time. The default `start.ps1` and `stop.ps1` commands operate the primary Kubernetes security platform.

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

The Kubernetes security profile and LocalStack demo are separate environments. The Kubernetes profile is the default operator workflow. The LocalStack demo can be started separately with `-Mode LocalStack`; `-Mode All` is an explicit convenience for running both. The Kubernetes profile also deploys a LocalStack instance inside kind for its own application integration; that in-cluster dependency is provisioned by the Kubernetes deployment workflow. The API is exposed through the gateway on ports 8080 (HTTP) and 8443 (HTTPS).

Use `kind delete cluster --name enterprise-platform` only for deliberate destructive teardown after backing up required persistent data. It is not the normal shutdown procedure.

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
- The primary security-enabled cluster profile disables kindnet and installs Calico. Use the root lifecycle entry points and the live verifier in `security/BASELINE.md`; do not assume NetworkPolicy enforcement on the separate lightweight demo cluster.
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
