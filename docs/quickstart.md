# Quick Start Guide

Get LambdaPing up and running in 10 minutes!

## Prerequisites Checklist

- [ ] AWS account with admin access
- [ ] AWS CLI installed and configured
- [ ] Terraform installed (>= 1.0) OR access to CloudFormation
- [ ] Existing VPC with at least 2 subnets
- [ ] Basic understanding of VPC networking

## Option A: Quick Deploy with Terraform (Recommended)

### Step 1: Clone and Configure

```bash
# Navigate to project directory
cd LambdaPing/terraform

# Copy example configuration
cp terraform.tfvars.example terraform.tfvars

# Edit configuration
nano terraform.tfvars
```

Minimal configuration:
```hcl
aws_region  = "us-east-1"
vpc_id      = "vpc-YOUR_VPC_ID"
subnet_ids  = ["subnet-SUBNET1", "subnet-SUBNET2"]
vpc_cidr_block = "10.0.0.0/16"  # Your VPC CIDR
```

### Step 2: Deploy

```bash
# Initialize Terraform
terraform init

# Preview changes
terraform plan

# Deploy
terraform apply
```

Type `yes` when prompted.

### Step 3: Verify

```bash
# Check deployment
terraform output

# Test Lambda function
aws lambda invoke \
  --function-name $(terraform output -raw lambda_function_name) \
  response.json

# View response
cat response.json | jq
```

### Step 4: Monitor

```bash
# View logs
aws logs tail /aws/lambda/$(terraform output -raw lambda_function_name) --follow

# Wait 5-10 minutes for scheduler to trigger multiple instances
# Then query results
cd ../scripts
./query_results.sh -t 30m
```

## Option B: Quick Deploy with CloudFormation

### Step 1: Prepare

```bash
cd LambdaPing

# Package Lambda code
zip -r lambda_function.zip lambda_function.py requirements.txt

# Create S3 bucket for deployment
aws s3 mb s3://my-lambda-ping-deploy
aws s3 cp lambda_function.zip s3://my-lambda-ping-deploy/
```

### Step 2: Deploy Stack

```bash
cd cloudformation

# Copy and edit parameters
cp parameters.json.example parameters.json
nano parameters.json
```

Update key parameters:
```json
[
  {"ParameterKey": "VpcId", "ParameterValue": "vpc-YOUR_VPC_ID"},
  {"ParameterKey": "SubnetIds", "ParameterValue": "subnet-1,subnet-2"},
  {"ParameterKey": "VpcCidrBlock", "ParameterValue": "10.0.0.0/16"}
]
```

Deploy:
```bash
aws cloudformation create-stack \
  --stack-name LambdaPing \
  --template-body file://template.yaml \
  --parameters file://parameters.json \
  --capabilities CAPABILITY_NAMED_IAM
```

### Step 3: Update Lambda Code

```bash
# Wait for stack creation
aws cloudformation wait stack-create-complete --stack-name LambdaPing

# Get function name
FUNCTION_NAME=$(aws cloudformation describe-stacks \
  --stack-name LambdaPing \
  --query 'Stacks[0].Outputs[?OutputKey==`LambdaFunctionName`].OutputValue' \
  --output text)

# Update code
aws lambda update-function-code \
  --function-name $FUNCTION_NAME \
  --zip-file fileb://../lambda_function.zip
```

### Step 4: Verify

```bash
# Test function
aws lambda invoke --function-name $FUNCTION_NAME response.json
cat response.json | jq

# Monitor logs
aws logs tail /aws/lambda/$FUNCTION_NAME --follow
```

## What Happens Next?

1. **EventBridge Scheduler** triggers Lambda instances every 5 minutes (default)
2. Each Lambda instance:
   - Registers itself in DynamoDB
   - Discovers peer instances
   - Measures UDP latency to each peer
   - Logs results to CloudWatch

3. After 10-15 minutes, you'll have latency measurements!

## Quick Validation

### Check Instance Registrations

```bash
# Query DynamoDB
aws dynamodb scan --table-name LambdaPingRegistry \
  --query 'Items[*].[instance_id.S, vpc_id.S, private_ip.S]' \
  --output table
```

### View Recent Measurements

```bash
# Last 30 minutes
./scripts/query_results.sh -t 30m

# Summary only
./scripts/query_results.sh -s -t 1h
```

### Expected Output

After successful measurements:
```json
{
  "instance_id": "abc-123-def",
  "total_peers": 1,
  "successful_measurements": 1,
  "success_rate": 100.0,
  "measurements": [
    {
      "target_instance_id": "xyz-789-uvw",
      "target_ip": "10.0.2.50",
      "success": true,
      "rtt_ms": 2.34,
      "error": null
    }
  ]
}
```

## Quick Troubleshooting

### No Peers Found?

Wait 5-10 minutes for scheduler to invoke multiple instances.

Check scheduler status:
```bash
aws scheduler list-schedules --name-prefix LambdaPing
```

### All Measurements Fail?

Check security group allows UDP:
```bash
# Get security group ID
aws lambda get-function-configuration --function-name LambdaPing \
  --query 'VpcConfig.SecurityGroupIds[0]' --output text

# Verify UDP rules exist
aws ec2 describe-security-groups --group-ids sg-YOUR_SG_ID \
  --query 'SecurityGroups[*].IpPermissions[?IpProtocol==`udp`]'
```

Add rule if missing:
```bash
aws ec2 authorize-security-group-ingress \
  --group-id sg-YOUR_SG_ID \
  --protocol udp \
  --port 9000-9100 \
  --cidr YOUR_VPC_CIDR
```

### Lambda Timeouts?

Increase timeout:
```bash
aws lambda update-function-configuration \
  --function-name LambdaPing \
  --timeout 120
```

### Still Having Issues?

See [Troubleshooting Guide](troubleshooting.md) for detailed solutions.

## Next Steps

### Test Multiple Subnets

Update Terraform to deploy to more subnets:
```hcl
subnet_ids = ["subnet-1", "subnet-2", "subnet-3", "subnet-4"]
lambda_instance_count = 4
```

Apply changes:
```bash
terraform apply
```

### Set Up Multi-VPC Monitoring

See [Multi-VPC Deployment Guide](multi-vpc-deployment.md)

### Create CloudWatch Dashboard

```bash
# Sample dashboard JSON
cat > dashboard.json <<EOF
{
  "widgets": [
    {
      "type": "metric",
      "properties": {
        "metrics": [
          ["AWS/Lambda", "Invocations", {"stat": "Sum"}]
        ],
        "period": 300,
        "region": "us-east-1",
        "title": "Lambda Invocations"
      }
    }
  ]
}
EOF

aws cloudwatch put-dashboard \
  --dashboard-name LambdaPing \
  --dashboard-body file://dashboard.json
```

### Schedule Different Frequencies

Test more frequently:
```bash
# Update schedule to every minute
aws lambda update-function-configuration \
  --function-name LambdaPing \
  --environment "Variables={SCHEDULE_EXPRESSION=rate(1 minute)}"
```

Or using Terraform:
```hcl
schedule_expression = "rate(1 minute)"
```

## Performance Tuning

### Reduce Cold Start Impact

Enable provisioned concurrency:
```bash
aws lambda put-provisioned-concurrency-config \
  --function-name LambdaPing \
  --provisioned-concurrent-executions 2 \
  --qualifier $LATEST
```

### Increase Network Performance

Allocate more memory (includes more network bandwidth):
```bash
aws lambda update-function-configuration \
  --function-name LambdaPing \
  --memory-size 512
```

### Faster Measurements

Reduce ping count for quicker results:
```bash
aws lambda update-function-configuration \
  --function-name LambdaPing \
  --environment "Variables={PING_COUNT=1,TIMEOUT_SECONDS=2}"
```

## Cost Optimization

Current configuration costs approximately **$1-3/month**.

To reduce costs:

1. **Less frequent invocations**:
   ```hcl
   schedule_expression = "rate(15 minutes)"
   ```

2. **Reduce retention**:
   ```hcl
   log_retention_days = 3
   ```

3. **Lower memory**:
   ```hcl
   lambda_memory_size = 128
   ```

## Cleanup

### Terraform

```bash
cd terraform
terraform destroy
```

### CloudFormation

```bash
aws cloudformation delete-stack --stack-name LambdaPing
```

### Manual Cleanup

```bash
# Delete Lambda
aws lambda delete-function --function-name LambdaPing

# Delete DynamoDB
aws dynamodb delete-table --table-name LambdaPingRegistry

# Delete Schedules
aws scheduler list-schedules --name-prefix LambdaPing | \
  jq -r '.Schedules[].Name' | \
  xargs -I {} aws scheduler delete-schedule --name {}

# Delete security group
aws ec2 delete-security-group --group-id sg-YOUR_SG_ID
```

## Support

- **Documentation**: See [README.md](../README.md)
- **Troubleshooting**: See [troubleshooting.md](troubleshooting.md)
- **Multi-VPC Setup**: See [multi-vpc-deployment.md](multi-vpc-deployment.md)

## Sample Queries

### Average Latency by Hour

```
fields @timestamp, rtt_ms
| filter measurement_type = "network_latency" and success = true
| stats avg(rtt_ms) as avg_latency by bin(5m)
```

### Success Rate Over Time

```
fields @timestamp, success
| filter measurement_type = "network_latency"
| stats sum(success)/count(*)*100 as success_rate by bin(1h)
```

### Top 10 Slowest Connections

```
fields @timestamp, target_ip, rtt_ms
| filter measurement_type = "network_latency" and success = true
| sort rtt_ms desc
| limit 10
```

## Tips

1. **Wait 10-15 minutes** after deployment for meaningful data
2. **Check logs frequently** during initial setup
3. **Start with 2 instances** then scale up
4. **Use same subnet** for initial testing before multi-subnet
5. **Enable X-Ray tracing** for performance analysis:
   ```bash
   aws lambda update-function-configuration \
     --function-name LambdaPing \
     --tracing-config Mode=Active
   ```

## Success Indicators

✓ DynamoDB table has multiple recent registrations  
✓ Lambda executes without errors every 5 minutes  
✓ CloudWatch logs show latency measurements  
✓ Security groups allow UDP traffic  
✓ Query script returns measurement data  

Congratulations! You now have a working serverless network latency monitor! 🎉
