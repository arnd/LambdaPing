#!/bin/bash
set -e

# Update Lambda function code

echo "=========================================="
echo "LambdaPing Lambda Update Script"
echo "=========================================="
echo ""

# Configuration
FUNCTION_NAME="${FUNCTION_NAME:-LambdaPing}"
REGION="${AWS_REGION:-us-east-1}"

# Check if AWS CLI is installed
if ! command -v aws &> /dev/null; then
    echo "Error: AWS CLI is not installed"
    exit 1
fi

# Navigate to project root
cd "$(dirname "$0")/.."

# Package Lambda function
echo "Packaging Lambda function..."
zip -r lambda_function.zip lambda_function.py requirements.txt -x "*.git*" -x "terraform/*" -x "cloudformation/*" -x "scripts/*" -x "__pycache__/*"

# Update Lambda function code
echo "Updating Lambda function: $FUNCTION_NAME"
aws lambda update-function-code \
    --function-name "$FUNCTION_NAME" \
    --zip-file fileb://lambda_function.zip \
    --region "$REGION"

echo ""
echo "Waiting for update to complete..."
aws lambda wait function-updated \
    --function-name "$FUNCTION_NAME" \
    --region "$REGION"

# Clean up
rm -f lambda_function.zip

echo ""
echo "=========================================="
echo "Lambda function updated successfully!"
echo "=========================================="
echo ""
echo "Function: $FUNCTION_NAME"
echo "Region: $REGION"
echo ""
echo "Test the function:"
echo "  aws lambda invoke --function-name $FUNCTION_NAME response.json --region $REGION"
echo ""
echo "Monitor logs:"
echo "  aws logs tail /aws/lambda/$FUNCTION_NAME --follow --region $REGION"
