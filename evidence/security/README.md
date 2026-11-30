# Security verification evidence

Store dated, sanitized outputs here after executing `scripts/verify-security.ps1` and the network isolation tests. Do not commit tokens, private keys, passwords, bearer headers, or unredacted user data.

Suggested evidence:

- `network-policy-tests.md`: allowed and denied pod-to-pod connection results, including the active CNI plugin.
- `api-security-tests.md`: authentication/RBAC test results and sample audit event types (redacted).
- `tls-check.md`: certificate SAN/expiry and HTTPS redirect verification; never commit the private key.
- `ci-scans.md`: links or sanitized summaries of pip-audit, Checkov, and Trivy results.
