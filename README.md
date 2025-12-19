# LambdaPing - Serverless Network Latency Measurement Tool

A complete serverless network latency measurement and connectivity tool that uses AWS Lambda functions with UDP hole punching to measure network latency between instances across VPCs and subnets.

## Architecture Overview

### Components

1. **VPC-enabled Lambda Function (Python)**
   - Registers itself in DynamoDB service discovery registry
   - Discovers peer Lambda instances through DynamoDB queries
   - Implements UDP-based communication with firewall hole punching
   - Measures round-trip latency to peer instances
   - Logs structured results to CloudWatch

2. **DynamoDB Service Discovery Registry**
   - Stores instance registration information (instance ID, VPC ID, subnet ID, private IP)
   - TTL-based automatic cleanup of stale registrations
   - Global Secondary Index for VPC-based queries

3. **Infrastructure as Code**
   - Terraform templates for automated deployment
   - CloudFormation templates as alternative deployment option
   - Configurable for single or multi-VPC scenarios

4. **EventBridge Scheduler**
   - Invokes Lambda instances simultaneously on a schedule
   - Configurable frequency and instance count

5. **CloudWatch Integration**
   - Structured JSON logging for latency measurements
   - Query and analysis capabilities via CloudWatch Insights

### How It Works

```
┌─────────────────────────────────────────────────────────────────┐
│                    EventBridge Scheduler                        │
│          Triggers multiple Lambda instances periodically        │
└────────────┬────────────────────────────────┬───────────────────┘
             │                                │
             ▼                                ▼
    ┌────────────────┐                ┌────────────────┐
    │ Lambda Instance│                │ Lambda Instance│
    │      (VPC A)   │                │      (VPC B)   │
    └────────┬───────┘                └───────┬────────┘
             │                                │
             │     1. Register in DynamoDB    │
             └────────────┬───────────────────┘
                          ▼
                 ┌─────────────────┐
                 │    DynamoDB     │
                 │ Service Registry│
                 └────────┬────────┘
                          │
             2. Discover peers
                          │
             ┌────────────┴────────────┐
             ▼                         ▼
    ┌────────────────┐        ┌────────────────┐
    │ Lambda Instance│◄──────►│ Lambda Instance│
    │    (Subnet 1)  │  UDP   │    (Subnet 2)  │
    └────────┬───────┘  Ping  └───────┬────────┘
             │                         │
             │  3. Measure Latency     │
             │                         │
             └────────────┬────────────┘
                          ▼
                 ┌─────────────────┐
                 │  CloudWatch     │
                 │  Logs (JSON)    │
                 └─────────────────┘
```

### UDP Hole Punching Process

1. **Initial Registration**: Each Lambda instance binds to a UDP socket and registers its private IP
2. **Peer Discovery**: Queries DynamoDB to find other active instances
3. **Hole Punching**: Sends initial UDP packets to establish NAT/firewall mappings
4. **Bidirectional Communication**: Both sides send packets to establish connectivity
5. **Latency Measurement**: Sends PING packets with timestamps and measures round-trip time
6. **Response Handling**: Receives PONG responses and calculates average latency

## Prerequisites

- AWS Account with appropriate permissions
- AWS CLI configured with credentials
- Terraform >= 1.0 (if using Terraform deployment) OR CloudFormation access
- Python 3.11 runtime (for local testing)
- VPC with subnets and appropriate routing (for VPC deployment)
- VPC peering configured (for multi-VPC scenarios)

## Deployment Instructions

### Option 1: Terraform Deployment

#### Single VPC Deployment

1. **Configure variables**:
   ```bash
   cd terraform
   cp terraform.tfvars.example terraform.tfvars
   ```

2. **Edit `terraform.tfvars`**:
   ```hcl
   aws_region           = "us-east-1"
   vpc_id              = "vpc-0123456789abcdef0"
   subnet_ids          = ["subnet-abc123", "subnet-def456"]
   vpc_cidr_block      = "10.0.0.0/16"
   lambda_instance_count = 2
   ```

3. **Deploy**:
   ```bash
   cd ..
   ./scripts/deploy_terraform.sh
   ```

#### Multi-VPC Deployment

For testing latency across VPC peering connections:

1. **Set up VPC peering** between VPCs
2. **Update route tables** to allow traffic between VPCs
3. **Configure Terraform variables**:
   ```hcl
   peer_vpc_cidr_blocks = ["10.1.0.0/16", "10.2.0.0/16"]
   ```

4. **Deploy in each VPC**:
   ```bash
   # Deploy to VPC 1
   terraform workspace new vpc1
   terraform apply -var="vpc_id=vpc-111" -var="subnet_ids=[\"subnet-111\"]"
   
   # Deploy to VPC 2
   terraform workspace new vpc2
   terraform apply -var="vpc_id=vpc-222" -var="subnet_ids=[\"subnet-222\"]"
   ```

### Option 2: CloudFormation Deployment

1. **Configure parameters**:
   ```bash
   cd cloudformation
   cp parameters.json.example parameters.json
   ```

2. **Edit `parameters.json`** with your VPC and subnet information

3. **Deploy**:
   ```bash
   cd ..
   ./scripts/deploy_cloudformation.sh
   ```

### Manual Deployment Steps

If you prefer manual deployment:

1. **Create DynamoDB table**:
   ```bash
   aws dynamodb create-table \
     --table-name LambdaPingRegistry \
     --attribute-definitions \
       AttributeName=instance_id,AttributeType=S \
       AttributeName=timestamp,AttributeType=S \
     --key-schema \
       AttributeName=instance_id,KeyType=HASH \
       AttributeName=timestamp,KeyType=RANGE \
     --billing-mode PAY_PER_REQUEST
   ```

2. **Package and deploy Lambda**:
   ```bash
   zip -r lambda_function.zip lambda_function.py requirements.txt
   
   aws lambda create-function \
     --function-name LambdaPing \
     --runtime python3.11 \
     --role arn:aws:iam::ACCOUNT_ID:role/LambdaPingRole \
     --handler lambda_function.lambda_handler \
     --zip-file fileb://lambda_function.zip \
     --timeout 60 \
     --memory-size 256 \
     --vpc-config SubnetIds=subnet-xxx,SecurityGroupIds=sg-xxx
   ```

3. **Create EventBridge Scheduler rules** to invoke Lambda instances

## Configuration Parameters

### Lambda Environment Variables

| Variable | Description | Default |
|----------|-------------|---------|
| `DYNAMODB_TABLE_NAME` | DynamoDB table name for service registry | `LambdaPingRegistry` |
| `UDP_PORT_BASE` | Base UDP port for communication | `9000` |
| `TIMEOUT_SECONDS` | UDP communication timeout | `5` |
| `PING_COUNT` | Number of ping packets per test | `3` |
| `REGISTRATION_TTL_MINUTES` | TTL for instance registrations | `10` |
| `VPC_ID` | VPC ID (optional, auto-detected) | - |
| `SUBNET_ID` | Subnet ID (optional, auto-detected) | - |

### Terraform Variables

| Variable | Description | Default |
|----------|-------------|---------|
| `aws_region` | AWS region | `us-east-1` |
| `vpc_id` | VPC ID for Lambda deployment | - |
| `subnet_ids` | List of subnet IDs | `[]` |
| `vpc_cidr_block` | VPC CIDR for security group rules | `10.0.0.0/16` |
| `peer_vpc_cidr_blocks` | Peered VPC CIDRs | `[]` |
| `schedule_expression` | EventBridge schedule | `rate(5 minutes)` |
| `lambda_instance_count` | Number of instances to invoke | `2` |

### Security Group Requirements

The Lambda security group must allow:
- **Outbound**: All traffic (for AWS API calls and peer communication)
- **Inbound UDP**: Port range `9000-9100` from VPC CIDR and peer VPC CIDRs

## Querying and Analyzing Results

### Using the Query Script

```bash
# Query last 30 minutes (default)
./scripts/query_results.sh

# Query last hour
./scripts/query_results.sh -t 1h

# Show summary statistics only
./scripts/query_results.sh -s

# Show only failed measurements
./scripts/query_results.sh -f -t 2h

# Custom log group
./scripts/query_results.sh -l /aws/lambda/MyLambdaPing -t 24h
```

### Manual CloudWatch Insights Queries

#### All Latency Measurements
```
fields @timestamp, source_instance_id, target_instance_id, target_ip, success, rtt_ms
| filter measurement_type = "network_latency"
| sort @timestamp desc
```

#### Summary Statistics
```
fields @timestamp, success, rtt_ms
| filter measurement_type = "network_latency"
| stats count() as total,
        sum(success) as successful,
        avg(rtt_ms) as avg_latency,
        min(rtt_ms) as min_latency,
        max(rtt_ms) as max_latency,
        pct(rtt_ms, 50) as p50_latency,
        pct(rtt_ms, 95) as p95_latency,
        pct(rtt_ms, 99) as p99_latency
```

#### Failed Measurements
```
fields @timestamp, source_instance_id, target_instance_id, error
| filter measurement_type = "network_latency" and success = false
| sort @timestamp desc
```

#### Latency by VPC/Subnet Pair
```
fields @timestamp, rtt_ms
| filter measurement_type = "network_latency" and success = true
| stats avg(rtt_ms) as avg_latency by source_subnet_id, target_subnet_id
```

### Using AWS CLI

```bash
# Tail logs in real-time
aws logs tail /aws/lambda/LambdaPing --follow

# Get recent log events
aws logs filter-log-events \
  --log-group-name /aws/lambda/LambdaPing \
  --filter-pattern "measurement_type"

# Export to CSV
aws logs get-query-results --query-id QUERY_ID --output json | \
  jq -r '.results[] | @csv'
```

## Testing and Validation

### Manual Lambda Invocation

```bash
# Invoke function manually
aws lambda invoke \
  --function-name LambdaPing \
  --payload '{}' \
  response.json

# View response
cat response.json | jq
```

### Expected Output Format

Successful measurement:
```json
{
  "measurement_type": "network_latency",
  "timestamp": "2025-12-19T13:00:00.000Z",
  "source_instance_id": "abc-123-def",
  "target_instance_id": "xyz-789-uvw",
  "target_ip": "10.0.1.50",
  "success": true,
  "rtt_ms": 2.45,
  "error": null
}
```

Failed measurement:
```json
{
  "measurement_type": "network_latency",
  "timestamp": "2025-12-19T13:00:00.000Z",
  "source_instance_id": "abc-123-def",
  "target_instance_id": "xyz-789-uvw",
  "target_ip": "10.0.2.75",
  "success": false,
  "rtt_ms": null,
  "error": "No response received"
}
```

## Edge Cases and Error Handling

### Instance Registration Failures

**Symptom**: Lambda returns 500 error with "Failed to register instance"

**Causes**:
- DynamoDB table doesn't exist or wrong name
- Insufficient IAM permissions for DynamoDB
- Network issues reaching DynamoDB endpoint

**Solutions**:
- Verify DynamoDB table name in environment variables
- Check IAM role has `dynamodb:PutItem` permission
- Ensure Lambda has VPC endpoint for DynamoDB or NAT gateway

### Peer Discovery Timeouts

**Symptom**: "No peer instances found" in logs

**Causes**:
- No other Lambda instances have registered recently
- DynamoDB TTL expired registrations
- Instances registering in different tables

**Solutions**:
- Ensure multiple scheduler rules are invoking Lambda
- Increase `REGISTRATION_TTL_MINUTES`
- Verify all instances use same `DYNAMODB_TABLE_NAME`

### UDP Communication Failures

**Symptom**: All measurements show `success: false` with "No response received"

**Causes**:
- Security group blocking UDP traffic
- No route between subnets/VPCs
- NAT type incompatible with hole punching
- Lambda instances timing out before completing communication

**Solutions**:
- Verify security group allows UDP port 9000-9100
- Check VPC route tables and peering connections
- Ensure NACL rules allow UDP traffic
- Increase Lambda timeout if needed
- Check ENI (Elastic Network Interface) limits

### Clock Synchronization

**Issue**: Time skew between Lambda instances can affect latency measurements

**Mitigation**: The implementation uses local send/receive timestamps for RTT calculation, which eliminates clock synchronization issues. The `rtt_ms` is calculated as `(local_recv_time - local_send_time) * 1000`, not relying on remote timestamps.

### Network Address Translation (NAT)

**Issue**: Symmetric NAT can prevent UDP hole punching

**Indicators**:
- Consistent communication failures
- Works in some subnet pairs but not others

**Troubleshooting**:
```bash
# Check Lambda ENI details
aws ec2 describe-network-interfaces \
  --filters "Name=description,Values=*Lambda*" \
  --query 'NetworkInterfaces[*].[NetworkInterfaceId,PrivateIpAddress,SubnetId]'
```

## Updating Lambda Code

After making changes to `lambda_function.py`:

```bash
./scripts/update_lambda.sh
```

Or manually:
```bash
zip -r lambda_function.zip lambda_function.py requirements.txt
aws lambda update-function-code \
  --function-name LambdaPing \
  --zip-file fileb://lambda_function.zip
```

## Monitoring and Troubleshooting

### CloudWatch Metrics

Create custom CloudWatch dashboard:
1. Go to CloudWatch → Dashboards
2. Create dashboard with widgets for:
   - Lambda invocations
   - Lambda errors
   - Lambda duration
   - DynamoDB read/write capacity

### Common Issues

#### Lambda Cold Starts
- **Impact**: First invocation slower, may timeout
- **Solution**: Enable provisioned concurrency or increase timeout

#### VPC Endpoint Required
- **Symptom**: Timeouts accessing DynamoDB
- **Solution**: Create VPC endpoint for DynamoDB service

#### ENI Limits
- **Symptom**: Lambda fails to create network interface
- **Solution**: Request ENI limit increase from AWS

#### Security Group Self-Reference
For instances in same security group to communicate:
```bash
aws ec2 authorize-security-group-ingress \
  --group-id sg-xxx \
  --protocol udp \
  --port 9000-9100 \
  --source-group sg-xxx
```

## Cost Considerations

- **Lambda**: Pay per invocation and duration
  - Example: 2 instances × 12 invocations/hour × 2 seconds = ~$0.01/day
- **DynamoDB**: Pay-per-request pricing
  - Example: ~100 reads+writes/hour = ~$0.01/day
- **CloudWatch Logs**: Pay per GB ingested
  - Example: ~10 MB/day = ~$0.01/day
- **EventBridge Scheduler**: Free for first million invocations

**Estimated monthly cost**: $1-5 for typical usage

## Security Best Practices

1. **IAM Least Privilege**: Grant only necessary permissions
2. **VPC Security Groups**: Restrict UDP ports to specific CIDR blocks
3. **Encryption**: Enable DynamoDB encryption at rest
4. **Secrets Management**: Use AWS Secrets Manager for sensitive configs
5. **Audit Logging**: Enable CloudTrail for API call auditing
6. **Network Isolation**: Use private subnets with NAT gateway

## Performance Optimization

1. **Lambda Memory**: Increase to 512MB for better network performance
2. **Concurrent Executions**: Set reserved concurrency to prevent throttling
3. **DynamoDB Caching**: Consider DAX for high-frequency queries
4. **Batch Operations**: Process multiple peers in parallel
5. **Connection Reuse**: Keep UDP socket open across invocations (if using warm starts)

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
# Delete Lambda function
aws lambda delete-function --function-name LambdaPing

# Delete DynamoDB table
aws dynamodb delete-table --table-name LambdaPingRegistry

# Delete EventBridge schedules
aws scheduler delete-schedule --name LambdaPing-schedule-1
aws scheduler delete-schedule --name LambdaPing-schedule-2

# Delete IAM roles and policies
aws iam delete-role --role-name LambdaPing-role
```

## Future Enhancements

- [ ] Support for TCP connectivity testing
- [ ] Integration with AWS Network Manager
- [ ] Automated alerting on high latency or failures
- [ ] Web dashboard for real-time visualization
- [ ] IPv6 support
- [ ] Multi-region deployment automation
- [ ] Historical trend analysis and reporting
- [ ] Integration with AWS Transit Gateway

## Contributing

Contributions are welcome! Please ensure:
- Code follows PEP 8 style guidelines
- Include tests for new features
- Update documentation for any changes
- Handle errors gracefully with appropriate logging

## License

This project is provided as-is for educational and operational purposes.

## Support

For issues and questions:
1. Check CloudWatch logs for detailed error messages
2. Review security group and route table configurations
3. Verify IAM permissions
4. Consult AWS Lambda VPC documentation
5. Test with manual invocations before scheduled runs

## References

- [AWS Lambda VPC Configuration](https://docs.aws.amazon.com/lambda/latest/dg/configuration-vpc.html)
- [DynamoDB Time To Live (TTL)](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/TTL.html)
- [EventBridge Scheduler](https://docs.aws.amazon.com/scheduler/latest/UserGuide/what-is-scheduler.html)
- [UDP Hole Punching Techniques](https://en.wikipedia.org/wiki/UDP_hole_punching)
- [CloudWatch Logs Insights](https://docs.aws.amazon.com/AmazonCloudWatch/latest/logs/AnalyzingLogData.html)
