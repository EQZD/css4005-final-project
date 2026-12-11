# Account-level budget for the personal variant cap. The project should use a
# dedicated coursework account so unrelated spending does not distort it.
resource "aws_sns_topic" "project_budget" {
  name = "${var.project_name}-budget-alerts"

  tags = {
    Name    = "${var.project_name}-budget-alerts"
    Project = var.project_name
  }
}

resource "aws_sns_topic_subscription" "project_budget_email" {
  count     = var.budget_alert_email == null ? 0 : 1
  topic_arn = aws_sns_topic.project_budget.arn
  protocol  = "email"
  endpoint  = var.budget_alert_email
}

resource "aws_budgets_budget" "project_monthly" {
  name         = "${var.project_name}-monthly-cap"
  budget_type  = "COST"
  limit_amount = "15"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator       = "GREATER_THAN"
    threshold                 = 50
    threshold_type            = "PERCENTAGE"
    notification_type         = "ACTUAL"
    subscriber_sns_topic_arns = [aws_sns_topic.project_budget.arn]
  }

  notification {
    comparison_operator       = "GREATER_THAN"
    threshold                 = 80
    threshold_type            = "PERCENTAGE"
    notification_type         = "ACTUAL"
    subscriber_sns_topic_arns = [aws_sns_topic.project_budget.arn]
  }

  notification {
    comparison_operator       = "GREATER_THAN"
    threshold                 = 100
    threshold_type            = "PERCENTAGE"
    notification_type         = "ACTUAL"
    subscriber_sns_topic_arns = [aws_sns_topic.project_budget.arn]
  }
}
