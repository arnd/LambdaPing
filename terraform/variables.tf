variable "aws_region" {
  description = "AWS region for deployment"
  type        = string
  default     = "us-east-1"
}

variable "dynamodb_table_name" {
  description = "Name of the DynamoDB table for service discovery"
  type        = string
  default     = "LambdaPingRegistry"
}

variable "lambda_function_name" {
  description = "Name of the Lambda function"
  type        = string
  default     = "LambdaPing"
}

variable "lambda_timeout" {
  description = "Lambda function timeout in seconds"
  type        = number
  default     = 60
}

variable "lambda_memory_size" {
  description = "Lambda function memory size in MB"
  type        = number
  default     = 256
}

variable "vpc_id" {
  description = "VPC ID where Lambda function will be deployed"
  type        = string
  default     = ""
}

variable "subnet_ids" {
  description = "List of subnet IDs for Lambda function (leave empty for non-VPC deployment)"
  type        = list(string)
  default     = []
}

variable "vpc_cidr_block" {
  description = "CIDR block of the VPC for security group rules"
  type        = string
  default     = "10.0.0.0/16"
}

variable "peer_vpc_cidr_blocks" {
  description = "CIDR blocks of peered VPCs for security group rules"
  type        = list(string)
  default     = []
}

variable "security_group_ids" {
  description = "Existing security group IDs to attach to Lambda (if create_security_group is false)"
  type        = list(string)
  default     = []
}

variable "create_security_group" {
  description = "Whether to create a new security group for Lambda"
  type        = bool
  default     = true
}

variable "udp_port_base" {
  description = "Base UDP port for peer-to-peer communication"
  type        = number
  default     = 9000
}

variable "timeout_seconds" {
  description = "Timeout for UDP communication in seconds"
  type        = number
  default     = 5
}

variable "ping_count" {
  description = "Number of ping packets to send for latency measurement"
  type        = number
  default     = 3
}

variable "registration_ttl_minutes" {
  description = "TTL for instance registrations in minutes"
  type        = number
  default     = 10
}

variable "log_retention_days" {
  description = "CloudWatch log retention period in days"
  type        = number
  default     = 7
}

variable "enable_scheduler" {
  description = "Enable EventBridge Scheduler to invoke Lambda periodically"
  type        = bool
  default     = true
}

variable "schedule_expression" {
  description = "Schedule expression for EventBridge Scheduler (cron or rate)"
  type        = string
  default     = "rate(5 minutes)"
}

variable "lambda_instance_count" {
  description = "Number of Lambda instances to invoke simultaneously"
  type        = number
  default     = 2
}

variable "tags" {
  description = "Tags to apply to all resources"
  type        = map(string)
  default = {
    Project     = "LambdaPing"
    Environment = "dev"
    ManagedBy   = "Terraform"
  }
}
