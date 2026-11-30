# Shared, locked GFS backup buckets for one team's databases, with one
# writer and one restore role per database, limited to the database's prefix
#
# Layout: s3://uw-<name_prefix>-backup-<class>-<tier>-<env>/<db>/...
#   class = RPO class (high, medium, low)
#   tier  = GFS tier (son, father, grandfather)
# Isolation between databases is by IAM prefix
# Object Lock makes cross-database deletion impossible in any case

locals {
  # Retention in days per RPO class and GFS tier
  # "critical" also needs synchronous multi-master replication, which mongodump
  # cannot give. These buckets cover only the backup part of it.
  backup_retention = {
    critical = {
      son         = { retention_days = 14, ia_after_days = null }  # 2 weeks
      father      = { retention_days = 84, ia_after_days = 30 }    # 12 weeks
      grandfather = { retention_days = 730, ia_after_days = 30 }   # 24 months
    }
    high = {
      son         = { retention_days = 14, ia_after_days = null }  # 2 weeks
      father      = { retention_days = 84, ia_after_days = 30 }    # 12 weeks
      grandfather = { retention_days = 365, ia_after_days = 30 }   # 12 months
    }
    medium = {
      son         = { retention_days = 28, ia_after_days = null }  # 4 weeks
      father      = { retention_days = 56, ia_after_days = 30 }    # 8 weeks
      grandfather = { retention_days = 365, ia_after_days = 30 }   # 12 months
    }
    low = {
      son         = { retention_days = 84, ia_after_days = 30 }    # 12 weeks
      father      = { retention_days = 183, ia_after_days = 30 }   # 6 months
      grandfather = { retention_days = 365, ia_after_days = 30 }   # 12 months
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

  backup_bucket_name = {
    for k, _ in local.backup_buckets : k => "uw-${var.name_prefix}-backup-${k}-${var.environment}"
  }
}

# Primary copy
module "bucket" {
  source   = "../../../../equipment-quoting-api/terraform/modules/locked_backup_bucket"
  for_each = local.backup_buckets

  name                 = local.backup_bucket_name[each.key]
  retention_days       = each.value.retention_days
  ia_after_days        = each.value.ia_after_days
  admin_principal_arns = var.admin_principal_arns
}

# Locked copy in a second region.
module "replica" {
  source    = "../../../../equipment-quoting-api/terraform/modules/locked_backup_bucket"
  for_each  = local.backup_buckets
  providers = { aws = aws.replica }

  name                 = "${local.backup_bucket_name[each.key]}-replica"
  retention_days       = each.value.retention_days
  ia_after_days        = each.value.ia_after_days
  admin_principal_arns = var.admin_principal_arns
}

# Per-database writer and restore roles
module "access" {
  source   = "../aws_backup_access"
  for_each = var.databases

  db          = each.key
  name_prefix = var.name_prefix
  account_id  = var.account_id
  team        = var.team

  assume_role_policy = var.assume_role_policy

  bucket_arns = {
    for tier in ["son", "father", "grandfather"] :
    tier => "arn:aws:s3:::${local.backup_bucket_name["${each.value.rpo_class}-${tier}"]}"
  }
  replica_bucket_arns = [
    for tier in ["son", "father", "grandfather"] :
    "arn:aws:s3:::${local.backup_bucket_name["${each.value.rpo_class}-${tier}"]}-replica"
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
    resources = [for b in module.bucket : b.arn]
  }

  statement {
    actions = [
      "s3:GetObjectVersionForReplication",
      "s3:GetObjectVersionAcl",
      "s3:GetObjectVersionTagging",
      "s3:GetObjectRetention",
      "s3:GetObjectLegalHold",
    ]
    resources = [for b in module.bucket : "${b.arn}/*"]
  }

  statement {
    actions   = ["s3:ReplicateObject", "s3:ReplicateTags"]
    resources = [for b in module.replica : "${b.arn}/*"]
  }
}

resource "aws_iam_role" "replication" {
  name                 = "${var.name_prefix}-backup-replication"
  assume_role_policy   = data.aws_iam_policy_document.s3_replication_assume.json
  permissions_boundary = "arn:aws:iam::${var.account_id}:policy/sys-${replace(var.team, "/^uw-/", "")}-boundary"
}

resource "aws_iam_role_policy" "replication" {
  name   = "${var.name_prefix}-backup-replication"
  role   = aws_iam_role.replication.id
  policy = data.aws_iam_policy_document.replication.json
}

resource "aws_s3_bucket_replication_configuration" "this" {
  for_each = local.backup_buckets

  bucket = module.bucket[each.key].name
  role   = aws_iam_role.replication.arn

  rule {
    id     = "replicate-${each.key}"
    status = "Enabled"
    filter {}

    delete_marker_replication {
      status = "Disabled"
    }

    destination {
      bucket        = module.replica[each.key].arn
      storage_class = "STANDARD"

      # Exposes OperationsFailedReplication / ReplicationLatency in CloudWatch.
      metrics {
        status = "Enabled"
      }
    }
  }

  depends_on = [
    module.bucket,
    module.replica,
  ]
}
