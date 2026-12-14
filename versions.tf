terraform {
  required_providers {
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.0"
    }

    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }

    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5"
    }

    github = {
      source  = "integrations/github"
      version = "~> 6.0"
    }

    # random_password.hub_admin is the last resource of this provider, and
    # activity-hub.tf is dropping it from state. The declaration stays until
    # that apply lands, because Terraform reads a provider's schema to decode
    # the instance it is forgetting.
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }

    tailscale = {
      source  = "tailscale/tailscale"
      version = "~> 0.29"
    }
  }

  # The S3 backend's use_lockfile is 1.11. mise.toml pins the version runs use.
  required_version = ">= 1.11"
}
