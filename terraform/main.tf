locals {
  account_id = data.aws_caller_identity.current.account_id
  prefix     = "${var.project_name}-${var.environment}"
}

# ── S3 — data capture + monitoring reports ───────────────────────────────────

resource "aws_s3_bucket" "capture" {
  bucket        = "${local.prefix}-capture-${local.account_id}"
  force_destroy = true
  tags          = { Project = var.project_name; Environment = var.environment }
}
resource "aws_s3_bucket_versioning" "capture" {
  bucket = aws_s3_bucket.capture.id
  versioning_configuration { status = "Enabled" }
}
resource "aws_s3_bucket_public_access_block" "capture" {
  bucket                  = aws_s3_bucket.capture.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ── SNS ──────────────────────────────────────────────────────────────────────

resource "aws_sns_topic" "alerts" {
  name = "${local.prefix}-alerts"
}
resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# ── IAM — SageMaker monitoring role ──────────────────────────────────────────

resource "aws_iam_role" "sagemaker" {
  name = "${local.prefix}-sagemaker-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "sagemaker.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}
resource "aws_iam_role_policy_attachment" "sm_full" {
  role       = aws_iam_role.sagemaker.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSageMakerFullAccess"
}
resource "aws_iam_role_policy" "sm_s3" {
  name = "s3-capture-access"
  role = aws_iam_role.sagemaker.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:GetObject","s3:PutObject","s3:DeleteObject","s3:ListBucket"]
      Resource = [aws_s3_bucket.capture.arn, "${aws_s3_bucket.capture.arn}/*"]
    }]
  })
}

# ── IAM — Step Functions role ─────────────────────────────────────────────────

resource "aws_iam_role" "step_functions" {
  name = "${local.prefix}-sfn-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "states.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}
resource "aws_iam_role_policy" "sfn_policy" {
  name = "sfn-policy"
  role = aws_iam_role.step_functions.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["sagemaker:StartPipelineExecution","sagemaker:DescribePipelineExecution","sagemaker:ListPipelineExecutionSteps"]
        Resource = "arn:aws:sagemaker:${var.aws_region}:${local.account_id}:pipeline/${var.pipeline_name}"
      },
      {
        Effect   = "Allow"
        Action   = "sns:Publish"
        Resource = aws_sns_topic.alerts.arn
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup","logs:CreateLogDelivery","logs:CreateLogStream","logs:PutLogEvents","logs:DescribeLogGroups","logs:DescribeResourcePolicies"]
        Resource = "*"
      }
    ]
  })
}

# ── Step Functions state machine ──────────────────────────────────────────────

resource "aws_sfn_state_machine" "retraining" {
  name     = "${local.prefix}-retraining"
  role_arn = aws_iam_role.step_functions.arn
  definition = file("${path.root}/../step_functions/retraining_workflow.json")

  logging_configuration {
    level                  = "ALL"
    include_execution_data = true
    log_destination        = "${aws_cloudwatch_log_group.sfn.arn}:*"
  }
}
resource "aws_cloudwatch_log_group" "sfn" {
  name              = "/aws/states/${local.prefix}-retraining"
  retention_in_days = 30
}

# ── IAM — EventBridge role ────────────────────────────────────────────────────

resource "aws_iam_role" "eventbridge" {
  name = "${local.prefix}-eventbridge-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "events.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}
resource "aws_iam_role_policy" "eventbridge_sfn" {
  name = "start-sfn"
  role = aws_iam_role.eventbridge.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "states:StartExecution"
      Resource = aws_sfn_state_machine.retraining.arn
    }]
  })
}

# ── EventBridge — monitor violation alarm → Step Functions ────────────────────

resource "aws_cloudwatch_event_rule" "drift_detected" {
  name        = "${local.prefix}-drift-detected"
  description = "Trigger retraining when SageMaker monitoring detects violations"
  event_pattern = jsonencode({
    source      = ["aws.sagemaker"]
    detail-type = ["SageMaker Model Monitor Monitoring Execution Summary"]
    detail = {
      MonitoringExecutionStatus = ["CompletedWithViolations"]
    }
  })
}
resource "aws_cloudwatch_event_target" "trigger_sfn" {
  rule      = aws_cloudwatch_event_rule.drift_detected.name
  target_id = "TriggerRetraining"
  arn       = aws_sfn_state_machine.retraining.arn
  role_arn  = aws_iam_role.eventbridge.arn

  input = jsonencode({
    endpoint_name  = var.endpoint_name
    pipeline_name  = var.pipeline_name
    sns_topic_arn  = aws_sns_topic.alerts.arn
    input_data_uri = "s3://${aws_s3_bucket.capture.id}/data/train.csv"
  })
}

# ── CloudWatch Alarms ─────────────────────────────────────────────────────────

resource "aws_cloudwatch_metric_alarm" "invocation_errors" {
  alarm_name          = "${local.prefix}-invocation-errors"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "Invocation4XXErrors"
  namespace           = "AWS/SageMaker"
  period              = 300
  statistic           = "Sum"
  threshold           = 10
  alarm_description   = "Endpoint returning too many 4xx errors"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  dimensions          = { EndpointName = var.endpoint_name }
}
resource "aws_cloudwatch_metric_alarm" "model_latency" {
  alarm_name          = "${local.prefix}-high-latency"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  metric_name         = "ModelLatency"
  namespace           = "AWS/SageMaker"
  period              = 300
  statistic           = "p99"
  threshold           = 1000
  alarm_description   = "Endpoint P99 latency > 1 second"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  dimensions          = { EndpointName = var.endpoint_name; VariantName = "AllTraffic" }
}

# ── CloudWatch Dashboard ──────────────────────────────────────────────────────

resource "aws_cloudwatch_dashboard" "model_health" {
  dashboard_name = "${local.prefix}-model-health"
  dashboard_body = jsonencode({
    widgets = [
      {
        type       = "metric"
        x = 0; y = 0; width = 12; height = 6
        properties = {
          title  = "Endpoint Invocations"
          view   = "timeSeries"
          period = 300
          stat   = "Sum"
          metrics = [
            ["AWS/SageMaker", "Invocations",     "EndpointName", var.endpoint_name],
            ["AWS/SageMaker", "Invocation4XXErrors", "EndpointName", var.endpoint_name],
            ["AWS/SageMaker", "Invocation5XXErrors", "EndpointName", var.endpoint_name],
          ]
        }
      },
      {
        type       = "metric"
        x = 12; y = 0; width = 12; height = 6
        properties = {
          title  = "Model Latency (ms)"
          view   = "timeSeries"
          period = 300
          metrics = [
            ["AWS/SageMaker", "ModelLatency", "EndpointName", var.endpoint_name, "VariantName", "AllTraffic", { stat = "p50", label = "P50" }],
            ["AWS/SageMaker", "ModelLatency", "EndpointName", var.endpoint_name, "VariantName", "AllTraffic", { stat = "p90", label = "P90" }],
            ["AWS/SageMaker", "ModelLatency", "EndpointName", var.endpoint_name, "VariantName", "AllTraffic", { stat = "p99", label = "P99" }],
          ]
        }
      },
      {
        type       = "metric"
        x = 0; y = 6; width = 12; height = 6
        properties = {
          title  = "Data Quality Violations"
          view   = "timeSeries"
          period = 3600
          stat   = "Maximum"
          metrics = [
            ["aws/sagemaker/Endpoints/data-metrics", "violations_count", "Endpoint", var.endpoint_name],
          ]
        }
      },
      {
        type       = "alarm"
        x = 12; y = 6; width = 12; height = 6
        properties = {
          title  = "Active Alarms"
          alarms = [
            aws_cloudwatch_metric_alarm.invocation_errors.arn,
            aws_cloudwatch_metric_alarm.model_latency.arn,
          ]
        }
      }
    ]
  })
}
