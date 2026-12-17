variable "name" {
  type        = string
  description = "Short name for the app root, used in role names, the state key prefix, and the secret name"
}

variable "repository" {
  type        = string
  description = "GitHub repository full name (owner/name) whose terraform-plan and terraform environments may assume the roles"
}

variable "github_actions_provider_arn" {
  type        = string
  description = "ARN of the GitHub Actions OIDC provider in this account"
}

variable "state_bucket" {
  type        = string
  description = "S3 bucket holding the app root's state under the name prefix"
}

variable "cloudflare_api_token" {
  type        = string
  description = "Cloudflare API token the app root runs as"
  sensitive   = true
}

variable "oidc_subject_prefix" {
  type        = string
  default     = null
  description = "Prefix of the repository's GitHub OIDC sub claim, for a repository that sends immutable subjects (repo:owner@id/name@id). Defaults to repo:<repository>"
}
