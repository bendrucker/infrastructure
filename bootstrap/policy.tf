locals {
  account_id = "278105230435"
}

# The root module applies as this role. AWS's PowerUserAccess covers every
# service it might manage, so adding one needs no change here. That policy
# leaves out IAM and Organizations, and the statements below grant what the
# root module uses of each.
#
# The role is admin-equivalent to anyone who can execute code in a run:
#
#   - PowerUserAccess includes sso:* and identitystore:*. CreateUser plus
#     CreateAccountAssignment against the existing AdministratorAccess permission
#     set mints a new admin.
#   - ManagedRoles can create a role under /managed/ with a trust policy copied
#     from this one and an inline policy of its choosing, then assume it.
#   - PowerUserAccess includes sts:AssumeRole, and OrganizationAccountAccessRole
#     is administrator inside every member account. Member accounts isolate
#     workloads from each other and from this account, never from the control
#     plane that creates them.
#
# Pull requests plan under terraform-plan (below), so the first two are reachable
# only from main. The third is not: see terraform_plan. Closing them needs a
# permissions boundary on role creation.
data "aws_iam_policy_document" "terraform" {
  statement {
    sid = "Organizations"

    actions = [
      "organizations:Describe*",
      "organizations:List*",
    ]

    resources = ["*"]
  }

  # The root module creates member accounts for isolated workloads (agents.tf).
  # CloseAccount and LeaveOrganization are withheld: the control plane can
  # create accounts and can never destroy one.
  statement {
    sid = "OrganizationsAccounts"

    actions = [
      "organizations:CreateAccount",
      "organizations:MoveAccount",
      "organizations:TagResource",
    ]

    resources = ["*"]
  }

  # Service control policies are the guardrails on member accounts
  # (performance.tf). Policy ARNs are generated at creation, so these cannot be
  # scoped by resource. A run that can detach a guardrail could already assume
  # administrator in the account it guards, so its reach is unchanged.
  statement {
    sid = "OrganizationsPolicies"

    actions = [
      "organizations:AttachPolicy",
      "organizations:CreatePolicy",
      "organizations:DeletePolicy",
      "organizations:DetachPolicy",
      "organizations:EnablePolicyType",
      "organizations:UpdatePolicy",
    ]

    resources = ["*"]
  }

  # Creating account assignments from the organization's management account needs
  # IAM permissions on the roles Identity Center provisions, which PowerUserAccess
  # does not cover.
  # https://docs.aws.amazon.com/singlesignon/latest/userguide/iam-auth-access-using-id-policies.html
  statement {
    sid = "IdentityCenterProvisionedRoles"

    actions = [
      "iam:AttachRolePolicy",
      "iam:CreateRole",
      "iam:DeleteRole",
      "iam:DeleteRolePolicy",
      "iam:DetachRolePolicy",
      "iam:GetRole",
      "iam:ListAttachedRolePolicies",
      "iam:ListRolePolicies",
      "iam:PutRolePolicy",
      "iam:UpdateRole",
      "iam:UpdateRoleDescription",
    ]

    resources = ["arn:aws:iam::${local.account_id}:role/aws-reserved/sso.amazonaws.com/*"]
  }

  statement {
    sid       = "IdentityCenterSAMLProvider"
    actions   = ["iam:GetSAMLProvider"]
    resources = ["arn:aws:iam::${local.account_id}:saml-provider/AWSSSO_*_DO_NOT_DELETE"]
  }

  # ListRoles and ListPolicies have no resource-level support. Identity Center
  # assignment management requires both.
  statement {
    sid = "IdentityCenterListing"

    actions = [
      "iam:ListRoles",
      "iam:ListPolicies",
    ]

    resources = ["*"]
  }

  statement {
    sid = "ManagedRoles"

    # iam:*Role* already matches every role-policy action (ListRolePolicies,
    # PutRolePolicy, AttachRolePolicy) and PassRole, so listing those separately
    # would suggest a narrowing that removing them would not actually make.
    actions = ["iam:*Role*"]

    resources = ["arn:aws:iam::${local.account_id}:role/managed/*"]
  }

  # ManagedRoles matches this role's own ARN, so without this a run could attach
  # AdministratorAccess directly to the role it is already using. Nothing in the
  # root module touches this role, so denying it costs nothing. It closes the
  # laziest path to admin, not every path: see the header comment.
  statement {
    sid     = "DenySelfModification"
    effect  = "Deny"
    actions = ["iam:*"]

    resources = [
      aws_iam_role.terraform.arn,
      aws_iam_role.terraform_plan.arn,
      aws_iam_openid_connect_provider.github_actions.arn,
    ]
  }

  # The account-level switch behind the token bootstrap exchanges with Tailscale
  # (the root module's bootstrap.tf). Disable is withheld so a run can't cut off
  # bootstrap's Tailscale access.
  statement {
    sid = "OutboundWebIdentityFederation"

    actions = [
      "iam:EnableOutboundWebIdentityFederation",
      "iam:GetOutboundWebIdentityFederationInfo",
    ]

    resources = ["*"]
  }

  # Only the release environments in signing.tf read the signing certificate.
  statement {
    sid       = "DenySigningCertificate"
    effect    = "Deny"
    actions   = ["secretsmanager:*"]
    resources = [aws_secretsmanager_secret.signing.arn]
  }

  # Previous versions are the rollback path for a bad apply, so a run can't
  # delete them, stop keeping them, or expire them.
  statement {
    sid    = "DenyStateDestruction"
    effect = "Deny"

    actions = [
      "s3:DeleteBucket",
      "s3:DeleteObjectVersion",
      "s3:PutBucketVersioning",
      "s3:PutLifecycleConfiguration",
    ]

    resources = [
      aws_s3_bucket.state.arn,
      "${aws_s3_bucket.state.arn}/*",
    ]
  }
}

resource "aws_iam_role_policy_attachment" "terraform_power_user" {
  role       = aws_iam_role.terraform.name
  policy_arn = "arn:aws:iam::aws:policy/PowerUserAccess"
}

resource "aws_iam_role_policy" "terraform" {
  name   = "terraform"
  role   = aws_iam_role.terraform.name
  policy = data.aws_iam_policy_document.terraform.json
}

# AWS's ReadOnlyAccess covers the refresh of everything the root module manages,
# Identity Center included, so the plan role is not a second policy to keep in
# step with policy.tf.
resource "aws_iam_role_policy_attachment" "terraform_plan_read_only" {
  role       = aws_iam_role.terraform_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "terraform_plan" {
  # ReadOnlyAccess reads every object in the account, the document and photo
  # archives included. A plan reads state and nothing else from S3.
  statement {
    sid           = "DenyObjectsOutsideState"
    effect        = "Deny"
    actions       = ["s3:GetObject", "s3:GetObjectVersion"]
    not_resources = ["${aws_s3_bucket.state.arn}/infrastructure/*"]
  }

  # ReadOnlyAccess withholds secret values, and refreshing a secret version
  # reads one. These hold app-root tokens that this role can already read in
  # state.
  statement {
    sid       = "AppRootSecrets"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = ["arn:aws:secretsmanager:us-east-1:${local.account_id}:secret:terraform/*"]
  }

  # The member-account provider aliases assume this role to refresh. It is
  # administrator inside each member account, so a plan is read-only here and
  # not there. Read-only roles in member accounts would close that, and the root
  # module would have to create them.
  statement {
    sid       = "MemberAccountAccess"
    actions   = ["sts:AssumeRole"]
    resources = ["arn:aws:iam::*:role/OrganizationAccountAccessRole"]
  }
}

resource "aws_iam_role_policy" "terraform_plan" {
  name   = "terraform-plan"
  role   = aws_iam_role.terraform_plan.name
  policy = data.aws_iam_policy_document.terraform_plan.json
}
