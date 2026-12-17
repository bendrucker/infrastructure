# This root runs locally under IAM Identity Center credentials (`aws sso login`),
# not in GitHub Actions, so there is nothing here for OIDC to authenticate against.
provider "aws" {
  region = "us-east-1"
}

# The root module creates the identity this provider authenticates as, since a
# provider can't create its own credential. Its client ID and audience come from
# the secret the root module writes, and AWS signs a token for the Identity
# Center session. Ephemeral values never reach state.
ephemeral "aws_secretsmanager_secret_version" "tailscale" {
  secret_id = "terraform/bootstrap/tailscale"
}

locals {
  tailscale_identity = jsondecode(ephemeral.aws_secretsmanager_secret_version.tailscale.secret_string)
}

ephemeral "aws_sts_web_identity_token" "tailscale" {
  audience          = [local.tailscale_identity.audience]
  signing_algorithm = "RS256"
}

provider "tailscale" {
  tailnet         = "tailaa2f5e.ts.net"
  oauth_client_id = local.tailscale_identity.client_id
  identity_token  = ephemeral.aws_sts_web_identity_token.tailscale.web_identity_token
}

# Credentials come from GITHUB_TOKEN, exported from `gh auth token`.
provider "github" {
  owner = "bendrucker"
}
