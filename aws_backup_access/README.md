# aws_backup_access

Internal to [`aws_backup`](../aws_backup/README.md). Do not call this module directly. Use `aws_backup`, which
calls it once for each database. For usage and Kubernetes manifests, see the `aws_backup` README.

The module makes the writer and restore IAM roles for one database in a team's backup buckets. Every object permission
is limited to `<bucket>/<db>/*`, and every list permission to the `<db>/` prefix. So one database's roles cannot get
access to another database's backups.

## Roles

| Role | Permissions |
|---|---|---|
| `<team>-<db>-backup-writer` | `PutObject`, `AbortMultipartUpload`, `ListMultipartUploadParts` on `<primary bucket>/<db>/*` |
| `<team>-<db>-backup-restore` | list with `s3:prefix` = `<db>/*`, and `GetObject(Version)` on `<db>/*`, in the primary and replica buckets; `PutObject` on `<grandfather bucket>/restore-tests/<db>/*` |

Both roles use the `sys-<team>-boundary` permissions boundary.

## Inputs

| Input | Description |
|---|---|
| `db` | Database name - use for the S3 prefix and role names. It must match `^[a-z0-9-]+$` |
| `team` | Team name - used in the role names, and selects the `sys-<team>-boundary` permissions boundary. |
| `account_id` | Account of the permissions boundary. |
| `assume_role_policy` | Trust policy for both roles. |
| `bucket_arns` | Primary bucket ARN for each tier: `son`, `father`, `grandfather` |
| `replica_bucket_arns` | Replica bucket ARNs |

## Outputs

`writer_role_arn`, `restore_role_arn`.
