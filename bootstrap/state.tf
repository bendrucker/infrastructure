# State for the root module, and for app roots as they move off HCP Terraform,
# each under its own key prefix. Terraform locks with a lockfile object written
# by a conditional put (use_lockfile), so there is no DynamoDB table.
#
# The state holds secrets in plaintext: minted Cloudflare tokens and an IAM
# access key. S3 encrypts at rest, which protects against nothing that can read
# the bucket, so who can read it is what matters. Only the two run roles and
# administrators can, through their identity policies.
resource "aws_s3_bucket" "state" {
  bucket = "ben-drucker-terraform-state"
}

# Every write keeps the previous version, which is the rollback path for a bad
# apply or a corrupted push.
resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket = aws_s3_bucket.state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "aws_iam_policy_document" "state_bucket" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    resources = [
      aws_s3_bucket.state.arn,
      "${aws_s3_bucket.state.arn}/*",
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id
  policy = data.aws_iam_policy_document.state_bucket.json
}
