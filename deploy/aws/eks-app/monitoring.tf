data "aws_lb" "application" {
  name = var.alb_name
}

data "aws_lb_target_group" "application" {
  name = var.alb_target_group_name
}

data "aws_instances" "application_workers" {
  instance_state_names = ["running"]

  filter {
    name   = "tag:eks:nodegroup-name"
    values = [aws_eks_node_group.app.node_group_name]
  }
}

resource "aws_sns_topic" "observability" {
  name = "${var.project_name}-observability-alerts"
  tags = { Project = var.project_name }
}

resource "aws_sns_topic_subscription" "observability_email" {
  count     = var.alert_email == null ? 0 : 1
  topic_arn = aws_sns_topic.observability.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  alarm_name          = "${var.project_name}-alb-5xx-per-minute"
  alarm_description   = "ALB 5xx responses exceed the personal variant threshold of 10 per minute."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_Target_5XX_Count"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 10
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.observability.arn]
  ok_actions          = [aws_sns_topic.observability.arn]
  dimensions = {
    LoadBalancer = data.aws_lb.application.arn_suffix
    TargetGroup  = data.aws_lb_target_group.application.arn_suffix
  }
}

resource "aws_cloudwatch_metric_alarm" "unhealthy_targets" {
  alarm_name          = "${var.project_name}-alb-unhealthy-targets"
  alarm_description   = "One or more application Pod targets are unhealthy."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.observability.arn]
  ok_actions          = [aws_sns_topic.observability.arn]
  dimensions = {
    LoadBalancer = data.aws_lb.application.arn_suffix
    TargetGroup  = data.aws_lb_target_group.application.arn_suffix
  }
}

resource "aws_cloudwatch_metric_alarm" "alb_p95_latency" {
  alarm_name          = "${var.project_name}-alb-p95-latency"
  alarm_description   = "ALB target response-time p95 exceeds one second."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  extended_statistic  = "p95"
  period              = 60
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  threshold           = 1
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.observability.arn]
  ok_actions          = [aws_sns_topic.observability.arn]
  dimensions = {
    LoadBalancer = data.aws_lb.application.arn_suffix
    TargetGroup  = data.aws_lb_target_group.application.arn_suffix
  }
}

resource "aws_cloudwatch_metric_alarm" "worker_cpu" {
  for_each = toset(data.aws_instances.application_workers.ids)

  alarm_name          = "${var.project_name}-${replace(each.value, "-", "")}-cpu-over-80"
  alarm_description   = "Application worker average CPU exceeds the personal variant threshold of 80%."
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.observability.arn]
  ok_actions          = [aws_sns_topic.observability.arn]
  dimensions          = { InstanceId = each.value }
}

resource "aws_cloudwatch_dashboard" "application" {
  dashboard_name = "${var.project_name}-application"
  dashboard_body = jsonencode({
    widgets = [
      {
        type = "metric", x = 0, y = 0, width = 12, height = 6,
        properties = {
          title  = "ALB requests and 5xx"
          region = var.aws_region
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", data.aws_lb.application.arn_suffix, { stat = "Sum", yAxis = "left" }],
            ["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "LoadBalancer", data.aws_lb.application.arn_suffix, "TargetGroup", data.aws_lb_target_group.application.arn_suffix, { stat = "Sum", yAxis = "right" }],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 0, width = 12, height = 6,
        properties = {
          title  = "ALB target p95 latency and healthy targets"
          region = var.aws_region
          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", data.aws_lb.application.arn_suffix, "TargetGroup", data.aws_lb_target_group.application.arn_suffix, { stat = "p95" }],
            [".", "HealthyHostCount", ".", ".", ".", ".", { stat = "Average", yAxis = "right" }],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 24, height = 6,
        properties = {
          title   = "Application worker CPU"
          region  = var.aws_region
          metrics = [for instance_id in data.aws_instances.application_workers.ids : ["AWS/EC2", "CPUUtilization", "InstanceId", instance_id, { stat = "Average" }]]
        }
      }
    ]
  })
}
