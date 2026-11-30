# Enterprise Cloud Platform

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
