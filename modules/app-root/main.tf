# An app repository's terraform/ root runs in GitHub Actions under two roles:
# terraform-plan for pull requests and drift checks, terraform for applies from
# main. Each trusts exactly one GitHub environment, which bootstrap creates in
# the app repository. Both read the root's Cloudflare token from Secrets
# Manager, so replacing the token here is the whole rotation.

locals {
  roles = {
    plan  = { name = "${var.name}-terraform-plan", environment = "terraform-plan" }
    apply = { name = "${var.name}-terraform", environment = "terraform" }
  }

  state_bucket_arn = "arn:aws:s3:::${var.state_bucket}"
}

resource "aws_secretsmanager_secret" "cloudflare_api_token" {
  name        = "terraform/${var.name}/cloudflare-api-token"
  description = "Cloudflare API token for ${var.repository}'s terraform/ root"
}

resource "aws_secretsmanager_secret_version" "cloudflare_api_token" {
  secret_id     = aws_secretsmanager_secret.cloudflare_api_token.id
  secret_string = var.cloudflare_api_token
}

data "aws_iam_policy_document" "trust" {
  for_each = local.roles

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [var.github_actions_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${coalesce(var.oidc_subject_prefix, "repo:${var.repository}")}:environment:${each.value.environment}"]
    }
  }
}

resource "aws_iam_role" "this" {
  for_each = local.roles

  name               = each.value.name
  path               = "/managed/"
  assume_role_policy = data.aws_iam_policy_document.trust[each.key].json
}

data "aws_iam_policy_document" "this" {
  for_each = local.roles

  statement {
    sid       = "CloudflareToken"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.cloudflare_api_token.arn]
  }

  statement {
    sid       = "StateBucket"
    actions   = ["s3:ListBucket"]
    resources = [local.state_bucket_arn]
  }

  # Plans skip the lock, so only applies write. The lockfile sits beside the
  # state object, and the delete releases it.
  statement {
    sid       = "StateObjects"
    actions   = each.key == "apply" ? ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"] : ["s3:GetObject"]
    resources = ["${local.state_bucket_arn}/${var.name}/*"]
  }
}

resource "aws_iam_role_policy" "this" {
  for_each = local.roles

  name   = "terraform"
  role   = aws_iam_role.this[each.key].name
  policy = data.aws_iam_policy_document.this[each.key].json
}
