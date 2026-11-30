variable "name" {
  description = "(required) Descriptive name of the bucket, without any prefixes"
}

variable "team" {
  description = "(required) Name of the team"
}

variable "public" {
  description = "Should the bucket objects be publicly accesible?"
  type        = bool
  default     = false
}

variable "object_expiration" {
  description = "Enable object deletion after a defined amount of days"
  type        = bool
  default     = false
}

variable "object_expiration_days" {
  description = "Amount of days before expiration"
  type        = number
  default     = 30
}

variable "versioning" {
  description = "Enable versioning for bucket objects"
  type        = bool
  default     = false
}

variable "version_expiration" {
  description = "Enable version deletion after a defined amount of days"
  type        = bool
  default     = false
}

variable "version_expiration_days" {
  description = "Amount of days before expiration of past versions"
  type        = number
  default     = 30
}

variable "use_intelligent_tiering" {
  description = "Enable use of intelligent tiering even without object or version expiration"
  type        = bool
  default     = true
}

variable "object_lock_enabled" {
  description = "Enable Object Lock. Needs versioning = true. Set the retention with aws_s3_bucket_object_lock_configuration. It cannot be turned off after the bucket is created."
  type        = bool
  default     = false
}

variable "abort_incomplete_multipart_upload_days" {
  description = "Retention period for incomplete multipart uplaods"
  type        = number
  default     = null
}

locals {
  # bucket name that complies with UW's permission boundaries
  prefixed_name = "uw-${local.caller_account_alias}-${var.team}-${var.name}"
}
