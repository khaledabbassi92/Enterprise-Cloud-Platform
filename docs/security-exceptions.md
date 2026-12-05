# Security scanner exceptions

The security workflow intentionally scans the deployable security platform and Terraform configuration. It excludes the separate LocalStack demo manifests and two one-off PostgreSQL diagnostic Pods; those are not part of the Calico/OpenBao deployment.

The following Terraform checks are excluded because this Terraform stack targets a single-region LocalStack development environment, not a production AWS account:

| Check | Reason |
|---|---|
| CKV_AWS_18 | The LocalStack demo does not provision a separate access-log bucket or model the production logging pipeline. |
| CKV_AWS_28 | Point-in-time recovery is not part of the local DynamoDB emulator baseline. |
| CKV_AWS_119 | The local stack does not provision a customer-managed KMS key for DynamoDB. |
| CKV_AWS_144 | Cross-region replication is not applicable to the single-region local emulator. |
| CKV_AWS_145 | S3 uses AES256 server-side encryption in the local emulator; customer-managed KMS encryption is a production deployment requirement. |

These are explicit scope exceptions, not claims that the controls are unnecessary in production. A production AWS deployment must remove these exceptions and implement the corresponding controls before release.

The Kubernetes image-digest exceptions apply only to version-tagged upstream images and the locally loaded kind API image. Update upstream image tags deliberately and replace the exceptions with immutable digests before using this platform as a production deployment.

The Checkov Terraform exception `CKV2_AWS_62` is retained because the LocalStack demo does not define an S3-to-SQS notification consumer; the API publishes domain events directly to SQS. S3 object retention is implemented with a 365-day current-object expiration and 90-day noncurrent-version expiration.

The Checkov Kubernetes exceptions are limited to `CKV_K8S_15` (the locally loaded kind image must use `IfNotPresent`), `CKV_K8S_40` (the upstream PostgreSQL and OpenBao images require their documented non-root UIDs), and `CKV_K8S_43` (this local lab uses version-tagged upstream images rather than registry digests). The remaining workloads are explicitly configured with non-root identities, restricted capabilities, read-only root filesystems where supported, and mounted Secret files.
