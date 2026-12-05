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
