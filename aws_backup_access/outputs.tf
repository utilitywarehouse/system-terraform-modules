output "writer_role_arn" {
  value = aws_iam_role.writer.arn
}

output "restore_role_arn" {
  value = aws_iam_role.restore.arn
}
