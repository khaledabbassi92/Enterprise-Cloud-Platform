# Architecture and design decisions

## Request path

1. A client calls the FastAPI service.
2. The API validates the request using Pydantic.
3. `CloudServices` talks to the AWS-compatible endpoint using boto3.
4. S3 stores artifact content, DynamoDB stores JSON metadata, and SQS accepts platform events.
5. Prometheus scrapes the API's `/metrics` endpoint.

## Local and cluster environments

- Docker Compose exposes LocalStack on host port `4566` and the API on `8000`.
- Terraform provisions the local S3 bucket, DynamoDB table, and SQS queue.
- kind runs a separate LocalStack instance and the same API image inside Kubernetes. A LocalStack ready hook provisions the equivalent resources for that cluster.
- Both environments are emulators/local clusters. Neither creates paid AWS infrastructure.

## Boundaries

- `app/main.py` owns HTTP routes and request validation.
- `app/aws.py` isolates AWS SDK calls.
- `app/config.py` centralizes environment-backed settings.
- Terraform owns the Compose LocalStack resource lifecycle.
- Kubernetes manifests own the kind workload lifecycle.

## Deliberate limitations

- The sample API has no authentication, authorization, tenant isolation, or rate limiting.
- Metadata is stored as a JSON string in one DynamoDB item attribute for simplicity.
- Event publishing demonstrates enqueueing; there is no consumer/worker yet.
- Prometheus metrics are basic request count and latency metrics; no alert rules or production dashboards are included.
- LocalStack behavior is not proof of AWS production readiness.
