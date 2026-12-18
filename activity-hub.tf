# activity-hub deploys its own hostname, worker route, the Access applications
# in front of /admin and /auth, and the bearer token behind them. All of it
# moves to bendrucker/activity-hub, which adopts each object in a `terraform/`
# root with import blocks. Dropping them from state here leaves the Cloudflare
# objects untouched. The zone stays: it is shared substrate.
#
# Order matters. This has to apply before the hub repo's imports land, or two
# states claim the same objects.
#
# The ids the hub repo's import blocks have to carry are recorded on each
# removed block, because deleting the resource blocks also deletes the only
# copy of them in this repo. A wrong id there does not fail loudly, it adopts
# some other object.

removed {
  from = cloudflare_dns_record.hub # c783f775892feb7781197c65222d9612/9b8c3efbca77be34a0a297d4ed834c63

  lifecycle {
    destroy = false
  }
}

removed {
  from = cloudflare_workers_route.hub # c783f775892feb7781197c65222d9612/0f5629d62e24445396937ffa64599dec

  lifecycle {
    destroy = false
  }
}

removed {
  from = cloudflare_zero_trust_access_application.hub_admin # accounts/72bdc77341dc52a3cf4a94097f9ad96f/0bbf69f9-b54f-4b13-b7b9-b2ffc33dec60

  lifecycle {
    destroy = false
  }
}

removed {
  from = cloudflare_zero_trust_access_application.hub_auth # accounts/72bdc77341dc52a3cf4a94097f9ad96f/8737c874-5c6b-4a1e-b89e-248bd2a9533c

  lifecycle {
    destroy = false
  }
}

removed {
  from = cloudflare_zero_trust_access_policy.hub_owner # 72bdc77341dc52a3cf4a94097f9ad96f/4a5528c8-2bc2-4d8c-b8d5-b7134b5c7f28

  lifecycle {
    destroy = false
  }
}

removed {
  from = cloudflare_zero_trust_access_policy.hub_automation # 72bdc77341dc52a3cf4a94097f9ad96f/90146498-b99b-476b-bf23-3abdd3491847

  lifecycle {
    destroy = false
  }
}

# The client_secret is write-once: Cloudflare returns it on create and never
# again, so the hub repo's import adopts the token with an empty secret in
# state. The deployed header value keeps working. Only a rotation, which
# re-issues the secret anyway, needs it back.
removed {
  from = cloudflare_zero_trust_access_service_token.hub # accounts/72bdc77341dc52a3cf4a94097f9ad96f/b2abbe4d-5586-4fee-b8c1-457d10485be4

  lifecycle {
    destroy = false
  }
}

# random_password has no id to import by. The import id is the generated value
# itself, which lives only in this workspace's state and in the worker's
# ADMIN_TOKEN secret. Adopting it in the hub repo means passing a live
# credential through a terminal, and regenerating it rotates the admin bearer
# token. That decision is open, so the hub repo declares nothing for this yet.
removed {
  from = random_password.hub_admin

  lifecycle {
    destroy = false
  }
}

# Cloudflare bindings do not cross into a container, so the activity-hub decode
# container reaches R2 over the S3 API instead. An R2 token carries one
# permission level across every bucket it covers, which is why reading raw and
# writing lake are two tokens rather than one.

data "cloudflare_account_api_token_permission_groups_list" "account" {
  account_id = var.cloudflare_account_id
}

locals {
  # one() fails the apply on an ambiguous match instead of picking a group at
  # random, which would mint a token with the wrong permission.
  r2_bucket_read = one([
    for group in data.cloudflare_account_api_token_permission_groups_list.account.result :
    group.id if group.name == "Workers R2 Storage Bucket Item Read"
  ])

  r2_bucket_write = one([
    for group in data.cloudflare_account_api_token_permission_groups_list.account.result :
    group.id if group.name == "Workers R2 Storage Bucket Item Write"
  ])

  # Buckets created outside a jurisdiction take `default` in the resource key.
  r2_bucket_resource_prefix = "com.cloudflare.edge.r2.bucket.${var.cloudflare_account_id}_default_"

  # Wrangler touches a different Cloudflare API for each binding activity-hub
  # declares, so a token that covers deploys but not D1 fails halfway through a
  # migration. The list mirrors the bindings in wrangler.jsonc.
  automation_permission_group_names = [
    "Workers Scripts Write",
    "Workers KV Storage Write",
    "Workers R2 Storage Write",
    "Workers Tail Read",
    "D1 Write",
    "Queues Write",
    "Workers Containers Write",
    "Workers R2 Data Catalog Write",
    "Account Settings Read",
  ]

  automation_permission_groups = [
    for name in local.automation_permission_group_names : {
      id = one([
        for group in data.cloudflare_account_api_token_permission_groups_list.account.result :
        group.id if group.name == name
      ])
    }
  ]
}

resource "cloudflare_account_token" "hub_r2_raw" {
  account_id = var.cloudflare_account_id
  name       = "activity-hub raw read"
  expires_on = "2027-08-12T00:00:00Z"

  policies = [{
    effect = "allow"

    permission_groups = [{
      id = local.r2_bucket_read
    }]

    resources = jsonencode({
      "${local.r2_bucket_resource_prefix}activity-hub-raw" = "*"
    })
  }]

  lifecycle {
    replace_triggered_by = [terraform_data.cloudflare_token_rotation]
  }
}

resource "cloudflare_account_token" "hub_r2_lake" {
  account_id = var.cloudflare_account_id
  name       = "activity-hub lake write"
  expires_on = "2027-08-12T00:00:00Z"

  policies = [{
    effect = "allow"

    permission_groups = [{
      id = local.r2_bucket_write
    }]

    resources = jsonencode({
      "${local.r2_bucket_resource_prefix}activity-hub-lake" = "*"
    })
  }]

  lifecycle {
    replace_triggered_by = [terraform_data.cloudflare_token_rotation]
  }
}

# Wrangler's own OAuth login expires within a day and cannot be refreshed
# non-interactively, which stalls any unattended work against the worker. This
# token replaces that login, and rotating it is an apply rather than a browser
# round trip.

resource "cloudflare_account_token" "hub_automation" {
  account_id = var.cloudflare_account_id
  name       = "activity-hub automation"
  expires_on = "2027-08-12T00:00:00Z"

  policies = [{
    effect            = "allow"
    permission_groups = local.automation_permission_groups

    resources = jsonencode({
      "com.cloudflare.api.account.${var.cloudflare_account_id}" = "*"
    })
  }]

  lifecycle {
    replace_triggered_by = [terraform_data.cloudflare_token_rotation]

    precondition {
      # A name that stops matching yields a null id, which Cloudflare rejects
      # with an error naming neither the token nor the group.
      condition = alltrue([
        for group in local.automation_permission_groups : group.id != null
      ])
      error_message = join(" ", [
        "One of automation_permission_group_names no longer matches a Cloudflare permission group.",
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
  from = github_actions_secret.activity_hub_ci

  lifecycle {
    destroy = false
  }
}

# The hub repo manages the resources the removed blocks above drop, from an
# `terraform/` root. Below is the Cloudflare token that root runs as, narrow
# enough that the repo can be trusted with a plan. API Tokens Write is not on it, so the hub repo cannot
# widen its own grant and the three tokens above stay minted here.

locals {
  # Access objects are account-scoped, the hostname and the route are
  # zone-scoped, so the token needs one policy of each.
  activity_hub_terraform_account_permission_group_names = [
    # cloudflare_zero_trust_access_application.hub_admin and .hub_auth, and
    # cloudflare_zero_trust_access_policy.hub_owner and .hub_automation.
    "Access: Apps and Policies Write",
    # cloudflare_zero_trust_access_service_token.hub, which the provider
    # documents as its own permission pair.
    "Access: Service Tokens Write",
  ]

  activity_hub_terraform_zone_permission_group_names = [
    "Zone Read",            # every zone-scoped call is gated on it
    "DNS Write",            # cloudflare_dns_record.hub
    "Workers Routes Write", # cloudflare_workers_route.hub
  ]

  # Seven group names exist twice, once per scope, "Access: Apps and Policies
  # Write" among them. Matching on the name alone hands one() two elements and
  # fails the apply, so each lookup names the scope it wants.
  activity_hub_terraform_account_permission_groups = [
    for name in local.activity_hub_terraform_account_permission_group_names : {
      id = one([
        for group in data.cloudflare_account_api_token_permission_groups_list.account.result :
        group.id if group.name == name && contains(group.scopes, "com.cloudflare.api.account")
      ])
    }
  ]

  activity_hub_terraform_zone_permission_groups = [
    for name in local.activity_hub_terraform_zone_permission_group_names : {
      id = one([
        for group in data.cloudflare_account_api_token_permission_groups_list.account.result :
        group.id if group.name == name && contains(group.scopes, "com.cloudflare.api.account.zone")
      ])
    }
  ]
}

resource "cloudflare_account_token" "activity_hub_terraform" {
  account_id = var.cloudflare_account_id
  name       = "activity-hub Terraform"
  # Same rotation cohort as the three tokens above and the bendrucker.me pair.
  expires_on = "2027-08-12T00:00:00Z"

  policies = [
    {
      effect            = "allow"
      permission_groups = local.activity_hub_terraform_account_permission_groups

      resources = jsonencode({
        "com.cloudflare.api.account.${var.cloudflare_account_id}" = "*"
      })
    },
    {
      effect            = "allow"
      permission_groups = local.activity_hub_terraform_zone_permission_groups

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
        [for group in local.activity_hub_terraform_account_permission_groups : group.id != null],
        [for group in local.activity_hub_terraform_zone_permission_groups : group.id != null],
      ))
      error_message = join(" ", [
        "An activity-hub Terraform permission group name no longer matches a Cloudflare permission group at the scope it is looked up in.",
        "Available account groups and their scopes:",
        join(", ", sort([
          for group in data.cloudflare_account_api_token_permission_groups_list.account.result :
          "${group.name} (${join(" ", group.scopes)})"
        ])),
      ])
    }
  }
}

data "github_repository" "activity_hub" {
  name = "activity-hub"
}

data "github_user" "activity_hub_owner" {
  username = split("/", data.github_repository.activity_hub.full_name)[0]
}

# activity-hub sends immutable OIDC subjects, which name the owner and the
# repository with their numeric ids so a rename can't take over its trust.
locals {
  activity_hub_oidc_subject_prefix = "repo:${data.github_user.activity_hub_owner.login}@${data.github_user.activity_hub_owner.id}/${data.github_repository.activity_hub.name}@${data.github_repository.activity_hub.repo_id}"
}

module "activity_hub_root" {
  source = "./modules/app-root"

  name                        = "activity-hub"
  repository                  = data.github_repository.activity_hub.full_name
  oidc_subject_prefix         = local.activity_hub_oidc_subject_prefix
  github_actions_provider_arn = local.github_actions_provider_arn
  state_bucket                = "ben-drucker-terraform-state"
  cloudflare_api_token        = cloudflare_account_token.activity_hub_terraform.value
}

# activity-hub's deploy reads these, and its worker gets the R2 keys as secrets
# on each deploy. S3 reads an R2 token's id as the access key id and the SHA-256
# of its value as the secret access key. The token itself also serves wrangler
# from a laptop, read with the Administrator profile.
module "activity_hub_ci" {
  source = "./modules/app-ci"

  name                        = "activity-hub"
  subjects                    = ["${local.activity_hub_oidc_subject_prefix}:ref:refs/heads/main"]
  github_actions_provider_arn = local.github_actions_provider_arn

  values = {
    CLOUDFLARE_API_TOKEN      = cloudflare_account_token.hub_automation.value
    R2_RAW_ACCESS_KEY_ID      = cloudflare_account_token.hub_r2_raw.id
    R2_RAW_SECRET_ACCESS_KEY  = sha256(cloudflare_account_token.hub_r2_raw.value)
    R2_LAKE_ACCESS_KEY_ID     = cloudflare_account_token.hub_r2_lake.id
    R2_LAKE_SECRET_ACCESS_KEY = sha256(cloudflare_account_token.hub_r2_lake.value)
  }
}
