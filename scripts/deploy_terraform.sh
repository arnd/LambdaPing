#!/bin/bash
set -e

# Deploy LambdaPing using Terraform

echo "=========================================="
echo "LambdaPing Terraform Deployment Script"
echo "=========================================="
echo ""

# Check if Terraform is installed
if ! command -v terraform &> /dev/null; then
    echo "Error: Terraform is not installed"
    echo "Please install Terraform: https://www.terraform.io/downloads"
    exit 1
fi

# Navigate to Terraform directory
cd "$(dirname "$0")/../terraform"

# Check if terraform.tfvars exists
if [ ! -f "terraform.tfvars" ]; then
    echo "Warning: terraform.tfvars not found"
    echo "Using default values from variables.tf"
    echo "Copy terraform.tfvars.example to terraform.tfvars and customize as needed"
    echo ""
fi

# Initialize Terraform
echo "Initializing Terraform..."
terraform init

# Validate configuration
echo "Validating Terraform configuration..."
terraform validate

# Show execution plan
echo ""
echo "=========================================="
echo "Terraform Plan"
echo "=========================================="
terraform plan -out=tfplan

# Prompt for confirmation
echo ""
read -p "Do you want to apply this plan? (yes/no): " confirm

if [ "$confirm" != "yes" ]; then
    echo "Deployment cancelled"
    exit 0
fi

# Apply changes
echo ""
echo "Applying Terraform configuration..."
terraform apply tfplan

# Clean up plan file
rm -f tfplan

# Display outputs
echo ""
echo "=========================================="
echo "Deployment Complete!"
echo "=========================================="
terraform output

echo ""
echo "Next steps:"
echo "1. Update Lambda function code if needed using: ./scripts/update_lambda.sh"
echo "2. Monitor logs: aws logs tail /aws/lambda/\$(terraform output -raw lambda_function_name) --follow"
echo "3. Query results: ./scripts/query_results.sh"
