# Repair notes — 2026-12-01

This repair preserves the existing project layout and separates the security-enabled Kubernetes deployment from the lightweight LocalStack demo deployment.

## Changes made

- Added `BAO_CACERT` to the OpenBao StatefulSet so the in-pod CLI trusts the mounted TLS certificate; aligned the listener, service and probes on HTTPS.
- Reworked OpenBao provisioning to generate a certificate with the required SANs and CA extensions, preserve existing initialization material, avoid reinitializing an existing data store, unseal only when necessary, enable KV v2, and install the read-only `platform-api` policy.
- Added an API-side `hvac` AppRole client that loads database, Redis, JWT and bootstrap-admin values from OpenBao before the API initializes its security/database modules.
- Provisioning now seeds `secret/platform/runtime`, enables AppRole, creates a least-privilege API role, stores only the AppRole bootstrap credential in a Kubernetes Secret, and removes the temporary runtime staging Secret.
- Added `scripts/test-openbao.ps1` to test TLS trust, seal state, AppRole login, KV v2 reads and denied writes.
- Added a pinned local-path provisioner installer and made its StorageClass the default for OpenBao's existing claim template; PostgreSQL continues to request `local-path` explicitly.
- Updated Calico installation to the v3.33.0 release line, added a guard against installing Calico on top of kindnet, and included Calico setup in the baseline deployment.
- Replaced the NetworkPolicy pointer-only file with a canonical, documented set of 10 policies in `security/networkpolicies.yaml`, aligned with the actual pod labels and service ports.
- Reworked the deployment orchestrator to create/reuse random local credentials outside the repository, deploy data services, provision OpenBao, apply policies, build/load the API, enable gateway TLS, and run smoke tests.
- Strengthened the live NetworkPolicy verifier so it checks Calico readiness, required policy objects, DNS resolution, allowed flows, denied flows, and gateway NodePorts before recording evidence.
- Added the offline NetworkPolicy flow model to GitHub Actions and documented the supported deployment path and known limitations.

## Validation performed in the repair workspace

- `scripts/check-netpol-model.py`: **16/16 modeled flows passed**.
- YAML parsing: CI workflows, namespaces, NetworkPolicies, OpenBao, PostgreSQL, Redis, API, gateway and kind configuration parsed successfully.
- Python bytecode compilation: passed for the API application and policy model checker.
- API pytest collection could not be repeated in this Linux repair container because the container does not have the project's `psycopg`/`hvac` dependencies installed. The uploaded project conversation output previously showed 9 API tests passing on the user's Windows environment, but those tests must be rerun after installing the updated `platform/api/requirements.txt`.
- PowerShell scripts could not be executed in this Linux repair workspace because PowerShell is unavailable here; review/run them on the target Windows machine.
- No live kind cluster was available to this repair workspace. Therefore the OpenBao and NetworkPolicy smoke-test scripts are included but **have not been executed here**. Their passing runtime results must be captured on the user's cluster before claiming live verification.

## Important boundary

The security-enabled API now authenticates to OpenBao with AppRole and loads runtime configuration from `secret/platform/runtime` at startup. The AppRole role ID and SecretID are kept in Kubernetes Secret `platform-api-openbao-auth`; protect that bootstrap credential. The standalone LocalStack demo and unit tests leave `OPENBAO_ADDR` unset and retain their local/test configuration.
