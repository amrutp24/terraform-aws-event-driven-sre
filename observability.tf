# Watches the pipeline itself: alarms for the failures nobody would otherwise
# hear about, a dashboard, X-Ray tracing and (opt-in) webhook access logs.
#
# There's no alarm on failed runbook executions. Every escalation ends its
# execution as failed and already notifies on-call, so that alarm would only
# repeat the escalation.

locals {
  alarm_topic_arns = var.alarm_topic_arns != null ? var.alarm_topic_arns : [aws_sns_topic.alerts.arn]

  alarms = {
    alert-ingest-errors = {
      description = "alert_ingest is failing, so alerts sent to the webhook aren't reaching the event bus."
      namespace   = "AWS/Lambda"
      metric      = "Errors"
      statistic   = "Sum"
      dimensions  = { FunctionName = aws_lambda_function.alert_ingest.function_name }
    }
    alert-ingest-throttles = {
      description = "alert_ingest is being throttled, so alerts are rejected until the sender retries."
      namespace   = "AWS/Lambda"
      metric      = "Throttles"
      statistic   = "Sum"
      dimensions  = { FunctionName = aws_lambda_function.alert_ingest.function_name }
    }
    runbook-action-throttles = {
      description = "runbook_action is being throttled, so remediations are waiting on retries."
      namespace   = "AWS/Lambda"
      metric      = "Throttles"
      statistic   = "Sum"
      dimensions  = { FunctionName = aws_lambda_function.runbook_action.function_name }
    }
    webhook-5xx = {
      description = "The webhook is returning 5xx responses to Alertmanager or Datadog."
      namespace   = "AWS/ApiGateway"
      metric      = "5XXError"
      statistic   = "Sum"
      dimensions = {
        ApiName = aws_api_gateway_rest_api.alerts_api.name
        Stage   = aws_api_gateway_stage.prod.stage_name
      }
    }
    events-dlq = {
      description = "Events are in the dead-letter queue: an EventBridge target kept failing for an hour. Redrive or replay them from the archive."
      namespace   = "AWS/SQS"
      metric      = "ApproximateNumberOfMessagesVisible"
      statistic   = "Maximum"
      dimensions  = { QueueName = aws_sqs_queue.events_dlq.name }
    }
    incident-recorder-failed = {
      description = "The incident recorder is failing, so incidents aren't being written to DynamoDB and the runbook can't see them resolve."
      namespace   = "AWS/States"
      metric      = "ExecutionsFailed"
      statistic   = "Sum"
      dimensions  = { StateMachineArn = aws_sfn_state_machine.incident_recorder.arn }
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "pipeline" {
  for_each = var.create_alarms ? local.alarms : {}

  alarm_name        = "${var.name}-${each.key}"
  alarm_description = each.value.description

  namespace   = each.value.namespace
  metric_name = each.value.metric
  dimensions  = each.value.dimensions
  statistic   = each.value.statistic

  # Any occurrence in a 5 minute period. No data means nothing went wrong.
  period              = 300
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"

  alarm_actions = local.alarm_topic_arns
  ok_actions    = local.alarm_topic_arns

  tags = var.tags
}

# ------------------------------------------------------------------ dashboard

locals {
  dashboard_metric_widgets = [
    {
      title = "Webhook requests"
      stat  = "Sum"
      metrics = [
        for m in ["Count", "4XXError", "5XXError"] :
        ["AWS/ApiGateway", m, "ApiName", aws_api_gateway_rest_api.alerts_api.name, "Stage", aws_api_gateway_stage.prod.stage_name]
      ]
    },
    {
      title = "Webhook latency (p95, ms)"
      stat  = "p95"
      metrics = [
        ["AWS/ApiGateway", "Latency", "ApiName", aws_api_gateway_rest_api.alerts_api.name, "Stage", aws_api_gateway_stage.prod.stage_name],
      ]
    },
    {
      title = "alert_ingest"
      stat  = "Sum"
      metrics = [
        for m in ["Invocations", "Errors", "Throttles"] :
        ["AWS/Lambda", m, "FunctionName", aws_lambda_function.alert_ingest.function_name]
      ]
    },
    {
      title = "Runbook executions"
      stat  = "Sum"
      metrics = [
        for m in ["ExecutionsStarted", "ExecutionsSucceeded", "ExecutionsFailed"] :
        ["AWS/States", m, "StateMachineArn", aws_sfn_state_machine.runbook.arn]
      ]
    },
    {
      title = "runbook_action"
      stat  = "Sum"
      metrics = [
        for m in ["Invocations", "Errors", "Throttles"] :
        ["AWS/Lambda", m, "FunctionName", aws_lambda_function.runbook_action.function_name]
      ]
    },
    {
      title = "runbook_action duration (p95, ms)"
      stat  = "p95"
      metrics = [
        ["AWS/Lambda", "Duration", "FunctionName", aws_lambda_function.runbook_action.function_name],
      ]
    },
    {
      title = "Incident recorder"
      stat  = "Sum"
      metrics = [
        for m in ["ExecutionsStarted", "ExecutionsFailed"] :
        ["AWS/States", m, "StateMachineArn", aws_sfn_state_machine.incident_recorder.arn]
      ]
    },
    {
      title = "Dead-letter queue depth"
      stat  = "Maximum"
      metrics = [
        ["AWS/SQS", "ApproximateNumberOfMessagesVisible", "QueueName", aws_sqs_queue.events_dlq.name],
      ]
    },
  ]

  # Two rows of status first (when there are alarms), then the graphs three to a row
  dashboard_top = var.create_alarms ? 4 : 0
  dashboard_widgets = concat(
    var.create_alarms ? [{
      type   = "alarm"
      x      = 0
      y      = 0
      width  = 24
      height = 4
      properties = {
        title  = "Pipeline alarms"
        alarms = [for k in sort(keys(local.alarms)) : aws_cloudwatch_metric_alarm.pipeline[k].arn]
      }
    }] : [],
    [for i, w in local.dashboard_metric_widgets : {
      type   = "metric"
      x      = (i % 3) * 8
      y      = local.dashboard_top + floor(i / 3) * 6
      width  = 8
      height = 6
      properties = {
        title   = w.title
        region  = local.region
        stat    = w.stat
        period  = 300
        view    = "timeSeries"
        metrics = w.metrics
      }
    }],
    [{
      type   = "log"
      x      = 0
      y      = local.dashboard_top + ceil(length(local.dashboard_metric_widgets) / 3) * 6
      width  = 24
      height = 6
      properties = {
        title  = "Events on the bus, by type"
        region = local.region
        view   = "table"
        query  = "SOURCE '${aws_cloudwatch_log_group.events.name}' | stats count(*) as events by `detail-type` | sort events desc"
      }
    }],
  )
}

resource "aws_cloudwatch_dashboard" "pipeline" {
  count = var.create_dashboard ? 1 : 0

  dashboard_name = var.name
  dashboard_body = jsonencode({ widgets = local.dashboard_widgets })
}

# ------------------------------------------------------------------ tracing

# X-Ray actions don't take resource-level permissions
resource "aws_iam_role_policy" "tracing" {
  for_each = var.enable_tracing ? {
    alert_ingest      = aws_iam_role.lambda_role.id
    runbook_action    = aws_iam_role.runbook_lambda_role.id
    runbook           = aws_iam_role.sfn_role.id
    incident_recorder = aws_iam_role.incident_recorder.id
  } : {}

  name = "tracing"
  role = each.value
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "xray:PutTraceSegments", "xray:PutTelemetryRecords",
        "xray:GetSamplingRules", "xray:GetSamplingTargets",
      ]
      Resource = "*"
    }]
  })
}

# ------------------------------------------------------------------ webhook access logs

resource "aws_cloudwatch_log_group" "webhook_access" {
  count = var.webhook_access_logs ? 1 : 0

  name              = "/aws/apigateway/${var.name}-webhook"
  retention_in_days = var.log_retention_days
  kms_key_id        = local.kms_key_arn
  tags              = var.tags
}

# API Gateway writes access logs with one role per account and region, set in
# its account settings. Most accounts that use API Gateway already have it, so
# the module only sets it when asked. Removing this doesn't unset it.
resource "aws_iam_role" "api_gateway_logs" {
  count = var.manage_api_gateway_account ? 1 : 0

  name = "${var.name}-apigw-logs"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "apigateway.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "api_gateway_logs" {
  count = var.manage_api_gateway_account ? 1 : 0

  role       = aws_iam_role.api_gateway_logs[0].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AmazonAPIGatewayPushToCloudWatchLogs"
}

resource "aws_api_gateway_account" "this" {
  count = var.manage_api_gateway_account ? 1 : 0

  cloudwatch_role_arn = aws_iam_role.api_gateway_logs[0].arn

  depends_on = [aws_iam_role_policy_attachment.api_gateway_logs]
}
