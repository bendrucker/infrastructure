# CI in the bendrucker.me repo deploys four workers and applies the D1
# migrations with a single token. The token in the repo secret predates the
# database, so `d1 migrations apply` answers 7403 and the deploy job it gates
# has never run. Minting the token here means the permission list is reviewable
# and a rotation is an apply rather than a click.

locals {
  # Mirrors the bindings across bendrucker.me's four wrangler configs: the
  # worker scripts themselves, the activity database the site and the github
  # worker share, the session and strava namespaces, and the activity-hub raw
  # bucket the photo route reads.
  bendrucker_me_permission_group_names = [
    "Workers Scripts Write",
    "D1 Write",
    "Workers KV Storage Write",
    "Workers R2 Storage Write",
    "Account Settings Read",
  ]

  # Worker routes are zone-scoped, so they cannot ride along in the account
  # policy above and need a second policy naming the zone.
  bendrucker_me_routes_write = one([
    for group in data.cloudflare_account_api_token_permission_groups_list.account.result :
    group.id if group.name == "Workers Routes Write"
  ])

  bendrucker_me_permission_groups = [
    for name in local.bendrucker_me_permission_group_names : {
      id = one([
        for group in data.cloudflare_account_api_token_permission_groups_list.account.result :
        group.id if group.name == name
      ])
    }
  ]
}

resource "cloudflare_account_token" "bendrucker_me_ci" {
  account_id = var.cloudflare_account_id
  name       = "bendrucker.me CI"
  # Shared with the activity-hub tokens so one rotation covers every token this
  # workspace issues.
  expires_on = "2027-08-12T00:00:00Z"

  policies = [
    {
      effect            = "allow"
      permission_groups = local.bendrucker_me_permission_groups

      resources = jsonencode({
        "com.cloudflare.api.account.${var.cloudflare_account_id}" = "*"
      })
    },
    # The www worker declares a custom_domain route, so wrangler updates
    # /zones/{zone}/workers/routes on every deploy.
    {
      effect = "allow"

      permission_groups = [{
        id = local.bendrucker_me_routes_write
      }]

      resources = jsonencode({
        "com.cloudflare.api.account.zone.${cloudflare_zone.vanity.id}" = "*"
      })
    },
  ]

  lifecycle {
    replace_triggered_by = [terraform_data.cloudflare_token_rotation]

    precondition {
      # A name that stops matching yields a null id, which Cloudflare rejects
      # with an error naming neither the token nor the group.
      condition = alltrue(concat(
        [for group in local.bendrucker_me_permission_groups : group.id != null],
        [local.bendrucker_me_routes_write != null],
      ))
      error_message = join(" ", [
        "A bendrucker.me CI permission group name no longer matches a Cloudflare permission group.",
        "Available account groups:",
        join(", ", sort([
          for group in data.cloudflare_account_api_token_permission_groups_list.account.result :
          group.name
        ])),
      ])
    }
  }
}

# Cloudflare tokens are delivered from a separate workspace now. Forgetting the
# secret keeps this workspace from writing the old value back over the new one.
removed {
  from = github_actions_secret.bendrucker_me_ci

  lifecycle {
    destroy = false
  }
}

# The website repo manages its own DNS record and redirect ruleset from a
# `terraform/` root. Below is the Cloudflare token that root runs as, narrow
# enough that the repo can be trusted with a plan.

locals {
  # One per resource the terraform root manages, plus the zone read every
  # zone-scoped API call is gated on. All four groups are
  # com.cloudflare.api.account.zone, so unlike the CI token above this needs no
  # account policy at all and cannot reach Workers, R2, or D1.
  bendrucker_me_terraform_permission_group_names = [
    "Zone Read",
    "DNS Write",                   # cloudflare_dns_record.apex
    "Dynamic URL Redirects Write", # cloudflare_ruleset.redirects
    "Zone Transform Rules Write",  # cloudflare_ruleset.response_headers
  ]

  bendrucker_me_terraform_permission_groups = [
    for name in local.bendrucker_me_terraform_permission_group_names : {
      id = one([
        for group in data.cloudflare_account_api_token_permission_groups_list.account.result :
        group.id if group.name == name
      ])
    }
  ]
}

resource "cloudflare_account_token" "bendrucker_me_terraform" {
  account_id = var.cloudflare_account_id
  name       = "bendrucker.me Terraform"
  # Same rotation cohort as the CI token above and the activity-hub tokens.
  expires_on = "2027-08-12T00:00:00Z"

  policies = [{
    effect            = "allow"
    permission_groups = local.bendrucker_me_terraform_permission_groups

    resources = jsonencode({
      "com.cloudflare.api.account.zone.${cloudflare_zone.vanity.id}" = "*"
    })
  }]

  lifecycle {
    replace_triggered_by = [terraform_data.cloudflare_token_rotation]

    precondition {
      # A name that stops matching yields a null id, which Cloudflare rejects
      # with an error naming neither the token nor the group.
      condition = alltrue([
        for group in local.bendrucker_me_terraform_permission_groups : group.id != null
      ])
      error_message = join(" ", [
        "A bendrucker.me Terraform permission group name no longer matches a Cloudflare permission group.",
        "Available account groups:",
        join(", ", sort([
          for group in data.cloudflare_account_api_token_permission_groups_list.account.result :
          group.name
        ])),
      ])
    }
  }
}

data "github_repository" "bendrucker_me" {
  name = "bendrucker.me"
}

module "bendrucker_me_root" {
  source = "./modules/app-root"

  name                        = "bendrucker-me"
  repository                  = data.github_repository.bendrucker_me.full_name
  github_actions_provider_arn = local.github_actions_provider_arn
  state_bucket                = "ben-drucker-terraform-state"
  cloudflare_api_token        = cloudflare_account_token.bendrucker_me_terraform.value
}

# Pull requests deploy previews, and main deploys production and sweeps old
# previews. A fork's pull request gets no OIDC token and cannot assume the role.
module "bendrucker_me_ci" {
  source = "./modules/app-ci"

  name = "bendrucker-me"
  subjects = [
    "repo:${data.github_repository.bendrucker_me.full_name}:pull_request",
    "repo:${data.github_repository.bendrucker_me.full_name}:ref:refs/heads/main",
  ]
  github_actions_provider_arn = local.github_actions_provider_arn

  values = {
    CLOUDFLARE_API_TOKEN = cloudflare_account_token.bendrucker_me_ci.value
  }
}
