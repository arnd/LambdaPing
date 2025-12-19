output "dynamodb_table_name" {
  description = "Name of the DynamoDB table"
  value       = aws_dynamodb_table.lambda_ping_registry.name
}

output "dynamodb_table_arn" {
  description = "ARN of the DynamoDB table"
  value       = aws_dynamodb_table.lambda_ping_registry.arn
}

output "lambda_function_name" {
  description = "Name of the Lambda function"
  value       = aws_lambda_function.lambda_ping.function_name
}

output "lambda_function_arn" {
  description = "ARN of the Lambda function"
  value       = aws_lambda_function.lambda_ping.arn
}

output "lambda_role_arn" {
  description = "ARN of the Lambda IAM role"
  value       = aws_iam_role.lambda_ping_role.arn
}

output "security_group_id" {
  description = "ID of the security group created for Lambda"
  value       = var.create_security_group ? aws_security_group.lambda_ping_sg[0].id : null
}

output "cloudwatch_log_group" {
  description = "CloudWatch log group name"
  value       = aws_cloudwatch_log_group.lambda_ping_logs.name
}

output "scheduler_role_arn" {
  description = "ARN of the EventBridge Scheduler IAM role"
  value       = var.enable_scheduler ? aws_iam_role.scheduler_role[0].arn : null
}

output "scheduler_schedule_names" {
  description = "Names of the EventBridge Scheduler schedules"
  value       = var.enable_scheduler ? [for s in aws_scheduler_schedule.lambda_ping_schedule : s.name] : []
}
