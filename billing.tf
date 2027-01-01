# AWS bills every member account to this one, and a budget here with no filter
# covers them all. It mails once in a month, when actual spend passes the limit.
resource "aws_budgets_budget" "organization" {
  name         = "organization-monthly"
  budget_type  = "COST"
  time_unit    = "MONTHLY"
  limit_amount = "10"
  limit_unit   = "USD"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = ["bvdrucker@gmail.com"]
  }
}
