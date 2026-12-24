# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

Personal infrastructure managed by Terraform, run in GitHub Actions with state in S3.

## Commands

- `terraform init -backend=false` — initialize locally without backend credentials
- `terraform fmt` — format all `.tf` files (CI auto-commits formatting fixes on PRs)
- `terraform validate` — validate configuration after init

Plans and applies for the root module run in GitHub Actions (`.github/workflows/infrastructure.yml`, calling `terraform-run.yml`). State lives in S3 (`ben-drucker-terraform-state`, key `infrastructure/terraform.tfstate`) with a lockfile lock. `mise.toml` pins the Terraform version runs use. `bootstrap` applies locally, per `bootstrap/README.md`.

## Architecture

Two independent Terraform root modules:

- **Root (`/`)** — primary infrastructure: Cloudflare DNS for `bendrucker.me`, S3 archive buckets (documents, photos) via the `archive` module, IAM Identity Center, GitHub Actions OIDC. It is also the control plane for app repos that manage their own infrastructure: it keeps only what an app root cannot create for itself, such as IAM roles, OIDC trust, state buckets, and minted Cloudflare tokens. The GitHub environments and variables that hand those to an app repo's workflows live in `/bootstrap`, which applies locally with an admin token. Everything else in an app repo lives in that repo's own `terraform/` root. It also manages AWS Organizations member accounts (`agents.tf`, `performance.tf`) and the per-account OIDC roles app workspaces run as. Lambda source lives under `functions/`, zipped at plan time by the `archive` provider. Providers: AWS (`us-east-1`), Cloudflare, `tailscale`, `github`, `archive`. Authenticates to AWS and Tailscale with GitHub OIDC, with no static key.
- **`/bootstrap`** — what must exist before a root module run can start: the state bucket, the GitHub OIDC provider, the `terraform` (apply) and `terraform-plan` roles, the Tailscale federated identities, the `plan` and `production` GitHub environments whose variables name them, the environments `bendrucker/claude`'s workflows run in, the `terraform-plan` and `terraform` environments app repos' `terraform/` roots run in (`apps.tf`), and the secret and role app repos sign macOS releases with (`signing.tf`). Runs locally under `aws sso login` with state committed to git, so it holds no secrets. Providers: AWS, `tailscale`, `github`.

Dependabot manages weekly provider version bumps for both roots and GitHub Actions.

## Modules

- `modules/archive` — S3 bucket with a lifecycle rule that transitions objects under the `Archive/` prefix to Glacier after 1 day. Parameterized by `name`.
- `modules/app-root` — what an app repo's `terraform/` root runs as: `<name>-terraform-plan` and `<name>-terraform` roles trusting that repo's `terraform-plan` and `terraform` environments, state under `<name>/` in the state bucket, and its Cloudflare token in the Secrets Manager secret `terraform/<name>/cloudflare-api-token`. `bootstrap/apps.tf` creates the environments.
- `modules/app-ci` — what an app repo's CI deploys with: a `<name>-ci` role trusting the OIDC subjects given, and one JSON Secrets Manager secret `terraform/<name>/ci` of the credentials its workflows read.

## CI

GitHub Actions on pull requests (`terraform.yml`):
- `tflint --recursive`, with the root `.tflint.hcl` applied to every root and module
- `terraform fmt -recursive` with auto-commit if formatting changes are needed

`mise.toml` pins both tools. The `terraform-check.sh` Stop hook validates locally, scoped to the directories containing `.tf`/`.tfvars` files the session edited.

`infrastructure.yml` plans every PR in the `plan` environment under the read-only `terraform-plan` role, applies on push to `main` in the `production` environment, and runs a daily drift plan. Drift keeps one open `drift` issue per root, whose description the next run rewrites, and a clean plan closes it. Plans skip the state lock. A PR that Dependabot or Renovate opened gets no plan: its `plan / terraform` check runs `terraform validate` with no environment, role, or token, and `dependabot-auto-merge.yml` merges a bump once that passes. The drift plan reports any change a bump makes. Watch runs with `gh api repos/bendrucker/infrastructure/actions/runs`.

`CLOUDFLARE_API_TOKEN` is a secret on each environment. An app root's environments set `CLOUDFLARE_API_TOKEN_SECRET` instead, and the run reads the token from Secrets Manager, so rotating one is a replace in this root. Runs authenticate the `github` provider with the workflow's own token, so the root module only reads GitHub. `terraform-run.yml` is reusable: app repos call it with their own `plan-environment` and `apply-environment`.

## Conventions

- Provider version constraints use pessimistic operator (`~>`) in `versions.tf`
- Backend configuration lives in `terraform.tf` (root only; `bootstrap` has no backend)
- Provider configuration lives in `providers.tf`
- Look up app repos with `data "github_repository"` rather than literal `owner/name` strings
- Resources are grouped by domain into top-level `.tf` files (`dns.tf`, `documents.tf`, `photography.tf`)
- `import` blocks are colocated with the resources they import
