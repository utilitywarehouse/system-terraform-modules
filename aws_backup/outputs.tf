output "buckets" {
  description = "primary bucket name per \"<class>-<tier>\""
  value       = { for k, b in module.bucket : k => b.bucket.name }
}

output "roles" {
  description = "writer and restore role ARNs per database"
  value = {
    for db, m in module.access : db => {
      writer  = m.writer_role_arn
      restore = m.restore_role_arn
    }
  }
}
