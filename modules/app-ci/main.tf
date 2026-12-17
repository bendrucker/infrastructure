# What an app repository's CI deploys with: one JSON secret of the credentials
# its workflows need, readable by a role its workflows assume through GitHub
# OIDC. Replacing a credential here reaches CI on its next run, with nothing
# copied into GitHub.

resource "aws_secretsmanager_secret" "this" {
  name        = "terraform/${var.name}/ci"
  description = "Credentials ${var.name}'s CI deploys with"
}

resource "aws_secretsmanager_secret_version" "this" {
  secret_id     = aws_secretsmanager_secret.this.id
  secret_string = jsonencode(var.values)
}

data "aws_iam_policy_document" "trust" {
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
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = var.subjects
    }
  }
}

resource "aws_iam_role" "this" {
  name               = "${var.name}-ci"
  path               = "/managed/"
  assume_role_policy = data.aws_iam_policy_document.trust.json
}

data "aws_iam_policy_document" "this" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.this.arn]
  }
}

resource "aws_iam_role_policy" "this" {
  name   = "ci"
  role   = aws_iam_role.this.name
  policy = data.aws_iam_policy_document.this.json
}
