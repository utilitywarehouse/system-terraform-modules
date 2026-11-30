variable "name_prefix" {
  description = "team name or team prefix - e.g. \"telecom\" gives \"uw-telecom-backup-<class>-<tier>-<env>\"."
  type        = string

  validation {
    # Longest bucket: "uw-<prefix>-backup-critical-grandfather-prod-replica" = 44 + prefix <= 63.
    condition     = can(regex("^[a-z0-9]+(-[a-z0-9]+)*$", var.name_prefix)) && length(var.name_prefix) <= 19
    error_message = "name_prefix must be at most 19 lower case letters, digits and single dashes. Bucket names have a 63 character limit."
  }
}

variable "databases" {
  description = "one entry per database. The key is the S3 prefix and the role name part. rpo_class is critical, high, medium or low."
  type = map(object({
    rpo_class = string
  }))

  validation {
    condition     = alltrue([for db in values(var.databases) : contains(["critical", "high", "medium", "low"], db.rpo_class)])
    error_message = "rpo_class must be critical, high, medium or low."
  }
}

variable "environment" {
  type = string
}

variable "account_id" {
  type = string
}

variable "team" {
  description = "team name; selects the sys-<team>-boundary permissions boundary"
  type        = string
}

variable "assume_role_policy" {
  description = "trust policy for the writer and restore roles; the Vault credentials provider"
  type        = string
}

variable "admin_principal_arns" {
  description = "principals allowed to change backup bucket protections"
  type        = list(string)
}
