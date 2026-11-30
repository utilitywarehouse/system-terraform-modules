# Shared, locked GFS backup buckets for one team's databases, with one
# writer and one restore role per database, limited to the database's prefix
#
# Layout: s3://uw-<account alias>-<team>-backup-<class>-<tier>/<db>/...
#   class = RPO class (critical, high, medium, low)
#   tier  = GFS tier (son, father, grandfather)
# Isolation between databases is by IAM prefix
# Object Lock makes cross-database deletion impossible in any case

locals {
  # Retention in days per RPO class and GFS tier
  backup_retention = {
    critical = {
      son         = { retention_days = 14, intelligent_tiering = false } # 2 weeks
      father      = { retention_days = 84, intelligent_tiering = true } # 12 weeks
      grandfather = { retention_days = 730, intelligent_tiering = true } # 24 months
    }
    high = {
      son         = { retention_days = 14, intelligent_tiering = false } # 2 weeks
      father      = { retention_days = 84, intelligent_tiering = true } # 12 weeks
      grandfather = { retention_days = 365, intelligent_tiering = true } # 12 months
    }
    medium = {
      son         = { retention_days = 28, intelligent_tiering = false } # 4 weeks
      father      = { retention_days = 56, intelligent_tiering = true } # 8 weeks
      grandfather = { retention_days = 365, intelligent_tiering = true } # 12 months
    }
    low = {
      son         = { retention_days = 84, intelligent_tiering = true } # 12 weeks
      father      = { retention_days = 183, intelligent_tiering = true } # 6 months
      grandfather = { retention_days = 365, intelligent_tiering = true } # 12 months
    }
  }

  # Only make required buckets
  backup_classes_in_use = toset([for db in var.databases : db.rpo_class])

  backup_buckets = merge([
    for class in local.backup_classes_in_use : {
      for tier, cfg in local.backup_retention[class] :
      "${class}-${tier}" => merge(cfg, { class = class, tier = tier })
    }
  ]...)

  backup_bucket_name  = { for k, b in module.bucket : k => b.bucket.name }
  replica_bucket_name = { for k, b in module.replica : k => b.bucket.name }

  locked_buckets = merge(
    { for k, name in local.backup_bucket_name : "primary-${k}" => { name = name } },
    { for k, name in local.replica_bucket_name : "replica-${k}" => { name = name } },
  )
}

# Primary copy
module "bucket" {
  source   = "../aws_bucket"
  for_each = local.backup_buckets

  team = var.team
  name = "backup-${each.key}"

  versioning              = true
  object_lock_enabled     = true
  use_intelligent_tiering = each.value.intelligent_tiering

  # Expire one day after the lock runs out, and remove the old version at once.
  object_expiration                      = true
  object_expiration_days                 = each.value.retention_days + 1
  version_expiration                     = true
  version_expiration_days                = 1
  abort_incomplete_multipart_upload_days = 1
}

# Locked copy in a second region.
module "replica" {
  source    = "../aws_bucket"
  for_each  = local.backup_buckets
  providers = { aws = aws.replica }

  team = var.team
  name = "backup-${each.key}-replica"

  versioning              = true
  object_lock_enabled     = true
  use_intelligent_tiering = each.value.intelligent_tiering

  object_expiration                      = true
  object_expiration_days                 = each.value.retention_days + 1
  version_expiration                     = true
  version_expiration_days                = 1
  abort_incomplete_multipart_upload_days = 1
}

# Nobody, root included, can delete or overwrite an object version until the
# retention period ends.
resource "aws_s3_bucket_object_lock_configuration" "bucket" {
  for_each = local.backup_buckets

  bucket = module.bucket[each.key].bucket.id
  rule {
    default_retention {
      mode = "COMPLIANCE"
      days = each.value.retention_days
    }
  }
}

resource "aws_s3_bucket_object_lock_configuration" "replica" {
  for_each = local.backup_buckets
  provider = aws.replica

  bucket = module.replica[each.key].bucket.id
  rule {
    default_retention {
      mode = "COMPLIANCE"
      days = each.value.retention_days
    }
  }
}

data "aws_iam_policy_document" "bucket" {
  for_each = local.locked_buckets

  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      "arn:aws:s3:::${each.value.name}",
      "arn:aws:s3:::${each.value.name}/*",
    ]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  statement {
    sid    = "DenyProtectionChanges"
    effect = "Deny"
    actions = [
      "s3:DeleteBucket",
      "s3:DeleteBucketPolicy",
      "s3:PutBucketPolicy",
      "s3:PutBucketVersioning",
      "s3:PutBucketObjectLockConfiguration",
      "s3:PutLifecycleConfiguration",
      "s3:PutReplicationConfiguration",
      "s3:PutEncryptionConfiguration",
    ]
    resources = ["arn:aws:s3:::${each.value.name}"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnNotLike"
      variable = "aws:PrincipalArn"
      values   = var.admin_principal_arns
    }
  }
}

resource "aws_s3_bucket_policy" "bucket" {
  for_each = local.backup_buckets

  bucket = module.bucket[each.key].bucket.id
  policy = data.aws_iam_policy_document.bucket["primary-${each.key}"].json

  depends_on = [module.bucket]
}

resource "aws_s3_bucket_policy" "replica" {
  for_each = local.backup_buckets
  provider = aws.replica

  bucket = module.replica[each.key].bucket.id
  policy = data.aws_iam_policy_document.bucket["replica-${each.key}"].json

  depends_on = [module.replica]
}

# Per-database writer and restore roles
module "access" {
  source   = "../aws_backup_access"
  for_each = var.databases

  db         = each.key
  account_id = var.account_id
  team       = var.team

  assume_role_policy = var.assume_role_policy

  bucket_arns = {
    for tier in ["son", "father", "grandfather"] :
    tier => "arn:aws:s3:::${local.backup_bucket_name["${each.value.rpo_class}-${tier}"]}"
  }
  replica_bucket_arns = [
    for tier in ["son", "father", "grandfather"] :
    "arn:aws:s3:::${local.replica_bucket_name["${each.value.rpo_class}-${tier}"]}"
  ]
}

# Replication
data "aws_iam_policy_document" "s3_replication_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["s3.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "replication" {
  statement {
    actions   = ["s3:GetReplicationConfiguration", "s3:ListBucket"]
    resources = [for b in module.bucket : b.bucket.arn]
  }

  statement {
    actions = [
      "s3:GetObjectVersionForReplication",
      "s3:GetObjectVersionAcl",
      "s3:GetObjectVersionTagging",
      "s3:GetObjectRetention",
      "s3:GetObjectLegalHold",
    ]
    resources = [for b in module.bucket : "${b.bucket.arn}/*"]
  }

  statement {
    actions   = ["s3:ReplicateObject", "s3:ReplicateTags"]
    resources = [for b in module.replica : "${b.bucket.arn}/*"]
  }
}

resource "aws_iam_role" "replication" {
  name                 = "${var.team}-backup-replication"
  assume_role_policy   = data.aws_iam_policy_document.s3_replication_assume.json
  permissions_boundary = "arn:aws:iam::${var.account_id}:policy/sys-${replace(var.team, "/^uw-/", "")}-boundary"

  lifecycle {
    precondition {
      condition     = alltrue([for name in values(local.replica_bucket_name) : length(name) <= 63])
      error_message = "A bucket name is longer than 63 characters. Use a shorter team name."
    }
  }
}

resource "aws_iam_role_policy" "replication" {
  name   = "${var.team}-backup-replication"
  role   = aws_iam_role.replication.id
  policy = data.aws_iam_policy_document.replication.json
}

resource "aws_s3_bucket_replication_configuration" "replication" {
  for_each = local.backup_buckets

  bucket = module.bucket[each.key].bucket.id
  role   = aws_iam_role.replication.arn

  rule {
    id     = "replicate-${each.key}"
    status = "Enabled"
    filter {}

    delete_marker_replication {
      status = "Disabled"
    }

    destination {
      bucket        = module.replica[each.key].bucket.arn
      storage_class = "INTELLIGENT_TIERING"

      # Exposes OperationsFailedReplication / ReplicationLatency in CloudWatch.
      metrics {
        status = "Enabled"
      }
    }
  }

  depends_on = [
    module.bucket,
    module.replica,
    aws_s3_bucket_object_lock_configuration.replica,
  ]
}
