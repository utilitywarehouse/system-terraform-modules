variable "db" {
  description = "database name; used as the S3 prefix and in role names"
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9-]+$", var.db))
    error_message = "db must be lower case letters, digits and dashes, so it cannot widen the prefix (no '*', '?' or '/')."
  }
}

variable "account_id" {
  type = string
}

variable "team" {
  type = string
}

variable "assume_role_policy" {
  description = "trust policy; the Vault credentials provider"
  type        = string
}

variable "bucket_arns" {
  description = "primary bucket ARN for each GFS tier: son, father, grandfather"
  type        = map(string)
}

variable "replica_bucket_arns" {
  description = "replica bucket ARNs; the restore role can read from them"
  type        = list(string)
}
