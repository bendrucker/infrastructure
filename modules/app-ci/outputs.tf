output "role_arn" {
  description = "Role the app's CI assumes"
  value       = aws_iam_role.this.arn
}

output "secret" {
  description = "Name of the Secrets Manager secret CI reads"
  value       = aws_secretsmanager_secret.this.name
}
