# ---------------------------------------------------------------------------
# Cost guardrail: a $20 monthly budget on this project's tag, alerting at 80%.
#
# An alert, not a cap - AWS Budgets cannot stop spending, it can only tell you
# about it. The real cost control is running the teardown at the end of every
# session.
# ---------------------------------------------------------------------------

resource "aws_budgets_budget" "bedrock" {
  # AWS Budgets is a global billing API that the emulator does not cover, so the
  # resource is excluded from the rehearsal entirely.
  count = var.use_emulator ? 0 : 1

  name         = "bedrock-budget"
  budget_type  = "COST"
  limit_amount = "20"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  # Filtered to this project's tag so the alert tracks Project Bedrock rather
  # than everything in the account.
  #
  # The filter value has to be the literal string "Project$barakat-2026-capstone".
  # It is built with format() rather than written inline because "$" followed by
  # "{" starts interpolation in Terraform: "Project$${var.project_tag}" renders
  # as the literal text Project${var.project_tag}, which silently produces a
  # filter that matches nothing.
  cost_filter {
    name   = "TagKeyValue"
    values = [format("Project$%s", var.project_tag)]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_notification_email]
  }
}
