# Testing strategy

## Automated checks

| Check | Command | Purpose |
|---|---|---|
| API/unit tests | `pytest -q` | Routes, validation, success and error behavior |
| LocalStack integration | `RUN_LOCALSTACK_TESTS=1 pytest -q -m integration` | Actual S3, DynamoDB and SQS calls |
| Lint | `ruff check .` | Python style and common defects |
| Terraform format | `terraform fmt -check -recursive` | Consistent IaC formatting |
| Terraform validation | `terraform validate` | Terraform configuration correctness |
| Infrastructure scan | `checkov -d infrastructure/terraform -d kubernetes` | IaC security posture |
| Container build | `docker build -t enterprise-platform-api:local .` | Reproducible image build |

The API tests inject a fake cloud adapter, so they run without a Docker daemon, AWS account, or LocalStack instance.

## Test layers

- **Unit/API tests:** validate route behavior, request schema constraints, error handling, and response contracts.
- **Local integration:** use LocalStack to exercise actual S3, DynamoDB, and SQS API calls.
- **Kubernetes smoke test:** deploy to kind, wait for rollout, then call the API through its NodePort.

## Manual local integration smoke test

After `make up`:

```bash
curl -fsS http://localhost:8000/readyz
curl -fsS -X POST http://localhost:8000/v1/artifacts   -H 'Content-Type: application/json'   -d '{"key":"smoke/test.txt","content":"integration passed"}'
curl -fsS http://localhost:8000/v1/artifacts
curl -fsS -X PUT http://localhost:8000/v1/metadata/smoke   -H 'Content-Type: application/json'   -d '{"value":{"result":"passed"}}'
curl -fsS http://localhost:8000/v1/metadata/smoke
curl -fsS -X POST http://localhost:8000/v1/events   -H 'Content-Type: application/json'   -d '{"event_type":"smoke.completed","payload":{"result":"passed"}}'
```

## CI behavior

GitHub Actions runs Python tests/lint, Terraform format/validation, a Docker build, and Checkov. Checkov is configured as a soft-fail because some AWS security controls are not meaningfully testable against an emulator; review its findings rather than treating a passing emulator scan as a production security certification.
