# GitHub Actions runs the root module. Each run presents a GitHub OIDC token to
# AWS and Tailscale, so no access key or API key is stored for it. The root
# module used to own this identity provider. It moved here because the roles
# that every root run assumes depend on it, and a run must not be able to
# delete the provider it authenticates through.
resource "aws_iam_openid_connect_provider" "github_actions" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

import {
  to = aws_iam_openid_connect_provider.github_actions
  id = "arn:aws:iam::${local.account_id}:oidc-provider/token.actions.githubusercontent.com"
}

data "github_repository" "infrastructure" {
  name = "infrastructure"
}

# Pull requests and the scheduled drift check plan in the plan environment.
# Pushes to main apply in production, which admits main alone. GitHub writes
# the environment into the token's subject, so each role below trusts exactly
# one environment, and a workflow from a fork never receives a token at all.
locals {
  environments = {
    plan       = "plan"
    production = "production"
  }

  github_subject = {
    for key, name in local.environments :
    key => "repo:${data.github_repository.infrastructure.full_name}:environment:${name}"
  }
}

resource "github_repository_environment" "plan" {
  repository  = data.github_repository.infrastructure.name
  environment = local.environments.plan
}

resource "github_repository_environment" "production" {
  repository  = data.github_repository.infrastructure.name
  environment = local.environments.production

  deployment_branch_policy {
    protected_branches     = false
    custom_branch_policies = true
  }
}

resource "github_repository_environment_deployment_policy" "production_main" {
  repository     = data.github_repository.infrastructure.name
  environment    = github_repository_environment.production.environment
  branch_pattern = "main"
}

data "aws_iam_policy_document" "github_trust" {
  for_each = local.github_subject

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github_actions.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # The audience is the same for every repository on GitHub, so the subject is
    # what pins the role to this repository and environment.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [each.value]
    }
  }
}

# Applies from main. The name and path are unchanged from the HCP Terraform
# era, so the root module's policy references and IAM path scoping still hold.
resource "aws_iam_role" "terraform" {
  name               = "terraform"
  path               = "/managed/"
  assume_role_policy = data.aws_iam_policy_document.github_trust["production"].json
}

# Plans pull requests and checks for drift. See policy.tf for what it can read.
resource "aws_iam_role" "terraform_plan" {
  name               = "terraform-plan"
  path               = "/managed/"
  assume_role_policy = data.aws_iam_policy_document.github_trust["plan"].json
}

resource "github_actions_environment_variable" "aws_role_arn" {
  for_each = {
    plan       = aws_iam_role.terraform_plan.arn
    production = aws_iam_role.terraform.arn
  }

  repository    = data.github_repository.infrastructure.name
  environment   = local.environments[each.key]
  variable_name = "AWS_ROLE_ARN"
  value         = each.value

  depends_on = [
    github_repository_environment.plan,
    github_repository_environment.production,
  ]
}
