# The GitHub environments that app repositories' terraform/ roots run in. The
# roles they name live in this account and come from the root module
# (modules/app-root), and each role trusts exactly one of these environments.

locals {
  # Repository name to the name its roles, state prefix, and secret use.
  apps = {
    "bendrucker.me" = "bendrucker-me"
    "activity-hub"  = "activity-hub"
  }

  app_environments = merge([
    for repository, app in local.apps : {
      "${repository}:terraform-plan" = { repository = repository, environment = "terraform-plan", role = "${app}-terraform-plan", app = app }
      "${repository}:terraform"      = { repository = repository, environment = "terraform", role = "${app}-terraform", app = app }
    }
  ]...)
}

data "github_repository" "app" {
  for_each = local.apps

  name = each.key
}

resource "github_repository_environment" "app" {
  for_each = local.app_environments

  repository  = data.github_repository.app[each.value.repository].name
  environment = each.value.environment

  dynamic "deployment_branch_policy" {
    for_each = each.value.environment == "terraform" ? [true] : []

    content {
      protected_branches     = false
      custom_branch_policies = true
    }
  }
}

# Only main applies, so a workflow from another branch never gets a token the
# apply role accepts.
resource "github_repository_environment_deployment_policy" "app_main" {
  for_each = { for key, env in local.app_environments : key => env if env.environment == "terraform" }

  repository     = github_repository_environment.app[each.key].repository
  environment    = github_repository_environment.app[each.key].environment
  branch_pattern = data.github_repository.app[each.value.repository].default_branch
}

resource "github_actions_environment_variable" "app_aws_role_arn" {
  for_each = local.app_environments

  repository    = github_repository_environment.app[each.key].repository
  environment   = github_repository_environment.app[each.key].environment
  variable_name = "AWS_ROLE_ARN"
  value         = "arn:aws:iam::${local.account_id}:role/managed/${each.value.role}"
}

resource "github_actions_environment_variable" "app_cloudflare_api_token_secret" {
  for_each = local.app_environments

  repository    = github_repository_environment.app[each.key].repository
  environment   = github_repository_environment.app[each.key].environment
  variable_name = "CLOUDFLARE_API_TOKEN_SECRET"
  value         = "terraform/${each.value.app}/cloudflare-api-token"
}
