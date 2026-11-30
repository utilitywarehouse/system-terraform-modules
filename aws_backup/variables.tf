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

variable "account_id" {
  type = string
}

variable "team" {
  description = "team name - used in bucket and role names, and selects the sys-<team>-boundary permissions boundary"
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]+(-[a-z0-9]+)*$", var.team)) && !startswith(var.team, "uw-")
    error_message = "team must be lower case letters, digits and single dashes, with no \"uw-\" prefix."
  }
}

variable "assume_role_policy" {
  description = "trust policy for the writer and restore roles; the Vault credentials provider"
  type        = string
}

variable "admin_principal_arns" {
  description = "principals allowed to change backup bucket protections"
  type        = list(string)
}
