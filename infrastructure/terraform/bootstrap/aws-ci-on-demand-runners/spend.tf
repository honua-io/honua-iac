resource "aws_budgets_budget" "runner" {
  count        = local.runner_count
  name         = "${var.name}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_filter {
    name   = "Service"
    values = ["CodeBuild"]
  }

  # Credits would otherwise hold the measured cost at zero and silence the alert.
  cost_types {
    include_credit = false
    include_refund = false
  }

  dynamic "notification" {
    for_each = [50, 100]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = [var.alert_email]
    }
  }
}

resource "aws_sns_topic" "alerts" {
  count = local.runner_count
  name  = "${var.name}-alerts"
  tags  = local.tags
}

resource "aws_sns_topic_subscription" "alerts" {
  count     = local.runner_count
  topic_arn = aws_sns_topic.alerts[0].arn
  protocol  = "email"
  endpoint  = var.alert_email
}

resource "aws_cloudwatch_metric_alarm" "daily_builds" {
  count               = local.runner_count
  alarm_name          = "${var.name}-daily-builds"
  alarm_description   = "More runners started in 24 hours than two full trunk runs need."
  namespace           = "AWS/CodeBuild"
  metric_name         = "Builds"
  dimensions          = { ProjectName = var.name }
  statistic           = "Sum"
  period              = 86400
  evaluation_periods  = 1
  threshold           = var.daily_build_alarm
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts[0].arn]
  tags                = local.tags
}
