output "role_arns" {
  description = "Role ARNs keyed by plan and apply"
  value       = { for key, role in aws_iam_role.this : key => role.arn }
}

output "cloudflare_api_token_secret" {
  description = "Name of the Secrets Manager secret holding the Cloudflare token"
  value       = aws_secretsmanager_secret.cloudflare_api_token.name
}
