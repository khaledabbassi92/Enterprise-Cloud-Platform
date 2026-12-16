# Enterprise Cloud Platform


A local Kubernetes platform focused on infrastructure security, secrets management, and controlled service communication. The primary deployment combines **kind, Calico, OpenBao, PostgreSQL, Redis, FastAPI, and an NGINX TLS gateway**, with a native Bash startup/shutdown interface on Linux and PowerShell lifecycle scripts on Windows. Linux uses PowerShell 7 internally for shared provisioning components and runs repository, API, network-policy, and post-deployment verification.

The project is designed to run locally without an AWS account or cloud infrastructure costs. It is a development and learning environment, not a production-ready or compliance-certified platform.

## Platform architecture

The main profile is the Kubernetes security platform:

```mermaid
flowchart TB
    Operator[Operator workstation] --> Start[Linux start-linux.sh / Windows start-windows.ps1]
    Start --> Kind[kind cluster]
    Kind --> Calico[Calico CNI]
    Kind --> Storage[local-path persistent storage]
    Gateway[NGINX TLS gateway] --> API[FastAPI platform API]
    API --> DB[(PostgreSQL)]
    API --> Redis[(Redis)]
    API --> Bao[OpenBao secrets]
    Calico -. NetworkPolicies .-> Gateway
    Calico -. NetworkPolicies .-> API
    Calico -. NetworkPolicies .-> DB
    Calico -. NetworkPolicies .-> Redis
    Calico -. NetworkPolicies .-> Bao
```

### Main components

| Component | Responsibility |
|---|---|
| kind | Runs the local multi-node Kubernetes cluster |
| Calico | Provides the CNI and enforces Kubernetes NetworkPolicies |
| local-path provisioner | Provides persistent volumes for local workloads |
| NGINX gateway | Exposes the API through HTTP-to-HTTPS redirection and TLS |
| FastAPI | Provides the platform API, authentication, role-based access control, and audit-related functionality |
| PostgreSQL | Stores application data and user records |
| Redis | Provides application caching |
| OpenBao | Stores runtime application configuration and secrets; the API retrieves them through AppRole |
| Bash + PowerShell 7 (Linux) / PowerShell 7 (Windows) | Coordinates full provisioning, verification, and controlled shutdown |

The platform uses namespace isolation for the **platform** and **secrets** workloads. NetworkPolicies apply default-deny rules and explicitly allow the communication paths required by the gateway, API, database, cache, DNS, and OpenBao.

## Security controls

- Calico-backed ingress and egress NetworkPolicies.
- OpenBao KV v2 for runtime secret storage.
- AppRole authentication for API access to OpenBao.
- A restricted OpenBao policy for the platform API.
- TLS between the local client and NGINX gateway, and verified TLS for the API's OpenBao connection.
- Non-root containers, dropped Linux capabilities, read-only root filesystems where configured, and RuntimeDefault seccomp profiles.
- Disabled automatic ServiceAccount token mounting for the platform API.
- Automated smoke tests for OpenBao access and network-policy enforcement.

**Scope:** this is a local security baseline. It does not claim high availability, production-grade key custody, encrypted service-to-service traffic, Kubernetes Secret encryption at rest, or production compliance. OpenBao runs as a single replica with local persistent storage and Shamir initialization; its recovery material must be protected outside the repository.

## Getting started

### Prerequisites

Linux uses executable Bash entrypoints (`start-linux.sh` and `shutdown-linux.sh`) that call shared PowerShell 7 provisioning/shutdown components. Windows uses `start-windows.ps1` and `shutdown-windows.ps1`.

Install and make available in PATH:

- Docker Engine (running) and Docker Compose v2 for LocalStack mode
- PowerShell 7+
- kind
- kubectl
- OpenSSL
- Python, pytest, and the project test dependencies for the Linux full-verification entrypoint; Terraform only for LocalStack mode

On Debian, install Docker Engine using Docker's Debian installation instructions, then install Bash, PowerShell 7, kind, kubectl, OpenSSL, and Python. Create and activate a virtual environment, then install the API and test dependencies with `python3 -m venv .venv`, `source .venv/bin/activate`, and `python -m pip install -r platform/api/requirements.txt`. The API requirements file includes the test runner used by the Linux startup pipeline. Ensure your user can access the Docker socket (for example, through the `docker` group) and start a new login session after changing group membership.

### Deploy the Kubernetes platform

On Linux, run from the repository root:

```powershell
./start-linux.sh
```

On Windows, run:

```powershell
./start-windows.ps1
```

Both entrypoints run the same full Kubernetes provisioning workflow: create or reuse the Kind cluster, install Calico before waiting for node readiness, configure local-path storage, deploy PostgreSQL and Redis, provision or recover OpenBao using existing recovery material, apply NetworkPolicies, build and deploy the API, configure gateway TLS, and run smoke tests. The Linux Bash entrypoint then runs repository/API tests, NetworkPolicy enforcement checks, HTTPS readiness, and final cluster/storage checks. It does not delete or recreate an existing cluster or reinitialize an already initialized OpenBao instance.

To skip the API image build on Linux:

```powershell
SKIP_BUILD=1 ./start-linux.sh
```

On Windows, pass `-SkipBuild` or `-SkipNetworkTests` to `./start-windows.ps1`. On Linux, set `SKIP_NETWORK_TESTS=1` only when intentionally skipping live NetworkPolicy verification.

On Windows, use `./start-windows.ps1 -SkipBuild` or `./start-windows.ps1 -SkipNetworkTests`.

Do not use **-SkipNetworkTests** when you need to demonstrate or record a completed network-enforcement verification.

### Inspect the deployment

```powershell
kubectl get nodes
kubectl get pods,pvc -n platform
kubectl get pods,pvc -n secrets
kubectl get networkpolicies -A
kubectl exec -n secrets openbao-0 -- bao status
./scripts/verification/verify-security.ps1
```

The gateway is exposed through the kind node ports configured by the manifests:

- HTTP: **http://localhost:8080** (redirects to HTTPS)
- HTTPS: **https://localhost:8443**
- API readiness endpoint: **https://localhost:8443/health/ready**

The gateway and OpenBao use locally generated certificates. A browser or client may require the local certificate to be explicitly trusted.

### Shut down and resume

Use the root lifecycle script:

```powershell
./shutdown-windows.ps1
```

On Linux:

```powershell
./shutdown-linux.sh
```

The controlled shutdown scales down platform workloads and stops the Kind node containers while preserving the cluster and persistent-volume data. Resume with `./start-linux.sh` on Linux or `./start-windows.ps1` on Windows.

**Destructive operation:** deleting the kind cluster removes its local persistent data, including PostgreSQL and OpenBao data. Back up anything needed before deleting it.

## Verification

The deployment workflow runs OpenBao and network-policy smoke tests unless the relevant skip option is supplied.

Run the full verification script from the repository root:

```powershell
.\\scripts\\verification\\verify-security.ps1
```

The network-policy verifier checks required policy objects, workload readiness, DNS, expected allowed connections, and expected denied connections. Its sanitized results are written to:

```text
evidence/security/network-policy-tests.md
```

The OpenBao smoke test checks service status, TLS trust, KV access, AppRole authentication, and the API policy's read-only permissions.

A configured test is evidence of the intended control only when the corresponding test completes successfully. Review the verifier output and evidence rather than treating the presence of a Kubernetes policy object as proof of enforcement.

## Local credentials and recovery files

The deployment generates local credentials and OpenBao initialization material outside the repository:

```text
Linux: `$HOME/.enterprise-platform/platform-credentials.json` and `$HOME/.enterprise-platform/openbao-init.json`
Windows: `%USERPROFILE%\\.enterprise-platform\\platform-credentials.json` and `%USERPROFILE%\\.enterprise-platform\\openbao-init.json`
```

These files contain sensitive credentials and recovery information. **Never commit them, include them in a project archive, or send them by email.** Keep secure backups of the OpenBao recovery material. Loss of the recovery material can prevent recovery of the initialized OpenBao instance.

## Optional LocalStack profile

The repository also contains a separate LocalStack demonstration for selected AWS-compatible services. It is independent of the primary Kubernetes security platform and is not required to deploy the main profile.

Start it with:

```powershell
./start-windows.ps1 -Mode LocalStack
```

Stop it with:

```powershell
./shutdown-windows.ps1 -Mode LocalStack
```

This profile uses Docker Compose, Terraform, and LocalStack to demonstrate selected S3, DynamoDB, and SQS workflows. It uses local emulation and dummy credentials; it does not deploy resources to AWS.

## Repository structure

```text
platform/
  api/                  FastAPI application, tests, and Kubernetes deployment
  gateway/              NGINX gateway and TLS configuration
  postgresql/           PostgreSQL workload manifests
  redis/                Redis workload manifests
kubernetes/
  config/               kind cluster configuration
security/
  namespaces.yaml       Platform and secrets namespaces
  networkpolicies.yaml  Canonical network isolation policies
  openbao/              OpenBao workload configuration
  rbac/                 API ServiceAccount configuration
  policies/             OpenBao access policy
scripts/
  kubernetes/            Kubernetes provisioning components
  localstack/            Optional LocalStack lifecycle components
  verification/          Security and health verification scripts
evidence/
  security/              Network-policy verification evidence
  reports/               Generated report evidence
start-linux.sh            Linux full deployment and verification entry point
shutdown-linux.sh         Linux controlled-shutdown entry point

start-windows.ps1        Windows deployment entry point
shutdown-windows.ps1     Windows controlled-shutdown entry point
```

## Further documentation

- [Kubernetes security baseline](security/BASELINE.md)
- [Architecture overview](docs/architecture.md)
- [Testing guide](docs/testing.md)
- [Verification evidence](evidence/security/README.md)

## License

MIT. See [LICENSE](LICENSE).
