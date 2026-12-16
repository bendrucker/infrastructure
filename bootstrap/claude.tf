# The GitHub environments bendrucker/claude's workflows run in. The roles they
# name live in the agents account and come from the root module (agents.tf),
# and each role trusts exactly one of these environments. Writing environments
# in another repository takes an admin token, which no workflow holds, so they
# live here with this repository's own environments and apply locally.

data "github_repository" "claude" {
  name = "claude"
}

data "aws_organizations_organization" "this" {}

locals {
  agents_account_id = one([
    for account in data.aws_organizations_organization.this.accounts :
    account.id if account.name == "agents"
  ])

  # Environment name and the agents-account role it hands out. The names and
  # paths match the roles in agents.tf.
  claude_environments = {
    terraform-plan  = { role = "terraform-plan", main_only = false }
    terraform       = { role = "terraform", main_only = true }
    actions-sandbox = { role = "actions-sandbox", main_only = true }
  }
}

resource "github_repository_environment" "claude" {
  for_each = local.claude_environments

  repository  = data.github_repository.claude.name
  environment = each.key

  dynamic "deployment_branch_policy" {
    for_each = each.value.main_only ? [true] : []

    content {
      protected_branches     = false
      custom_branch_policies = true
    }
  }
}

# Only main deploys to these, so a workflow from another branch or a fork pull
# request never gets a token their roles accept.
resource "github_repository_environment_deployment_policy" "claude_main" {
  for_each = { for name, env in local.claude_environments : name => env if env.main_only }

  repository     = data.github_repository.claude.name
  environment    = github_repository_environment.claude[each.key].environment
  branch_pattern = data.github_repository.claude.default_branch
}

resource "github_actions_environment_variable" "claude_aws_role_arn" {
  for_each = local.claude_environments

  repository    = data.github_repository.claude.name
  environment   = github_repository_environment.claude[each.key].environment
  variable_name = "AWS_ROLE_ARN"
  value         = "arn:aws:iam::${local.agents_account_id}:role/managed/${each.value.role}"
}

# actions-sandbox predates this file: the claude root created it. Its
# deployment branch policy imports by an ID only the API knows, so the README
# imports it by command before the first apply.
import {
  to = github_repository_environment.claude["actions-sandbox"]
  id = "claude:actions-sandbox"
}

import {
  to = github_actions_environment_variable.claude_aws_role_arn["actions-sandbox"]
  id = "claude:actions-sandbox:AWS_ROLE_ARN"
}
