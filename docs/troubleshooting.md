# Troubleshooting Guide

## Common Issues and Solutions

### Issue 1: Lambda Function Returns "Failed to register instance"

**Symptoms:**
- Lambda returns 500 status code
- CloudWatch logs show "Failed to register instance" error
- No entries appear in DynamoDB table

**Possible Causes:**

1. **DynamoDB table doesn't exist**
   ```bash
   # Check if table exists
   aws dynamodb describe-table --table-name LambdaPingRegistry
   ```
   
   **Solution:** Deploy DynamoDB table using Terraform or CloudFormation

2. **Wrong table name in environment variable**
   ```bash
   # Check Lambda environment variables
   aws lambda get-function-configuration --function-name LambdaPing \
     --query 'Environment.Variables.DYNAMODB_TABLE_NAME'
   ```
   
   **Solution:** Update environment variable to match actual table name

3. **Insufficient IAM permissions**
   ```bash
   # Check Lambda execution role policies
   aws iam list-attached-role-policies --role-name LambdaPing-role
   aws iam list-role-policies --role-name LambdaPing-role
   ```
   
   **Solution:** Attach policy with `dynamodb:PutItem` permission

4. **VPC endpoint missing for DynamoDB**
   
   **Symptoms:** Timeouts accessing DynamoDB from Lambda
   
   ```bash
   # Check VPC endpoints
   aws ec2 describe-vpc-endpoints --filters Name=vpc-id,Values=vpc-xxxxx
   ```
   
   **Solution:** Create VPC endpoint for DynamoDB:
   ```bash
   aws ec2 create-vpc-endpoint \
     --vpc-id vpc-xxxxx \
     --service-name com.amazonaws.us-east-1.dynamodb \
     --route-table-ids rtb-xxxxx
   ```

### Issue 2: "No peer instances found"

**Symptoms:**
- Lambda completes successfully
- Returns message: "No peers to test"
- DynamoDB table is empty or has only one instance

**Possible Causes:**

1. **Only one Lambda instance running**
   
   **Solution:** Ensure multiple EventBridge schedules are active:
   ```bash
   aws scheduler list-schedules --name-prefix LambdaPing
   ```

2. **TTL expired all registrations**
   
   **Check:** Query DynamoDB directly:
   ```bash
   aws dynamodb scan --table-name LambdaPingRegistry
   ```
   
   **Solution:** Increase `REGISTRATION_TTL_MINUTES` environment variable

3. **Instances using different tables**
   
   **Check:** Verify all Lambda functions use same table name:
   ```bash
   for func in $(aws lambda list-functions --query "Functions[?starts_with(FunctionName, 'LambdaPing')].FunctionName" --output text); do
     echo "Function: $func"
     aws lambda get-function-configuration --function-name $func \
       --query 'Environment.Variables.DYNAMODB_TABLE_NAME'
   done
   ```

4. **Scheduler not triggering**
   
   **Check:** View recent executions:
   ```bash
   aws logs filter-log-events \
     --log-group-name /aws/lambda/LambdaPing \
     --start-time $(date -d '1 hour ago' +%s)000 \
     --query 'events[*].message' | head -20
   ```

### Issue 3: All UDP Communications Fail

**Symptoms:**
- All measurements show `"success": false`
- Error: "No response received"
- Registrations succeed but latency measurement fails

**Diagnostic Steps:**

1. **Check security group rules**
   ```bash
   # Get security groups attached to Lambda
   FUNCTION_CONFIG=$(aws lambda get-function-configuration --function-name LambdaPing)
   SG_IDS=$(echo $FUNCTION_CONFIG | jq -r '.VpcConfig.SecurityGroupIds[]')
   
   # Check ingress rules
   for sg in $SG_IDS; do
     echo "Security Group: $sg"
     aws ec2 describe-security-groups --group-ids $sg \
       --query 'SecurityGroups[*].IpPermissions'
   done
   ```
   
   **Solution:** Add UDP ingress rule:
   ```bash
   aws ec2 authorize-security-group-ingress \
     --group-id sg-xxxxx \
     --protocol udp \
     --port 9000-9100 \
     --cidr 10.0.0.0/16
   ```

2. **Check Network ACLs**
   ```bash
   # Find subnet's NACL
   SUBNET_ID=$(echo $FUNCTION_CONFIG | jq -r '.VpcConfig.SubnetIds[0]')
   NACL_ID=$(aws ec2 describe-network-acls \
     --filters Name=association.subnet-id,Values=$SUBNET_ID \
     --query 'NetworkAcls[0].NetworkAclId' --output text)
   
   # Check NACL rules
   aws ec2 describe-network-acls --network-acl-ids $NACL_ID
   ```
   
   **Solution:** Ensure NACL allows UDP traffic:
   ```bash
   # Allow inbound UDP
   aws ec2 create-network-acl-entry \
     --network-acl-id $NACL_ID \
     --rule-number 100 \
     --protocol udp \
     --port-range From=9000,To=9100 \
     --cidr-block 10.0.0.0/16 \
     --ingress
   
   # Allow outbound UDP
   aws ec2 create-network-acl-entry \
     --network-acl-id $NACL_ID \
     --rule-number 100 \
     --protocol udp \
     --port-range From=9000,To=9100 \
     --cidr-block 10.0.0.0/16 \
     --egress
   ```

3. **Check route tables**
   ```bash
   # Get route table for subnet
   RTB_ID=$(aws ec2 describe-route-tables \
     --filters Name=association.subnet-id,Values=$SUBNET_ID \
     --query 'RouteTables[0].RouteTableId' --output text)
   
   aws ec2 describe-route-tables --route-table-ids $RTB_ID
   ```
   
   **Solution:** Ensure routes exist for peer subnets/VPCs

4. **Socket binding issues**
   
   Check Lambda logs for socket errors:
   ```bash
   aws logs filter-log-events \
     --log-group-name /aws/lambda/LambdaPing \
     --filter-pattern "socket" \
     --start-time $(date -d '1 hour ago' +%s)000
   ```

### Issue 4: Lambda Timeouts

**Symptoms:**
- Lambda execution exceeds timeout
- CloudWatch shows "Task timed out after X seconds"
- Measurements incomplete

**Solutions:**

1. **Increase Lambda timeout**
   ```bash
   aws lambda update-function-configuration \
     --function-name LambdaPing \
     --timeout 120
   ```

2. **Reduce number of peers to test**
   
   Modify Lambda code to limit concurrent peer tests

3. **Reduce ping count**
   ```bash
   aws lambda update-function-configuration \
     --function-name LambdaPing \
     --environment "Variables={PING_COUNT=1,TIMEOUT_SECONDS=3}"
   ```

4. **Check ENI creation time**
   
   First invocation in VPC takes longer due to ENI creation
   
   **Solution:** Enable provisioned concurrency:
   ```bash
   aws lambda put-provisioned-concurrency-config \
     --function-name LambdaPing \
     --provisioned-concurrent-executions 2 \
     --qualifier $LATEST
   ```

### Issue 5: High Latency Measurements

**Symptoms:**
- RTT measurements higher than expected
- Inconsistent latency values
- P95 latency much higher than average

**Diagnostic Steps:**

1. **Check if Lambda cold starting**
   ```bash
   aws logs filter-log-events \
     --log-group-name /aws/lambda/LambdaPing \
     --filter-pattern "REPORT" \
     --start-time $(date -d '1 hour ago' +%s)000 | \
     grep "Init Duration"
   ```
   
   **Solution:** Use provisioned concurrency or increase invocation frequency

2. **Network congestion**
   
   Enable VPC Flow Logs:
   ```bash
   aws ec2 create-flow-logs \
     --resource-type VPC \
     --resource-ids vpc-xxxxx \
     --traffic-type ALL \
     --log-destination-type cloud-watch-logs \
     --log-group-name /aws/vpc/flowlogs
   ```
   
   Check for packet rejections/drops

3. **Cross-AZ latency**
   
   Check instance AZ placement:
   ```bash
   # Find Lambda ENIs and their AZs
   aws ec2 describe-network-interfaces \
     --filters "Name=description,Values=*Lambda*" \
     --query 'NetworkInterfaces[*].[NetworkInterfaceId,AvailabilityZone,PrivateIpAddress]'
   ```

4. **DynamoDB query latency**
   
   Enable X-Ray tracing:
   ```bash
   aws lambda update-function-configuration \
     --function-name LambdaPing \
     --tracing-config Mode=Active
   ```

### Issue 6: Permission Denied Errors

**Symptoms:**
- "An error occurred (AccessDeniedException)"
- Lambda cannot access DynamoDB or EC2 APIs

**Solutions:**

1. **Check Lambda execution role**
   ```bash
   ROLE_ARN=$(aws lambda get-function-configuration \
     --function-name LambdaPing \
     --query 'Role' --output text)
   
   # Get role name from ARN
   ROLE_NAME=$(basename $ROLE_ARN)
   
   # List attached policies
   aws iam list-attached-role-policies --role-name $ROLE_NAME
   aws iam list-role-policies --role-name $ROLE_NAME
   ```

2. **Add missing permissions**
   
   Create and attach policy:
   ```bash
   cat > lambda-policy.json <<EOF
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": [
           "dynamodb:PutItem",
           "dynamodb:GetItem",
           "dynamodb:Scan",
           "dynamodb:Query"
         ],
         "Resource": "arn:aws:dynamodb:*:*:table/LambdaPingRegistry*"
       },
       {
         "Effect": "Allow",
         "Action": [
           "ec2:DescribeNetworkInterfaces"
         ],
         "Resource": "*"
       }
     ]
   }
   EOF
   
   aws iam put-role-policy \
     --role-name $ROLE_NAME \
     --policy-name LambdaPingAccess \
     --policy-document file://lambda-policy.json
   ```

### Issue 7: CloudWatch Logs Not Appearing

**Symptoms:**
- Lambda executes but no logs in CloudWatch
- Log group exists but no log streams

**Solutions:**

1. **Check log group exists**
   ```bash
   aws logs describe-log-groups \
     --log-group-name-prefix /aws/lambda/LambdaPing
   ```

2. **Verify IAM permissions**
   
   Ensure role has CloudWatch Logs permissions:
   ```bash
   aws iam attach-role-policy \
     --role-name LambdaPing-role \
     --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
   ```

3. **Check VPC endpoint for CloudWatch Logs**
   
   If Lambda in VPC without NAT:
   ```bash
   aws ec2 create-vpc-endpoint \
     --vpc-id vpc-xxxxx \
     --service-name com.amazonaws.us-east-1.logs \
     --vpc-endpoint-type Interface \
     --subnet-ids subnet-xxxxx
   ```

### Issue 8: EventBridge Scheduler Not Triggering

**Symptoms:**
- No recent Lambda invocations
- Schedules show as enabled but not executing

**Diagnostic Steps:**

1. **Check schedule status**
   ```bash
   aws scheduler get-schedule --name LambdaPing-schedule-1
   ```

2. **Verify scheduler has permissions**
   ```bash
   # Get scheduler role
   SCHEDULER_ROLE=$(aws scheduler get-schedule \
     --name LambdaPing-schedule-1 \
     --query 'Target.RoleArn' --output text)
   
   # Check role policies
   aws iam list-attached-role-policies --role-name $(basename $SCHEDULER_ROLE)
   ```

3. **Check Lambda resource policy**
   ```bash
   aws lambda get-policy --function-name LambdaPing
   ```
   
   **Solution:** Add permission:
   ```bash
   aws lambda add-permission \
     --function-name LambdaPing \
     --statement-id AllowEventBridgeScheduler \
     --action lambda:InvokeFunction \
     --principal scheduler.amazonaws.com
   ```

4. **Test manual invocation**
   ```bash
   aws lambda invoke \
     --function-name LambdaPing \
     --payload '{}' \
     response.json
   ```

### Issue 9: DynamoDB Throttling

**Symptoms:**
- "ProvisionedThroughputExceededException"
- Intermittent registration failures
- High latency for DynamoDB operations

**Solutions:**

1. **Switch to on-demand billing**
   ```bash
   aws dynamodb update-table \
     --table-name LambdaPingRegistry \
     --billing-mode PAY_PER_REQUEST
   ```

2. **Increase provisioned capacity** (if using provisioned mode)
   ```bash
   aws dynamodb update-table \
     --table-name LambdaPingRegistry \
     --provisioned-throughput ReadCapacityUnits=10,WriteCapacityUnits=10
   ```

3. **Enable auto-scaling**
   ```bash
   aws application-autoscaling register-scalable-target \
     --service-namespace dynamodb \
     --resource-id table/LambdaPingRegistry \
     --scalable-dimension dynamodb:table:WriteCapacityUnits \
     --min-capacity 5 \
     --max-capacity 100
   ```

### Issue 10: Incorrect IP Address Detection

**Symptoms:**
- Lambda shows IP address as "0.0.0.0"
- Peer communication fails due to wrong IP

**Solutions:**

1. **Set VPC_ID and SUBNET_ID explicitly**
   ```bash
   aws lambda update-function-configuration \
     --function-name LambdaPing \
     --environment "Variables={VPC_ID=vpc-xxxxx,SUBNET_ID=subnet-xxxxx}"
   ```

2. **Check ENI creation**
   ```bash
   aws ec2 describe-network-interfaces \
     --filters "Name=description,Values=*Lambda*" \
     --query 'NetworkInterfaces[*].[NetworkInterfaceId,PrivateIpAddress,Status]'
   ```

3. **Increase Lambda memory**
   
   More memory = more network performance:
   ```bash
   aws lambda update-function-configuration \
     --function-name LambdaPing \
     --memory-size 512
   ```

## Debug Mode

To enable verbose logging, update Lambda code temporarily:

```python
import logging
logger.setLevel(logging.DEBUG)
```

Then check detailed logs:
```bash
aws logs tail /aws/lambda/LambdaPing --follow --format detailed
```

## Testing Connectivity Outside Lambda

Use EC2 instances to test basic connectivity:

```bash
# Launch test instance in same subnet
aws ec2 run-instances \
  --image-id ami-xxxxx \
  --instance-type t3.micro \
  --subnet-id subnet-xxxxx \
  --security-group-ids sg-xxxxx

# SSH to instance and test UDP
nc -u -l -p 9000  # On one instance
nc -u <peer-ip> 9000  # On another instance
```

## Support Resources

- AWS Lambda VPC Networking: https://docs.aws.amazon.com/lambda/latest/dg/configuration-vpc.html
- DynamoDB Troubleshooting: https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/Troubleshooting.html
- VPC Flow Logs: https://docs.aws.amazon.com/vpc/latest/userguide/flow-logs.html
- AWS Support: https://aws.amazon.com/support/

## Useful Commands Reference

```bash
# Get Lambda configuration
aws lambda get-function-configuration --function-name LambdaPing

# Update Lambda environment
aws lambda update-function-configuration \
  --function-name LambdaPing \
  --environment "Variables={KEY=value}"

# Test Lambda manually
aws lambda invoke --function-name LambdaPing out.json && cat out.json | jq

# Query DynamoDB
aws dynamodb scan --table-name LambdaPingRegistry

# Check recent executions
aws logs tail /aws/lambda/LambdaPing --since 1h

# Export logs
aws logs filter-log-events \
  --log-group-name /aws/lambda/LambdaPing \
  --start-time $(date -d '24 hours ago' +%s)000 > logs.txt
```
