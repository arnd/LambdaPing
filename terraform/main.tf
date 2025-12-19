terraform {
  required_version = ">= 1.0"
  
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# Data source for current AWS account
data "aws_caller_identity" "current" {}

# DynamoDB table for service discovery registry
resource "aws_dynamodb_table" "lambda_ping_registry" {
  name           = var.dynamodb_table_name
  billing_mode   = "PAY_PER_REQUEST"
  hash_key       = "instance_id"
  range_key      = "timestamp"
  
  attribute {
    name = "instance_id"
    type = "S"
  }
  
  attribute {
    name = "timestamp"
    type = "S"
  }
  
  # TTL configuration for automatic cleanup of old registrations
  ttl {
    attribute_name = "ttl"
    enabled        = true
  }
  
  # Global Secondary Index for querying by VPC
  global_secondary_index {
    name            = "VpcIndex"
    hash_key        = "vpc_id"
    range_key       = "timestamp"
    projection_type = "ALL"
  }
  
  attribute {
    name = "vpc_id"
    type = "S"
  }
  
  tags = merge(
    var.tags,
    {
      Name = var.dynamodb_table_name
    }
  )
}

# IAM role for Lambda function
resource "aws_iam_role" "lambda_ping_role" {
  name               = "${var.lambda_function_name}-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
      }
    ]
  })
  
  tags = var.tags
}

# IAM policy for DynamoDB access
resource "aws_iam_role_policy" "lambda_dynamodb_policy" {
  name = "${var.lambda_function_name}-dynamodb-policy"
  role = aws_iam_role.lambda_ping_role.id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "dynamodb:PutItem",
          "dynamodb:GetItem",
          "dynamodb:Scan",
          "dynamodb:Query",
          "dynamodb:UpdateItem"
        ]
        Resource = [
          aws_dynamodb_table.lambda_ping_registry.arn,
          "${aws_dynamodb_table.lambda_ping_registry.arn}/index/*"
        ]
      }
    ]
  })
}

# IAM policy for VPC and EC2 network interface access
resource "aws_iam_role_policy" "lambda_vpc_policy" {
  name = "${var.lambda_function_name}-vpc-policy"
  role = aws_iam_role.lambda_ping_role.id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "ec2:CreateNetworkInterface",
          "ec2:DescribeNetworkInterfaces",
          "ec2:DeleteNetworkInterface",
          "ec2:AssignPrivateIpAddresses",
          "ec2:UnassignPrivateIpAddresses"
        ]
        Resource = "*"
      }
    ]
  })
}

# Attach AWS managed policy for Lambda VPC execution
resource "aws_iam_role_policy_attachment" "lambda_vpc_execution" {
  role       = aws_iam_role.lambda_ping_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
}

# Attach AWS managed policy for CloudWatch Logs
resource "aws_iam_role_policy_attachment" "lambda_logs" {
  role       = aws_iam_role.lambda_ping_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Security group for Lambda function
resource "aws_security_group" "lambda_ping_sg" {
  count       = var.create_security_group ? 1 : 0
  name        = "${var.lambda_function_name}-sg"
  description = "Security group for Lambda Ping function"
  vpc_id      = var.vpc_id
  
  # Allow all outbound traffic
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  
  # Allow UDP traffic within VPC for peer-to-peer communication
  ingress {
    from_port   = var.udp_port_base
    to_port     = var.udp_port_base + 100
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr_block]
  }
  
  # Allow UDP from peer VPCs if specified
  dynamic "ingress" {
    for_each = var.peer_vpc_cidr_blocks
    content {
      from_port   = var.udp_port_base
      to_port     = var.udp_port_base + 100
      protocol    = "udp"
      cidr_blocks = [ingress.value]
    }
  }
  
  tags = merge(
    var.tags,
    {
      Name = "${var.lambda_function_name}-sg"
    }
  )
}

# Package Lambda function code
data "archive_file" "lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/../"
  output_path = "${path.module}/lambda_function.zip"
  
  excludes = [
    "terraform",
    "cloudformation",
    ".git",
    ".gitignore",
    "README.md",
    "*.zip"
  ]
}

# Lambda function
resource "aws_lambda_function" "lambda_ping" {
  filename         = data.archive_file.lambda_zip.output_path
  function_name    = var.lambda_function_name
  role            = aws_iam_role.lambda_ping_role.arn
  handler         = "lambda_function.lambda_handler"
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  runtime         = "python3.11"
  timeout         = var.lambda_timeout
  memory_size     = var.lambda_memory_size
  
  environment {
    variables = {
      DYNAMODB_TABLE_NAME        = aws_dynamodb_table.lambda_ping_registry.name
      UDP_PORT_BASE              = var.udp_port_base
      TIMEOUT_SECONDS            = var.timeout_seconds
      PING_COUNT                 = var.ping_count
      REGISTRATION_TTL_MINUTES   = var.registration_ttl_minutes
      VPC_ID                     = var.vpc_id
      SUBNET_ID                  = length(var.subnet_ids) > 0 ? var.subnet_ids[0] : ""
    }
  }
  
  # VPC configuration (optional)
  dynamic "vpc_config" {
    for_each = length(var.subnet_ids) > 0 ? [1] : []
    content {
      subnet_ids         = var.subnet_ids
      security_group_ids = var.create_security_group ? [aws_security_group.lambda_ping_sg[0].id] : var.security_group_ids
    }
  }
  
  tags = var.tags
}

# CloudWatch Log Group for Lambda
resource "aws_cloudwatch_log_group" "lambda_ping_logs" {
  name              = "/aws/lambda/${var.lambda_function_name}"
  retention_in_days = var.log_retention_days
  
  tags = var.tags
}

# EventBridge Scheduler execution role
resource "aws_iam_role" "scheduler_role" {
  count = var.enable_scheduler ? 1 : 0
  name  = "${var.lambda_function_name}-scheduler-role"
  
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "scheduler.amazonaws.com"
        }
      }
    ]
  })
  
  tags = var.tags
}

# IAM policy for EventBridge Scheduler to invoke Lambda
resource "aws_iam_role_policy" "scheduler_lambda_policy" {
  count = var.enable_scheduler ? 1 : 0
  name  = "${var.lambda_function_name}-scheduler-lambda-policy"
  role  = aws_iam_role.scheduler_role[0].id
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "lambda:InvokeFunction"
        ]
        Resource = aws_lambda_function.lambda_ping.arn
      }
    ]
  })
}

# EventBridge Scheduler to invoke Lambda function periodically
resource "aws_scheduler_schedule" "lambda_ping_schedule" {
  count = var.enable_scheduler ? var.lambda_instance_count : 0
  name  = "${var.lambda_function_name}-schedule-${count.index}"
  
  flexible_time_window {
    mode = "OFF"
  }
  
  schedule_expression = var.schedule_expression
  
  target {
    arn      = aws_lambda_function.lambda_ping.arn
    role_arn = aws_iam_role.scheduler_role[0].arn
    
    input = jsonencode({
      instance_number = count.index
    })
  }
}

# Lambda permission for EventBridge Scheduler
resource "aws_lambda_permission" "allow_scheduler" {
  count         = var.enable_scheduler ? 1 : 0
  statement_id  = "AllowExecutionFromEventBridgeScheduler"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.lambda_ping.function_name
  principal     = "scheduler.amazonaws.com"
  source_arn    = "arn:aws:scheduler:${var.aws_region}:${data.aws_caller_identity.current.account_id}:schedule/*"
}
