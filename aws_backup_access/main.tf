# Writer and restore roles for one database in a team's shared backup buckets.
# Every object permission is limited to "<bucket>/<db>/*", and every list
# permission to the "<db>/" prefix, so one database's credentials cannot reach
# another database's backups (Standard requirement 5, Segregated).

locals {
  boundary = "arn:aws:iam::${var.account_id}:policy/sys-${replace(var.team, "/^uw-/", "")}-boundary"

  primary_bucket_arns = values(var.bucket_arns)
  all_bucket_arns     = concat(local.primary_bucket_arns, var.replica_bucket_arns)
}

# --- Writer - write-only on its own prefix

data "aws_iam_policy_document" "writer" {
  statement {
    actions = [
      "s3:PutObject",
      "s3:AbortMultipartUpload",
      "s3:ListMultipartUploadParts",
    ]
    resources = [for arn in local.primary_bucket_arns : "${arn}/${var.db}/*"]
  }
}

resource "aws_iam_role" "writer" {
  name                 = "${var.team}-${var.db}-backup-writer"
  assume_role_policy   = var.assume_role_policy
  permissions_boundary = local.boundary
  max_session_duration = 7200
}

resource "aws_iam_role_policy" "writer" {
  name   = "${var.team}-${var.db}-backup-writer"
  role   = aws_iam_role.writer.id
  policy = data.aws_iam_policy_document.writer.json
}

# restore - read-only on its own prefix in the primary and replica buckets, plus write of test results

data "aws_iam_policy_document" "restore" {
  statement {
    actions = [
      "s3:ListBucket",
      "s3:ListBucketVersions",
    ]
    resources = local.all_bucket_arns
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["${var.db}/*"]
    }
  }

  statement {
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion",
    ]
    resources = [for arn in local.all_bucket_arns : "${arn}/${var.db}/*"]
  }

  # Write permissions for recovery test audits.
  statement {
    actions   = ["s3:PutObject"]
    resources = ["${var.bucket_arns["grandfather"]}/restore-tests/${var.db}/*"]
  }
}

resource "aws_iam_role" "restore" {
  name                 = "${var.team}-${var.db}-backup-restore"
  assume_role_policy   = var.assume_role_policy
  permissions_boundary = local.boundary
  max_session_duration = 7200
}

resource "aws_iam_role_policy" "restore" {
  name   = "${var.team}-${var.db}-backup-restore"
  role   = aws_iam_role.restore.id
  policy = data.aws_iam_policy_document.restore.json
}
