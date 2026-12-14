# Runs exchange a GitHub OIDC token, requested with each identity's audience,
# for a Tailscale API token. Tailscale generates the audience and the client ID.
#
# federated_keys lets the apply identity create federated identities. A
# credential can only grant the scopes it holds, so the rest cover every
# credential the root module creates. Tags come from tagOwners entries naming
# tag:terraform in tailscale/policy.hujson.
resource "tailscale_federated_identity" "terraform" {
  description = "infrastructure apply (GitHub Actions)"
  scopes      = ["policy_file", "oauth_keys", "auth_keys", "federated_keys"]
  tags        = ["tag:terraform"]
  issuer      = "https://token.actions.githubusercontent.com"
  subject     = local.github_subject["production"]
}

# Plans refresh what the root module manages and write nothing.
resource "tailscale_federated_identity" "terraform_plan" {
  description = "infrastructure plan (GitHub Actions)"
  scopes      = ["all:read"]
  issuer      = "https://token.actions.githubusercontent.com"
  subject     = local.github_subject["plan"]
}

locals {
  tailscale_identities = {
    plan       = tailscale_federated_identity.terraform_plan
    production = tailscale_federated_identity.terraform
  }

  tailscale_variables = merge([
    for environment, identity in local.tailscale_identities : {
      "${environment}/TAILSCALE_OAUTH_CLIENT_ID" = { environment = environment, value = identity.id }
      "${environment}/TAILSCALE_AUDIENCE"        = { environment = environment, value = identity.audience }
    }
  ]...)
}

resource "github_actions_environment_variable" "tailscale" {
  for_each = local.tailscale_variables

  repository    = data.github_repository.infrastructure.name
  environment   = local.environments[each.value.environment]
  variable_name = split("/", each.key)[1]
  value         = each.value.value

  depends_on = [
    github_repository_environment.plan,
    github_repository_environment.production,
  ]
}
