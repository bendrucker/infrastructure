# Agent workloads get their own Organizations member account, so a
# bendrucker/claude run can hold real AWS credentials with no path to the
# management account's archives, Identity Center, or the roles in
# bootstrap/. This file is the control plane for that account: it creates
# the account and the roles and state bucket bendrucker/claude's terraform
# root runs with. The GitHub environments that hand those roles to its
# workflows live in bootstrap/claude.tf, since writing another repository's
# environments takes an admin token that no workflow holds. The resources
# inside the account belong to that repo's own terraform root.

# The organization predates Terraform, created when Identity Center was
# enabled. Adopting it makes account creation a resource reference instead
# of a hardcoded parent, and puts the feature set and service access list
# under review.
resource "aws_organizations_organization" "this" {
  feature_set = "ALL"

  # Enabling SCPs attaches the AWS-managed FullAWSAccess policy to every
  # account, so accounts without their own policy see no change.
  # performance.tf attaches the first one.
  enabled_policy_types = ["SERVICE_CONTROL_POLICY"]

  # Identity Center enabled its own service access when it was turned on.
  aws_service_access_principals = ["sso.amazonaws.com"]
}

import {
  to = aws_organizations_organization.this
  id = "o-a6xqikeo35"
}

resource "aws_organizations_account" "agents" {
  name  = "agents"
  email = "bvdrucker+aws-agents@gmail.com"

  # The administrator role Organizations provisions in the member account
  # for the management account to assume. The name is the service default,
  # and bootstrap's MemberAccountAccess grant names it.
  role_name = "OrganizationAccountAccessRole"

  # Removing the resource forgets the account rather than closing it.
  # Closing an account is a 90-day process that should never ride on a
  # destroy plan.
  close_on_deletion = false

  lifecycle {
    # The Organizations API never returns role_name, so a refresh would
    # otherwise report it removed and plan a replacement.
    ignore_changes = [role_name]
  }
}

# Nothing in the agents account serves public objects, so public access is
# blocked at the account rather than repeated per bucket. The run role
# cannot loosen this: s3:PutAccountPublicAccessBlock acts on the account,
# never on a bucket ARN, so the ben-drucker-agents-* grant does not reach
# it.
resource "aws_s3_account_public_access_block" "agents" {
  provider = aws.agents

  account_id = aws_organizations_account.agents.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "aws_iam_policy_document" "agents_terraform_trust" {
  for_each = local.claude_terraform_environments

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.agents_github_actions.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # bendrucker/claude is public, so each role trusts one deployment
    # environment rather than the repository. GitHub withholds tokens from
    # fork pull requests, and only main can deploy to the apply environment.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${data.github_repository.claude.full_name}:environment:${each.value}"]
    }
  }
}

resource "aws_iam_role" "agents_terraform" {
  provider = aws.agents

  name               = "terraform"
  path               = "/managed/"
  assume_role_policy = data.aws_iam_policy_document.agents_terraform_trust["apply"].json
}

# The claude root manages S3 buckets under one name prefix and nothing else:
# no IAM, no account-wide S3. Widening this is an edit to this file in this
# repo, never something a bendrucker/claude run can do to itself.
data "aws_iam_policy_document" "agents_terraform" {
  statement {
    sid     = "AgentBuckets"
    actions = ["s3:*"]

    resources = [
      "arn:aws:s3:::ben-drucker-agents-*",
      "arn:aws:s3:::ben-drucker-agents-*/*",
    ]
  }

  statement {
    sid       = "StateBucket"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.agents_terraform_state.arn]
  }

  statement {
    sid       = "StateObjects"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.agents_terraform_state.arn}/claude/*"]
  }
}

resource "aws_iam_role_policy" "agents_terraform" {
  provider = aws.agents

  name   = "terraform"
  role   = aws_iam_role.agents_terraform.name
  policy = data.aws_iam_policy_document.agents_terraform.json
}

locals {
  claude_terraform_environments = {
    plan  = "terraform-plan"
    apply = "terraform"
  }
}

# Plans pull requests and checks for drift in the claude root.
resource "aws_iam_role" "agents_terraform_plan" {
  provider = aws.agents

  name               = "terraform-plan"
  path               = "/managed/"
  assume_role_policy = data.aws_iam_policy_document.agents_terraform_trust["plan"].json
}

resource "aws_iam_role_policy_attachment" "agents_terraform_plan_read_only" {
  provider = aws.agents

  role       = aws_iam_role.agents_terraform_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# ReadOnlyAccess reads every object in the account, the eval corpus and
# session transcripts included. A plan reads its state and nothing else.
data "aws_iam_policy_document" "agents_terraform_plan" {
  statement {
    sid           = "DenyObjectsOutsideState"
    effect        = "Deny"
    actions       = ["s3:GetObject", "s3:GetObjectVersion"]
    not_resources = ["${aws_s3_bucket.agents_terraform_state.arn}/claude/*"]
  }
}

resource "aws_iam_role_policy" "agents_terraform_plan" {
  provider = aws.agents

  name   = "terraform-plan"
  role   = aws_iam_role.agents_terraform_plan.name
  policy = data.aws_iam_policy_document.agents_terraform_plan.json
}

# The claude root's state. The name sits outside the ben-drucker-agents-
# prefix on purpose: the claude root and the actions-sandbox runner both hold
# s3:* there, and neither should be able to rewrite this state or the bucket.
resource "aws_s3_bucket" "agents_terraform_state" {
  provider = aws.agents

  bucket = "ben-drucker-terraform-state-agents"
}

resource "aws_s3_bucket_versioning" "agents_terraform_state" {
  provider = aws.agents

  bucket = aws_s3_bucket.agents_terraform_state.id

  versioning_configuration {
    status = "Enabled"
  }
}

data "aws_iam_policy_document" "agents_terraform_state" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    resources = [
      aws_s3_bucket.agents_terraform_state.arn,
      "${aws_s3_bucket.agents_terraform_state.arn}/*",
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "agents_terraform_state" {
  provider = aws.agents

  bucket = aws_s3_bucket.agents_terraform_state.id
  policy = data.aws_iam_policy_document.agents_terraform_state.json
}

data "github_repository" "claude" {
  name = "claude"
}

# Claude Code cloud sessions sign S3 requests with an AWS SigV4 network
# secret, which takes only a static key pair, so this is a user, not a role.
locals {
  agents_eval_corpus_arn = "arn:aws:s3:::ben-drucker-agents-eval-corpus"
}

resource "aws_iam_user" "agents_cloud_sessions" {
  provider = aws.agents

  name = "claude-cloud-sessions"
  path = "/managed/"
}

data "aws_iam_policy_document" "agents_cloud_sessions" {
  statement {
    sid       = "ListEvalCorpus"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [local.agents_eval_corpus_arn]
  }

  statement {
    sid       = "ReadEvalCorpus"
    actions   = ["s3:GetObject"]
    resources = ["${local.agents_eval_corpus_arn}/*"]
  }

  # A session uploads its transcripts under sessions/ and uses tmp/ as scratch.
  # The scheduled friction runs persist their ledger between runs.
  statement {
    sid     = "WriteSessionsAndTmp"
    actions = ["s3:PutObject"]
    resources = [
      "${local.agents_eval_corpus_arn}/sessions/*",
      "${local.agents_eval_corpus_arn}/tmp/*",
      "${local.agents_eval_corpus_arn}/friction/ledger.jsonl",
    ]
  }

  # Sessions never write the lake index or the bench inputs.
  statement {
    sid     = "DenyWriteLakeAndBench"
    effect  = "Deny"
    actions = ["s3:PutObject"]
    resources = [
      "${local.agents_eval_corpus_arn}/sessions/index/*",
      "${local.agents_eval_corpus_arn}/session/bench/*",
    ]
  }

  statement {
    sid       = "DeleteEvalCorpusTmp"
    actions   = ["s3:DeleteObject"]
    resources = ["${local.agents_eval_corpus_arn}/tmp/*"]
  }
}

resource "aws_iam_user_policy" "agents_cloud_sessions" {
  provider = aws.agents

  name   = "eval-corpus"
  user   = aws_iam_user.agents_cloud_sessions.name
  policy = data.aws_iam_policy_document.agents_cloud_sessions.json
}

# IAM allows two keys per user, so a rotation adds the new key here, the
# Claude environment's network secret moves to it, and a later change drops
# the old one. The newest key is the one the secret below holds.
locals {
  agents_cloud_sessions_keys    = ["original", "2026-12-18"]
  agents_cloud_sessions_current = "2026-12-18"
}

resource "aws_iam_access_key" "agents_cloud_sessions" {
  provider = aws.agents
  for_each = toset(local.agents_cloud_sessions_keys)

  user = aws_iam_user.agents_cloud_sessions.name
}

moved {
  from = aws_iam_access_key.agents_cloud_sessions
  to   = aws_iam_access_key.agents_cloud_sessions["original"]
}

# Where the current key is read from to paste into the Claude environment's
# AWS SigV4 network secret, in the agents account's Secrets Manager console.
resource "aws_secretsmanager_secret" "agents_cloud_sessions" {
  provider = aws.agents

  name        = "claude/cloud-sessions-key"
  description = "Access key for the Claude Code cloud environment's AWS SigV4 network secret"
}

resource "aws_secretsmanager_secret_version" "agents_cloud_sessions" {
  provider = aws.agents

  secret_id = aws_secretsmanager_secret.agents_cloud_sessions.id
  secret_string = jsonencode({
    access_key_id     = aws_iam_access_key.agents_cloud_sessions[local.agents_cloud_sessions_current].id
    secret_access_key = aws_iam_access_key.agents_cloud_sessions[local.agents_cloud_sessions_current].secret
  })
}

# Cloud sessions read the session lake straight from S3 through the key above,
# so a runaway query costs GETs and internet egress rather than local CPU. The
# lake query client refuses a read over its byte budget before it runs; this
# budget catches whatever gets past that, hours late, since AWS refreshes
# budget data only a few times a day. A month of normal use costs well under
# a dollar.
resource "aws_budgets_budget" "agents_s3" {
  provider = aws.agents

  name         = "agents-s3-monthly"
  budget_type  = "COST"
  limit_amount = "10"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_filter {
    name   = "Service"
    values = ["Amazon Simple Storage Service"]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 20
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = ["bvdrucker@gmail.com"]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = ["bvdrucker@gmail.com"]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = ["bvdrucker@gmail.com"]
  }
}

# Jobs on the bendrucker/actions-sandbox runner take AWS credentials by GitHub
# OIDC. bendrucker/claude is public, so the trust names a deployment
# environment rather than the repository. The environment admits only
# main, so a workflow from a fork pull request never gets a token this role
# accepts. bootstrap/claude.tf manages the environment.
locals {
  claude_actions_sandbox_environment = "actions-sandbox"
}

resource "aws_iam_openid_connect_provider" "agents_github_actions" {
  provider = aws.agents

  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "agents_actions_sandbox_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.agents_github_actions.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${data.github_repository.claude.full_name}:environment:${local.claude_actions_sandbox_environment}"]
    }
  }
}

resource "aws_iam_role" "agents_actions_sandbox" {
  provider = aws.agents

  name               = "actions-sandbox"
  path               = "/managed/"
  assume_role_policy = data.aws_iam_policy_document.agents_actions_sandbox_trust.json
}

# Read and write on every bucket in the account, so the runner can take
# varied jobs, and no other service. Every bucket here carries the
# ben-drucker-agents- prefix, since the workspace role can create no other.
# Delete is included for jobs that expire their own data, like DuckLake
# cleanup and compaction.
data "aws_iam_policy_document" "agents_actions_sandbox" {
  statement {
    sid       = "ListBuckets"
    actions   = ["s3:ListAllMyBuckets"]
    resources = ["*"]
  }

  statement {
    sid       = "AgentBuckets"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = ["arn:aws:s3:::ben-drucker-agents-*"]
  }

  statement {
    sid = "AgentObjects"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
      "s3:AbortMultipartUpload",
    ]
    resources = ["arn:aws:s3:::ben-drucker-agents-*/*"]
  }
}

resource "aws_iam_role_policy" "agents_actions_sandbox" {
  provider = aws.agents

  name   = "s3"
  role   = aws_iam_role.agents_actions_sandbox.name
  policy = data.aws_iam_policy_document.agents_actions_sandbox.json
}
