#!/bin/bash
set -e

# Deploy LambdaPing using CloudFormation

echo "=========================================="
echo "LambdaPing CloudFormation Deployment"
echo "=========================================="
echo ""

# Configuration
STACK_NAME="${STACK_NAME:-LambdaPing}"
REGION="${AWS_REGION:-us-east-1}"
TEMPLATE_FILE="../cloudformation/template.yaml"
PARAMETERS_FILE="../cloudformation/parameters.json"

# Check if AWS CLI is installed
if ! command -v aws &> /dev/null; then
    echo "Error: AWS CLI is not installed"
    echo "Please install AWS CLI: https://aws.amazon.com/cli/"
    exit 1
fi

# Navigate to script directory
cd "$(dirname "$0")"

# Check if template file exists
if [ ! -f "$TEMPLATE_FILE" ]; then
    echo "Error: Template file not found: $TEMPLATE_FILE"
    exit 1
fi

# Check if parameters file exists
if [ ! -f "$PARAMETERS_FILE" ]; then
    echo "Warning: Parameters file not found: $PARAMETERS_FILE"
    echo "Copy parameters.json.example to parameters.json and customize"
    echo "Proceeding with default parameter values..."
    PARAMETERS_ARG=""
else
    PARAMETERS_ARG="--parameters file://$PARAMETERS_FILE"
fi

# Package Lambda function
echo "Packaging Lambda function..."
cd ..
zip -r lambda_function.zip lambda_function.py requirements.txt -x "*.git*" -x "terraform/*" -x "cloudformation/*" -x "scripts/*"
cd scripts

# Create S3 bucket for deployment artifacts (if needed)
BUCKET_NAME="${DEPLOYMENT_BUCKET:-lambda-ping-deployment-$(date +%s)}"
echo "Checking if S3 bucket exists: $BUCKET_NAME"

if aws s3 ls "s3://$BUCKET_NAME" 2>&1 | grep -q 'NoSuchBucket'; then
    echo "Creating S3 bucket: $BUCKET_NAME"
    aws s3 mb "s3://$BUCKET_NAME" --region "$REGION"
fi

# Upload Lambda code to S3
echo "Uploading Lambda function to S3..."
aws s3 cp ../lambda_function.zip "s3://$BUCKET_NAME/lambda_function.zip"

# Deploy or update stack
echo ""
echo "Checking if stack exists..."
if aws cloudformation describe-stacks --stack-name "$STACK_NAME" --region "$REGION" &> /dev/null; then
    echo "Stack exists. Updating..."
    ACTION="update-stack"
else
    echo "Stack does not exist. Creating..."
    ACTION="create-stack"
fi

# Deploy stack
echo "Deploying CloudFormation stack: $STACK_NAME"
aws cloudformation "$ACTION" \
    --stack-name "$STACK_NAME" \
    --template-body "file://$TEMPLATE_FILE" \
    $PARAMETERS_ARG \
    --capabilities CAPABILITY_NAMED_IAM \
    --region "$REGION"

# Wait for stack to complete
echo ""
echo "Waiting for stack operation to complete..."
if [ "$ACTION" == "create-stack" ]; then
    aws cloudformation wait stack-create-complete --stack-name "$STACK_NAME" --region "$REGION"
else
    aws cloudformation wait stack-update-complete --stack-name "$STACK_NAME" --region "$REGION"
fi

# Update Lambda function code
echo ""
echo "Updating Lambda function code..."
FUNCTION_NAME=$(aws cloudformation describe-stacks \
    --stack-name "$STACK_NAME" \
    --region "$REGION" \
    --query "Stacks[0].Outputs[?OutputKey=='LambdaFunctionName'].OutputValue" \
    --output text)

aws lambda update-function-code \
    --function-name "$FUNCTION_NAME" \
    --zip-file "fileb://../lambda_function.zip" \
    --region "$REGION"

# Display outputs
echo ""
echo "=========================================="
echo "Deployment Complete!"
echo "=========================================="
aws cloudformation describe-stacks \
    --stack-name "$STACK_NAME" \
    --region "$REGION" \
    --query "Stacks[0].Outputs" \
    --output table

echo ""
echo "Next steps:"
echo "1. Monitor logs: aws logs tail /aws/lambda/$FUNCTION_NAME --follow --region $REGION"
echo "2. Query results: ./query_results.sh"
echo "3. Test manually: aws lambda invoke --function-name $FUNCTION_NAME response.json --region $REGION"

# Clean up
rm -f ../lambda_function.zip
