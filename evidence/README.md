# Deployment evidence

After a successful deployment, capture:
1. `docker compose -f infrastructure/docker/compose.yaml ps`
2. `terraform -chdir=infrastructure/terraform output`
3. `aws --endpoint-url=http://localhost:4566 s3 ls`
4. `aws --endpoint-url=http://localhost:4566 sqs list-queues`
5. `aws --endpoint-url=http://localhost:4566 dynamodb list-tables`

Store screenshots and command output in this directory. Do not commit credentials, `.env`, or Terraform state.
