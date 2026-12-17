variable "name" {
  type        = string
  description = "Short name for the app, used in the role and secret names"
}

variable "subjects" {
  type        = list(string)
  description = "GitHub OIDC subject patterns allowed to assume the CI role"
}

variable "github_actions_provider_arn" {
  type        = string
  description = "ARN of the GitHub Actions OIDC provider in this account"
}

variable "values" {
  type        = map(string)
  description = "Credentials the app's CI reads, stored as one JSON secret"
  sensitive   = true
}
