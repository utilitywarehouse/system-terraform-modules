# aws_backup

Turnkey backups compatible with the DR and backup [standards](https://docs.google.com/document/d/1rZ82Zx_IiXJwo4LYCuE2a40M15D4E-akjtjnvWtSz8Q)

For each team, the module makes:

- one primary bucket for each RPO class and GFS tier that a database uses, with Object Lock COMPLIANCE
- a locked replica of each bucket in a second region
- one writer role and one restore role for each database, limited to the database's prefix
  (from [`aws_backup_access`](../aws_backup_access/README.md))

## This comes with a permanent, uncancellable, monetary cost - anything backed up through this module *can not* be deleted, by anyone, until the end of the retention period.   



## Layout

```
s3://uw-<env>-<team>-backup-<class>-<tier>/<db>/<dump>.zst
s3://uw-<env>-<team>-backup-<class>-son/<db>/incremental/<ts>.zst
s3://uw-<env>-<team>-backup-<class>-<tier>-replica/<db>/...
s3://uw-<env>-<team>-backup-<class>-grandfather/restore-tests/<db>/<date>.json
```

## Retention

| Class | Son | Father | Grandfather |  
|---|---|---|---|  
| critical | 14d | 84d | 2 years |  
| high | 14d | 84d | 1 year |  
| medium | 28d | 56d | 1 year |  
| low | 84d | 183d | 1 year |  

## Recommmended Schedule

| Class | Son | Father | Grandfather |  
|---|---|---|---|  
| critical | incremental 15m, full daily | weekly | monthly |  
| high | incremental 6h, full daily | weekly | monthly |  
| medium | incremental daily, full weekly | weekly | monthly |  
| low | incremental weekly, full monthly | monthly | quarterly |  

Incremental backups go into the son bucket under `<db>/incremental/`. Use incrementals where the database supports them

## Usage

### Terraform

```hcl
provider "aws" {
  alias  = "replica"
  region = "eu-west-2"
}

module "telecom_backups" {
  source = "<path>/aws_backup"
  providers = {
    aws         = aws
    aws.replica = aws.replica
  }

  databases = {
    "speedcheck" = { rpo_class = "medium" }
  }

  account_id           = "703452047160"
  team                 = "telecom"
  assume_role_policy   = data.aws_iam_policy_document.vault_auth.json
  admin_principal_arns = ["arn:aws:iam::703452047160:role/telecom-admin"]
}
```

| Input | Description |
|---|---|
| `databases` | `{ "<db>" = { rpo_class = "critical" \| "high" \| "medium" \| "low" } }`. The key is the S3 prefix and part of the role names. It must match `^[a-z0-9-]+$`. |
| `team` | Team name, as in `sys-iam-boundaries` - used in bucket and role names, and selects the `sys-<team>-boundary` permissions boundary. Maximum 19 characters in `prod` (S3 bucket name limit). |
| `assume_role_policy` | Trust policy for the writer and restore roles (the Vault AWS credentials provider). |
| `admin_principal_arns` | The only principals that can change or delete the bucket policy, versioning, Object Lock, lifecycle, replication or encryption. Put the role that runs `terraform apply` here. |

| Output | Value |
|---|---|
| `buckets` | `{ "medium-son" = "uw-prod-telecom-backup-medium-son", ... }` |
| `roles` | `{ "speedcheck" = { writer = "<arn>", restore = "<arn>" } }` |

The module above makes these:

| Resource | Name |
|---|---|
| Buckets | `uw-prod-telecom-backup-medium-{son,father,grandfather}` and `...-replica` |
| Writer role | `telecom-speedcheck-backup-writer` |
| Restore role | `telecom-speedcheck-backup-restore` |
| Replication role | `telecom-backup-replication` |

### Kubernetes

#### Service accounts

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: speedcheck-backup-writer
  namespace: telecom
  annotations:
    vault.uw.systems/aws-role: "arn:aws:iam::703452047160:role/telecom-speedcheck-backup-writer"
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: speedcheck-backup-restore
  namespace: telecom
  annotations:
    vault.uw.systems/aws-role: "arn:aws:iam::703452047160:role/telecom-speedcheck-backup-restore"
```

#### Backup

You need one CronJob for each tier. This is the son tier for class `medium`:

```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: speedcheck-backup-son
  namespace: telecom
spec:
  schedule: "15 1 * * *"
  concurrencyPolicy: Forbid
  jobTemplate:
    spec:
      backoffLimit: 2
      template:
        metadata:
          annotations:
            vault.uw.systems/aws-credentials: "sts-file"
        spec:
          serviceAccountName: speedcheck-backup-writer
          restartPolicy: Never
          containers:
            - name: backup
              image: quay.io/utilitywarehouse/streaming-mongo-burs:v1.1.1
              command: ["/backup/run.sh"]
              env:
                - name: MONGO
                  valueFrom:
                    secretKeyRef:
                      name: speedcheck-secrets
                      key: mongo.servers
                - name: AWS_REGION
                  value: eu-west-1
                - name: COMPRESSION
                  value: zstd
                # <bucket>/<db>: the writer role can write only under this prefix.
                - name: BUCKET
                  value: uw-prod-telecom-backup-medium-son/speedcheck
```

The father and grandfather crons:

| CronJob | `schedule` | `BUCKET` |
|---|---|---|
| `speedcheck-backup-son` | `15 1 * * *` (daily) | `uw-prod-telecom-backup-medium-son/speedcheck` |
| `speedcheck-backup-father` | `45 2 * * 0` (weekly) | `uw-prod-telecom-backup-medium-father/speedcheck` |
| `speedcheck-backup-grandfather` | `45 3 1 * *` (monthly) | `uw-prod-telecom-backup-medium-grandfather/speedcheck` |

`mongodump` can't make incrementals, but a database with incrementals should write them to `<son bucket>/<db>/incremental/` with the same writer role.

#### Restore test

Every week, restore the newest son dump into a temporary database, then write the result to the grandfather bucket

```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: speedcheck-backup-restore-test
  namespace: telecom
spec:
  schedule: "0 6 * * 1"
  concurrencyPolicy: Forbid
  jobTemplate:
    spec:
      backoffLimit: 0
      template:
        metadata:
          annotations:
            vault.uw.systems/aws-credentials: "sts-file"
        spec:
          serviceAccountName: speedcheck-backup-restore
          restartPolicy: Never
          initContainers:
            - name: mongod
              image: mongo:4.4.30
              restartPolicy: Always
              args: ["--bind_ip", "127.0.0.1"]
              startupProbe:
                exec:
                  command: ["mongo", "--quiet", "--eval", "db.adminCommand('ping')"]
                periodSeconds: 5
                failureThreshold: 60
          containers:
            - name: restore
              image: quay.io/utilitywarehouse/streaming-mongo-burs:v1.1.1
              env:
                - name: MONGO
                  value: mongodb://127.0.0.1:27017
                - name: AWS_REGION
                  value: eu-west-1
                - name: COMPRESSION
                  value: zstd
                - name: BUCKET
                  value: uw-prod-telecom-backup-medium-son/speedcheck
                # The restore role can write only under restore-tests/<db>/.
                - name: AUDIT
                  value: uw-prod-telecom-backup-medium-grandfather/restore-tests/speedcheck
              command:
                - /bin/bash
                - -c
                - |
                  set -uo pipefail
                  latest=$(aws s3 ls "s3://${BUCKET}/" | awk '/\.zst$/ {print $4}' | sort | tail -n 1)
                  status=fail
                  [[ -n "${latest}" ]] && /backup/run.sh restore "${latest%.zst}" && status=ok
                  echo "{\"db\":\"speedcheck\",\"restore_point\":\"${latest%.zst}\",\"status\":\"${status}\"}" \
                    | aws s3 cp - "s3://${AUDIT}/$(date -u +%F).json"
                  [[ "${status}" == ok ]]
```

To restore from the replica, set `AWS_REGION` to `eu-west-2` and add `-replica` to the bucket name in `BUCKET`.
