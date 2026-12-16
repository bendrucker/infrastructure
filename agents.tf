# Agent workloads get their own Organizations member account, so a
# bendrucker/claude run can hold real AWS credentials with no path to the
# management account's archives, Identity Center, or the roles in
# bootstrap/. This file is the control plane for that account: it creates
# the account, the roles and state bucket bendrucker/claude's terraform root
# runs with, and the GitHub environments that hand those to its workflows. The
# resources inside the account belong to that repo's own terraform root.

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

# The environments the claude root's workflow runs in, written into that repo
# through the GitHub App this root's runs authenticate as.
resource "github_repository_environment" "claude_terraform" {
  for_each = local.claude_terraform_environments

  repository  = data.github_repository.claude.name
  environment = each.value

  dynamic "deployment_branch_policy" {
    for_each = each.key == "apply" ? [true] : []

    content {
      protected_branches     = false
      custom_branch_policies = true
    }
  }
}

resource "github_repository_environment_deployment_policy" "claude_terraform_main" {
  repository     = data.github_repository.claude.name
  environment    = github_repository_environment.claude_terraform["apply"].environment
  branch_pattern = data.github_repository.claude.default_branch
}

resource "github_actions_environment_variable" "claude_terraform_role" {
  for_each = {
    plan  = aws_iam_role.agents_terraform_plan.arn
    apply = aws_iam_role.agents_terraform.arn
  }

  repository    = data.github_repository.claude.name
  environment   = github_repository_environment.claude_terraform[each.key].environment
  variable_name = "AWS_ROLE_ARN"
  value         = each.value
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
    sid       = "ReadWriteEvalCorpus"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = ["${local.agents_eval_corpus_arn}/*"]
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

resource "aws_iam_access_key" "agents_cloud_sessions" {
  provider = aws.agents

  user = aws_iam_user.agents_cloud_sessions.name
}

output "agents_cloud_sessions_access_key_id" {
  description = "Access key id for the Claude Code cloud environment's AWS SigV4 network secret"
  value       = aws_iam_access_key.agents_cloud_sessions.id
}

output "agents_cloud_sessions_secret_access_key" {
  description = "Secret access key for the Claude Code cloud environment's AWS SigV4 network secret"
  value       = aws_iam_access_key.agents_cloud_sessions.secret
  sensitive   = true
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
# environment rather than the repository. The environment, below, admits only
# main, so a workflow from a fork pull request never gets a token this role
# accepts.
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

resource "github_repository_environment" "claude_actions_sandbox" {
  repository  = data.github_repository.claude.name
  environment = local.claude_actions_sandbox_environment

  deployment_branch_policy {
    protected_branches     = false
    custom_branch_policies = true
  }
}

import {
  to = github_repository_environment.claude_actions_sandbox
  id = "claude:actions-sandbox"
}

resource "github_repository_environment_deployment_policy" "claude_actions_sandbox_main" {
  repository     = data.github_repository.claude.name
  environment    = github_repository_environment.claude_actions_sandbox.environment
  branch_pattern = data.github_repository.claude.default_branch
}

resource "github_actions_environment_variable" "claude_actions_sandbox_role" {
  repository    = data.github_repository.claude.name
  environment   = github_repository_environment.claude_actions_sandbox.environment
  variable_name = "AWS_ROLE_ARN"
  value         = aws_iam_role.agents_actions_sandbox.arn
}

import {
  to = github_actions_environment_variable.claude_actions_sandbox_role
  id = "claude:actions-sandbox:AWS_ROLE_ARN"
}
