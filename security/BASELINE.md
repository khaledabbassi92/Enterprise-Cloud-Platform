# Kubernetes security baseline (local portfolio environment)

This is a **local development and portfolio baseline**, not a production certification. The supported cluster profile is kind with Calico and the local-path persistent-volume provisioner. The deployment scripts below are the supported path; do not mix them with the separate lightweight `kubernetes/app` demo manifests.

## Deploy the security-enabled platform

Prerequisites: Docker Desktop running, `kind`, `kubectl`, OpenSSL (Git for Windows includes it), and PowerShell. Use the cluster profile in `kubernetes/config/kind-config.yaml`, which disables kindnet so Calico can provide NetworkPolicy enforcement.

For a new or existing cluster, run the centralized lifecycle entry point:

```powershell
Set-ExecutionPolicy -Scope Process Bypass -Force
.\start.ps1
```

The root `start.ps1` is the single operator entry point for the complete Kubernetes security platform. With no mode argument, it creates or resumes the configured kind cluster, waits for node readiness, and invokes the full deployment workflow. Operators do not start Kubernetes, Calico, storage, OpenBao, databases, API or gateway separately. Supporting scripts under `scripts/` are internal lifecycle components. An existing cluster is reused; it is not deleted or recreated.

The Kubernetes start workflow installs the pinned local-path provisioner and Calico CNI, applies namespaces and the API ServiceAccount, creates or reuses local application credentials, deploys PostgreSQL and Redis, provisions and unseals OpenBao, applies NetworkPolicies, builds and loads the API image, deploys the API and TLS gateway, and runs OpenBao and network-enforcement smoke tests.

The credentials file is stored outside the repository at `%USERPROFILE%\.enterprise-platform\platform-credentials.json`. OpenBao's initialization/recovery material is stored separately at `%USERPROFILE%\.enterprise-platform\openbao-init.json`. Protect both files; never commit or share them. The bootstrap administrator password is generated on first deployment and can be recovered from the local credentials file.

Useful commands:

```powershell
kubectl get nodes
kubectl get pods,pvc -n platform
kubectl get pods,pvc -n secrets
kubectl get networkpolicies -A
.\scripts\verification\verify-security.ps1
```

If the cluster was created with kindnet or with a different cluster profile, NetworkPolicy enforcement cannot be assumed. The safest fix is to create the supported cluster profile. Deleting a cluster deletes its local OpenBao and PostgreSQL data; back up anything important first.



## Controlled shutdown and restart

Use the root shutdown entry point:

```powershell
.\shutdown.ps1
```

The script scales down platform and secrets workloads, waits for pod termination, and stops the kind node containers through Docker. It preserves the cluster containers and persistent-volume data; it does not delete the cluster. Run `.\start.ps1` again to resume the node containers and reconcile the platform.

Kubernetes does not provide a native command to suspend an entire kind cluster while preserving its local state. `kind delete cluster` removes the cluster and its local data, so it is a destructive teardown operation, not the normal shutdown procedure. The root `shutdown.ps1` coordinates the required graceful workload scale-down and underlying container shutdown. Lower-level scripts are not intended as manual operator entry points.

## NetworkPolicy model and enforcement

`security/networkpolicies.yaml` is the canonical policy file. It creates default-deny ingress and egress in `platform` and `secrets`, then grants only:

- DNS egress from platform pods to CoreDNS on TCP/UDP 53.
- External ingress to the gateway on TCP 8080/8443.
- Gateway-to-API traffic on TCP 8000.
- API-to-PostgreSQL (5432), Redis (6379), and OpenBao (8200).
- API-only ingress to PostgreSQL and Redis.
- API-only cross-namespace ingress to OpenBao.

The policies use the actual pod labels in the workload manifests (`app: platform-gateway`, `platform-api`, `postgres`, `redis`, and `openbao`). Kubernetes NetworkPolicy resources are additive; the default-deny policies isolate selected pods and the allow policies add the required paths.

Apply or inspect them:

```powershell
kubectl apply -f .\security\networkpolicies.yaml
kubectl get networkpolicies -A
kubectl describe networkpolicy -n platform
```

A policy object existing is **not** proof of enforcement. Calico must be Ready on every node. The live verifier checks the required policy objects, workload readiness, allowed connections, denied connections from an unlabelled platform pod and from the default namespace, and the host gateway endpoints:

```powershell
.\scripts\verification\verify-network-policies.ps1
```

The verifier writes sanitized results to `evidence/security/network-policy-tests.md`. The offline model checker is useful for validating selector logic, but does not prove that Calico is enforcing traffic:

```powershell
python .\scripts\verification\check-netpol-model.py
```

## OpenBao

OpenBao runs as a single-replica StatefulSet with file storage on a persistent PVC provisioned by the default `local-path` StorageClass and HTTPS on port 8200. It is **not HA** and does not have auto-unseal. Initialization uses five Shamir key shares with a threshold of three. The recovery material is stored outside the repository under `%USERPROFILE%\.enterprise-platform\openbao-init.json`; the lifecycle provisioning script uses that material to unseal OpenBao during startup. Protect the recovery file because it contains unseal keys and the initial root token.

The OpenBao pod sets both `BAO_ADDR=https://127.0.0.1:8200` and `BAO_CACERT=/openbao/tls/tls.crt`. The second setting is essential: without it, the in-pod CLI rejects the self-signed server certificate with `x509: certificate signed by unknown authority`. The provisioner creates a certificate with SANs for loopback and the OpenBao service DNS names, installs it as `openbao-tls`, initializes OpenBao only once, unseals it, enables KV v2 at `secret/`, and writes the read-only `platform-api` policy. It copies the staged API runtime configuration into `secret/platform/runtime`, enables AppRole authentication, creates the `platform-api` role, and stores its role ID/secret ID in the Kubernetes Secret `platform-api-openbao-auth`. The temporary `platform-api-secrets` staging Secret is deleted after seeding.

The API uses `hvac` to authenticate with AppRole over verified HTTPS and retrieve `secret/platform/runtime` before importing modules that initialize database and JWT configuration. Only the OpenBao CA certificate is mounted into the API container; the OpenBao private key is not. The API ServiceAccount has token automount disabled and does not need Kubernetes API permissions. AppRole tokens are short-lived (one hour) and are revoked after startup secret retrieval. The AppRole SecretID itself has no expiry in this local setup and is stored in a Kubernetes Secret; rerunning the provisioner replaces it, attempts to revoke the previous SecretID, and the deployment script restarts the API to load the new credential.

Check status and run the permission smoke test:

```powershell
kubectl exec -n secrets openbao-0 -- bao status
.\scripts\verification\test-openbao.ps1
```

The smoke test verifies TLS trust, initialized/unsealed state, KV v2 write/read using the local root token, successful AppRole login, read access to the runtime secret, and denied write using the API's restricted token. The temporary test value is deleted and the temporary token is revoked.

If the existing TLS certificate itself is invalid or has been replaced, rotate it deliberately:

```powershell
.\scripts\kubernetes\provision-openbao.ps1 -RotateTlsCertificate
```

Do not rotate or delete the OpenBao PVC as a TLS troubleshooting step. If the server is already initialized but the recovery file is missing, restore the original recovery file; deleting the PVC destroys the stored secrets.

**Integration boundary:** the security-enabled API deployment retrieves its runtime configuration from OpenBao using AppRole and the read-only `platform-api` policy. The AppRole bootstrap credential is stored in Kubernetes Secret `platform-api-openbao-auth`; this is a local bootstrap mechanism, not a claim that Kubernetes Secret storage is equivalent to a hardware-backed identity provider. The API does not have Kubernetes API access. The standalone LocalStack demo and unit tests leave `OPENBAO_ADDR` unset, so the OpenBao loader is intentionally a no-op in those contexts.

## Storage and PostgreSQL

PostgreSQL explicitly requests the `local-path` StorageClass; OpenBao uses the default `local-path` class so an existing StatefulSet claim template remains updateable. `scripts/kubernetes/install-local-path.ps1` installs a pinned local-path provisioner and marks its class as default before those workloads are applied. If a PVC remains Pending, inspect:

```powershell
kubectl get storageclass
kubectl get pvc -A
kubectl describe pvc -n platform
kubectl describe pvc -n secrets
kubectl get events -A --sort-by='.lastTimestamp' | Select-Object -Last 30
```

Do not delete a bound PVC to force a rollout; it contains database or secrets data.

## Security properties and limitations

- API and gateway run non-root with RuntimeDefault seccomp, dropped Linux capabilities, no privilege escalation and read-only root filesystems where supported.
- The API ServiceAccount has token automount disabled and no Kubernetes RBAC permissions.
- PostgreSQL and Redis accept inbound traffic only from the API under the supplied NetworkPolicies.
- OpenBao accepts inbound traffic only from the API under the supplied NetworkPolicies.
- OpenBao and gateway certificates are self-signed for local development. Clients must trust them explicitly. Do not use them for production.
- OpenBao uses five Shamir key shares with a threshold of three in this local setup. This is a local recovery configuration, not a substitute for a production key-custody and recovery process.
- PostgreSQL's initialization credentials and the API's AppRole bootstrap credential are Kubernetes Secrets. Kubernetes Secret data is base64-encoded and is not automatically encrypted at rest by this repository. Configure encryption at rest and a managed workload identity/secrets design for production.
- NetworkPolicies restrict traffic but do not encrypt service-to-service traffic. Production requires TLS/mTLS and a certificate lifecycle.
- This local stack is not a production availability, disaster recovery, compliance, or penetration-test claim.

## Verification sequence

```powershell
python -m pip install -r .\platform\api\requirements.txt
python -m compileall -q .\platform\api\app
Push-Location .\platform\api
python -m pytest -q .\tests
Pop-Location
kubectl get nodes
kubectl get pods,pvc -n platform
kubectl get pods,pvc -n secrets
kubectl get networkpolicies -A
kubectl exec -n secrets openbao-0 -- bao status
.\scripts\verification\test-openbao.ps1
.\scripts\verification\verify-network-policies.ps1
```

A successful deployment is not the same as a successful security verification. Only report the controls as verified when the corresponding smoke tests pass and their evidence is retained.
