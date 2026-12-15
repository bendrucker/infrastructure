terraform {
  # bootstrap/state.tf creates the bucket. The lockfile is a conditional put
  # beside the state object.
  backend "s3" {
    bucket       = "ben-drucker-terraform-state"
    key          = "infrastructure/terraform.tfstate"
    region       = "us-east-1"
    use_lockfile = true
  }
}
