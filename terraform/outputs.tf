output "capture_bucket"     { value = aws_s3_bucket.capture.id }
output "sagemaker_role_arn" { value = aws_iam_role.sagemaker.arn }
output "sfn_arn"            { value = aws_sfn_state_machine.retraining.arn }
output "sns_topic_arn"      { value = aws_sns_topic.alerts.arn }
output "dashboard_name"     { value = aws_cloudwatch_dashboard.model_health.dashboard_name }
output "endpoint_name"      { value = var.endpoint_name }
