# Every cloudflare_account_token this root mints is replaced when this input
# changes, so rotating them all is a one-line change. Consumers read the new
# values from Secrets Manager: app roots and CI on their next run, activity-hub's
# worker on its next deploy.
resource "terraform_data" "cloudflare_token_rotation" {
  input = "2026-12-18.1"
}
