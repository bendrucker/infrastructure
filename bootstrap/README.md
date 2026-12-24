# Bootstrap

Everything that must exist before GitHub Actions can run the root module.

Root module runs authenticate to AWS and Tailscale with GitHub OIDC, which requires an identity provider, roles, and federated identities. Neither can be created by the run that needs them, so they live here instead. This root also owns the state bucket and the `plan` and `production` environments those runs execute in, and the `terraform-plan`, `terraform` and `actions-sandbox` environments in `bendrucker/claude` (`claude.tf`), whose roles the root module creates in the agents account.

## No secrets

State is committed to git, so nothing here may hold a secret. The environment variables managed here are role ARNs and Tailscale client IDs and audiences. Each environment's `CLOUDFLARE_API_TOKEN` secret stays under manual management for that reason.

## Credentials

This root runs locally rather than in GitHub Actions, so it needs its providers authenticated first.

AWS comes from IAM Identity Center, via `aws sso login`. The default profile is the read-only `View` permission set, so an apply needs `AWS_PROFILE=Administrator`. Under `View`, the plan succeeds and the apply fails with `AccessDenied`.

GitHub comes from the `gh` CLI's token, which needs admin on the repository to manage environments.

Tailscale comes from AWS. The root module enables outbound identity federation in the management account and creates `tailscale_federated_identity.bootstrap`, trusting tokens STS signs for the Identity Center `AdministratorAccess` role. Each run reads that identity's client ID and audience from the Secrets Manager secret `terraform/bootstrap/tailscale`, which the root module writes, through an ephemeral `aws_secretsmanager_secret_version`. An ephemeral `aws_sts_web_identity_token` mints the token the `tailscale` provider exchanges. None of it reaches state.

## Commands

```sh
aws sso login
export AWS_PROFILE=Administrator
export GITHUB_TOKEN=$(gh auth token)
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

## Signing Certificate

`signing.tf` creates the Secrets Manager secret `signing/developer-id` empty, with a role that the `release` environments of the repositories it lists can assume. The certificate is loaded by hand, so it never passes through Terraform.

After the first apply, and after each renewal, export the Developer ID Application certificate and its private key from Keychain Access as `~/Downloads/developer-id.p12`, with a generated password. Then, in zsh:

```sh
aws sso login --profile Administrator
read -rs "P12_PASSWORD?Password: " && export P12_PASSWORD
```

```sh
p12=~/Downloads/developer-id.p12
/usr/bin/openssl pkcs12 -in "$p12" -passin env:P12_PASSWORD -nokeys -clcerts \
  | /usr/bin/openssl x509 -noout -fingerprint -sha1
base64 -i "$p12" \
  | jq -cR '{p12_base64: ., p12_password: env.P12_PASSWORD}' \
  | aws secretsmanager put-secret-value --profile Administrator --region us-east-1 \
      --secret-id signing/developer-id --secret-string file:///dev/stdin
```

The first command proves the password and prints the certificate's SHA-1, which each repository pins as `SIGNING_CERT_SHA1`. The second prints the new version's ID and no secret. Once it does, delete the export:

```sh
rm -f "$p12" && unset P12_PASSWORD
```

To let another repository sign, limit its `release` environment to `v*` tags, add it to `signing_repositories`, and apply.

## Tailscale Identity

The root module owns the identity because this root's provider authenticates as it. If it is lost, a root run recreates it and the secret. The root module's own identity lives here, so recovering both at once needs an API access token from the admin console, exported as `TAILSCALE_API_KEY` with the `tailscale` provider's `oauth_client_id` and `identity_token` removed for that run.
