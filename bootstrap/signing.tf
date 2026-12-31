# The Developer ID certificate that signs macOS releases, stored once for every
# repository below. Each repository's `release` environment assumes the role
# through GitHub OIDC and reads the secret, so none of them holds a copy.
#
# Terraform creates the secret empty. README.md has the commands that load the
# certificate, which keeps the key out of state, plans, and runs.
#
# This lives here to keep the key away from root runs. Both run roles can read
# secrets under `terraform/`, and an apply can rewrite roles under `/managed/`,
# so the names below sit outside both. An apply could still mint itself a role
# that reads the key: see the header of policy.tf.

locals {
  # Repositories that sign with the certificate. A repository's `release`
  # environment must admit only `v*` tags before it is listed: any run in that
  # environment can read the key.
  signing_repositories = toset(["sqlite-mcp", "tailgate"])
}

data "github_repository" "signing" {
  for_each = local.signing_repositories

  name = each.key
}

data "github_user" "owner" {
  username = split("/", data.github_repository.infrastructure.full_name)[0]
}

resource "aws_secretsmanager_secret" "signing" {
  name        = "signing/developer-id"
  description = "Developer ID Application certificate and key that sign macOS releases"
}

data "aws_iam_policy_document" "signing_trust" {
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

    # Repositories created after July 15, 2026 send immutable subjects, which
    # carry the owner's and the repository's numeric ids.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values = [
        for repository in data.github_repository.signing :
        "repo:${data.github_user.owner.login}@${data.github_user.owner.id}/${repository.name}@${repository.repo_id}:environment:release"
      ]
    }
  }
}

# One role for every repository: they all read the same secret, so a role each
# would separate nothing. CloudTrail records the subject that assumed it.
resource "aws_iam_role" "signing" {
  name               = "macos-signing"
  path               = "/signing/"
  assume_role_policy = data.aws_iam_policy_document.signing_trust.json
}

data "aws_iam_policy_document" "signing" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.signing.arn]
  }
}

resource "aws_iam_role_policy" "signing" {
  name   = "signing"
  role   = aws_iam_role.signing.name
  policy = data.aws_iam_policy_document.signing.json
}

resource "github_actions_environment_variable" "signing_aws_role_arn" {
  for_each = local.signing_repositories

  repository    = data.github_repository.signing[each.key].name
  environment   = "release"
  variable_name = "AWS_ROLE_ARN"
  value         = aws_iam_role.signing.arn
}
