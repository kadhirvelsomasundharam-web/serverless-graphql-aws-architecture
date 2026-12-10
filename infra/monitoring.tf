resource "aws_sns_topic" "alerts" {
  name = "${local.name_prefix}-ops-alerts"
}

resource "aws_sns_topic_subscription" "alerts_email" {
  count     = var.alert_email != "" ? 1 : 0
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# CloudWatch Log Groups
resource "aws_cloudwatch_log_group" "ecs_fargate" {
  name              = "/aws/ecs/${local.name_prefix}-graphql-fargate"
  retention_in_days = 14
}

resource "aws_cloudwatch_log_group" "lambda_query" {
  name              = "/aws/lambda/graphql-query-handler-${var.environment}"
  retention_in_days = 14
}

resource "aws_cloudwatch_log_group" "lambda_mutation" {
  name              = "/aws/lambda/graphql-mutation-handler-${var.environment}"
  retention_in_days = 14
}

resource "aws_cloudwatch_log_group" "lambda_notifier" {
  name              = "/aws/lambda/graphql-subscription-notifier-${var.environment}"
  retention_in_days = 14
}

# Custom Metric Filter for structured JSON error logs from ECS Fargate
resource "aws_cloudwatch_log_metric_filter" "fargate_errors" {
  name           = "${local.name_prefix}-graphql-error-logs"
  pattern        = "{ $.level = \"error\" }"
  log_group_name = aws_cloudwatch_log_group.ecs_fargate.name

  metric_transformation {
    name          = "GraphQLServerErrors"
    namespace     = "${local.name_prefix}/Application"
    value         = "1"
    default_value = "0"
  }
}

resource "aws_cloudwatch_metric_alarm" "fargate_app_errors" {
  alarm_name          = "${local.name_prefix}-fargate-app-errors"
  alarm_description   = "Custom metric alarm when ECS Fargate logs application errors"
  namespace           = "${local.name_prefix}/Application"
  metric_name         = "GraphQLServerErrors"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 3
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

# ECS Fargate Alarms
resource "aws_cloudwatch_metric_alarm" "ecs_cpu_high" {
  alarm_name          = "${local.name_prefix}-ecs-cpu-high"
  alarm_description   = "ECS Fargate CPU utilization above 80%"
  namespace           = "AWS/ECS"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 3
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = [aws_sns_topic.alerts.arn]

  dimensions = {
    ClusterName = aws_ecs_cluster.main.name
    ServiceName = aws_ecs_service.graphql_fargate.name
  }
}

resource "aws_cloudwatch_metric_alarm" "ecs_memory_high" {
  alarm_name          = "${local.name_prefix}-ecs-memory-high"
  alarm_description   = "ECS Fargate Memory utilization above 85%"
  namespace           = "AWS/ECS"
  metric_name         = "MemoryUtilization"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 3
  threshold           = 85
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = [aws_sns_topic.alerts.arn]

  dimensions = {
    ClusterName = aws_ecs_cluster.main.name
    ServiceName = aws_ecs_service.graphql_fargate.name
  }
}

resource "aws_cloudwatch_metric_alarm" "alb_unhealthy_targets" {
  alarm_name          = "${local.name_prefix}-alb-unhealthy-targets"
  alarm_description   = "Internal ALB reports unhealthy ECS Fargate targets"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]

  dimensions = {
    TargetGroup  = aws_lb_target_group.fargate.arn_suffix
    LoadBalancer = aws_lb.internal_alb.arn_suffix
  }
}

# RDS PostgreSQL Alarms
resource "aws_cloudwatch_metric_alarm" "rds_cpu_high" {
  alarm_name          = "${local.name_prefix}-rds-cpu-high"
  alarm_description   = "RDS PostgreSQL CPU utilization above 80%"
  namespace           = "AWS/RDS"
  metric_name         = "CPUUtilization"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 3
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = [aws_sns_topic.alerts.arn]

  dimensions = {
    DBInstanceIdentifier = aws_db_instance.primary.identifier
  }
}

resource "aws_cloudwatch_metric_alarm" "rds_connections_high" {
  alarm_name          = "${local.name_prefix}-rds-connections-high"
  alarm_description   = "RDS PostgreSQL database connections above 60"
  namespace           = "AWS/RDS"
  metric_name         = "DatabaseConnections"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 2
  threshold           = 60
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = [aws_sns_topic.alerts.arn]

  dimensions = {
    DBInstanceIdentifier = aws_db_instance.primary.identifier
  }
}

# Lambda Alarms wired to SNS Alerts Topic (complementing SAM canary rollback alarms)
resource "aws_cloudwatch_metric_alarm" "lambda_query_errors" {
  alarm_name          = "${local.name_prefix}-lambda-query-errors-sns"
  alarm_description   = "Alerts SNS when queryHandler Lambda errors"
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]

  dimensions = {
    FunctionName = "graphql-query-handler-${var.environment}"
  }
}

resource "aws_cloudwatch_metric_alarm" "lambda_query_duration" {
  alarm_name          = "${local.name_prefix}-lambda-query-duration-sns"
  alarm_description   = "Alerts SNS when queryHandler p95 duration exceeds 5000ms"
  namespace           = "AWS/Lambda"
  metric_name         = "Duration"
  extended_statistic  = "p95"
  period              = 60
  evaluation_periods  = 2
  threshold           = 5000
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]

  dimensions = {
    FunctionName = "graphql-query-handler-${var.environment}"
  }
}

resource "aws_cloudwatch_metric_alarm" "lambda_mutation_errors" {
  alarm_name          = "${local.name_prefix}-lambda-mutation-errors-sns"
  alarm_description   = "Alerts SNS when mutationHandler Lambda errors"
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]

  dimensions = {
    FunctionName = "graphql-mutation-handler-${var.environment}"
  }
}
