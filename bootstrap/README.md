# Bootstrap

Everything that must exist before GitHub Actions can run the root module.

Root module runs authenticate to AWS and Tailscale with GitHub OIDC, which requires an identity provider, roles, and federated identities. Neither can be created by the run that needs them, so they live here instead. This root also owns the state bucket and the `plan` and `production` environments those runs execute in, and the `terraform-plan`, `terraform` and `actions-sandbox` environments in `bendrucker/claude` (`claude.tf`), whose roles the root module creates in the agents account.

## No secrets

State is committed to git, so nothing here may hold a secret. The environment variables managed here are role ARNs and Tailscale client IDs and audiences. Each environment's `CLOUDFLARE_API_TOKEN` secret stays under manual management for that reason.

## Credentials

This root runs locally rather than in GitHub Actions, so it needs its providers authenticated first.

AWS comes from IAM Identity Center, via `aws sso login`. The default profile is the read-only `View` permission set, so an apply needs `AWS_PROFILE=Administrator`. Under `View`, the plan succeeds and the apply fails with `AccessDenied`.

GitHub comes from the `gh` CLI's token, which needs admin on the repository to manage environments.

Tailscale comes from an API access token generated under Settings → Keys in the admin console, with a one-day expiry, exported as `TAILSCALE_API_KEY`.

## Commands

```sh
aws sso login
export AWS_PROFILE=Administrator
export GITHUB_TOKEN=$(gh auth token)
export TAILSCALE_API_KEY=...
terraform -chdir=bootstrap init
terraform -chdir=bootstrap plan
terraform -chdir=bootstrap apply
```

Run the apply in an interactive terminal. It waits for a typed `yes`.

Commit the updated `terraform.tfstate` after an apply.

### First apply of `claude.tf`

`actions-sandbox` already has a branch policy for `main`. Import it before the first apply, or the apply fails creating a duplicate:

```sh
id=$(gh api repos/bendrucker/claude/environments/actions-sandbox/deployment-branch-policies \
  --jq '.branch_policies[] | select(.name == "main") | .id')
terraform -chdir=bootstrap import \
  'github_repository_environment_deployment_policy.claude_main["actions-sandbox"]' \
  "claude:actions-sandbox:$id"
```
