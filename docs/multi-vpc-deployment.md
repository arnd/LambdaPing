# Multi-VPC Deployment Guide

This guide explains how to deploy LambdaPing across multiple VPCs to measure inter-VPC latency using VPC peering.

## Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                         Region: us-east-1                       │
│                                                                 │
│  ┌──────────────────────────┐    ┌──────────────────────────┐ │
│  │      VPC A (10.0.0.0/16) │    │  VPC B (10.1.0.0/16)     │ │
│  │                          │    │                          │ │
│  │  ┌────────────────────┐  │    │  ┌────────────────────┐ │ │
│  │  │  Lambda Instance   │  │    │  │  Lambda Instance   │ │ │
│  │  │   (Subnet 10.0.1)  │◄─┼────┼─►│   (Subnet 10.1.1)  │ │ │
│  │  └────────────────────┘  │    │  └────────────────────┘ │ │
│  │           │              │    │           │              │ │
│  │           │              │    │           │              │ │
│  │  ┌────────────────────┐  │    │  ┌────────────────────┐ │ │
│  │  │  Lambda Instance   │  │    │  │  Lambda Instance   │ │ │
│  │  │   (Subnet 10.0.2)  │◄─┼────┼─►│   (Subnet 10.1.2)  │ │ │
│  │  └────────────────────┘  │    │  └────────────────────┘ │ │
│  └──────────────────────────┘    └──────────────────────────┘ │
│               │                            │                   │
│               └────────────┬───────────────┘                   │
│                            │                                   │
│                   ┌────────▼────────┐                          │
│                   │   DynamoDB      │                          │
│                   │ (Shared Table)  │                          │
│                   └─────────────────┘                          │
└─────────────────────────────────────────────────────────────────┘
```

## Prerequisites

1. Two or more VPCs in the same or different regions
2. Non-overlapping CIDR blocks for each VPC
3. VPC peering connections established
4. Route tables updated to allow traffic between VPCs
5. DNS resolution enabled for VPC peering (optional but recommended)

## Step 1: Set Up VPC Peering

### Create Peering Connection

```bash
# Create peering connection from VPC A to VPC B
aws ec2 create-vpc-peering-connection \
  --vpc-id vpc-aaaaaa \
  --peer-vpc-id vpc-bbbbbb \
  --peer-region us-east-1

# Accept the peering connection
PEERING_ID=pcx-xxxxxx
aws ec2 accept-vpc-peering-connection \
  --vpc-peering-connection-id $PEERING_ID
```

### Update Route Tables

```bash
# Add route in VPC A to VPC B
aws ec2 create-route \
  --route-table-id rtb-vpcA \
  --destination-cidr-block 10.1.0.0/16 \
  --vpc-peering-connection-id $PEERING_ID

# Add route in VPC B to VPC A
aws ec2 create-route \
  --route-table-id rtb-vpcB \
  --destination-cidr-block 10.0.0.0/16 \
  --vpc-peering-connection-id $PEERING_ID
```

### Verify Connectivity

```bash
# Test connectivity using an EC2 instance
# From VPC A, ping an instance in VPC B
ping 10.1.1.100
```

## Step 2: Deploy Shared DynamoDB Table

Deploy the DynamoDB table in one region that all Lambda instances will share:

```bash
aws dynamodb create-table \
  --table-name LambdaPingRegistry \
  --attribute-definitions \
    AttributeName=instance_id,AttributeType=S \
    AttributeName=timestamp,AttributeType=S \
    AttributeName=vpc_id,AttributeType=S \
  --key-schema \
    AttributeName=instance_id,KeyType=HASH \
    AttributeName=timestamp,KeyType=RANGE \
  --global-secondary-indexes \
    IndexName=VpcIndex,KeySchema=[{AttributeName=vpc_id,KeyType=HASH},{AttributeName=timestamp,KeyType=RANGE}],Projection={ProjectionType=ALL} \
  --billing-mode PAY_PER_REQUEST \
  --region us-east-1
```

## Step 3: Configure Security Groups

### VPC A Security Group

```bash
# Create security group for VPC A Lambda
SG_A=$(aws ec2 create-security-group \
  --group-name LambdaPing-VPC-A \
  --description "LambdaPing security group for VPC A" \
  --vpc-id vpc-aaaaaa \
  --output text)

# Allow outbound to everywhere
aws ec2 authorize-security-group-egress \
  --group-id $SG_A \
  --protocol -1 \
  --cidr 0.0.0.0/0

# Allow inbound UDP from VPC A
aws ec2 authorize-security-group-ingress \
  --group-id $SG_A \
  --protocol udp \
  --port 9000-9100 \
  --cidr 10.0.0.0/16

# Allow inbound UDP from VPC B (peered)
aws ec2 authorize-security-group-ingress \
  --group-id $SG_A \
  --protocol udp \
  --port 9000-9100 \
  --cidr 10.1.0.0/16
```

### VPC B Security Group

```bash
# Create security group for VPC B Lambda
SG_B=$(aws ec2 create-security-group \
  --group-name LambdaPing-VPC-B \
  --description "LambdaPing security group for VPC B" \
  --vpc-id vpc-bbbbbb \
  --output text)

# Allow outbound to everywhere
aws ec2 authorize-security-group-egress \
  --group-id $SG_B \
  --protocol -1 \
  --cidr 0.0.0.0/0

# Allow inbound UDP from VPC B
aws ec2 authorize-security-group-ingress \
  --group-id $SG_B \
  --protocol udp \
  --port 9000-9100 \
  --cidr 10.1.0.0/16

# Allow inbound UDP from VPC A (peered)
aws ec2 authorize-security-group-ingress \
  --group-id $SG_B \
  --protocol udp \
  --port 9000-9100 \
  --cidr 10.0.0.0/16
```

## Step 4: Deploy Lambda Functions Using Terraform

### VPC A Deployment

Create `terraform/vpc-a.tfvars`:

```hcl
aws_region           = "us-east-1"
dynamodb_table_name  = "LambdaPingRegistry"
lambda_function_name = "LambdaPing-VPC-A"

vpc_id              = "vpc-aaaaaa"
subnet_ids          = ["subnet-a1", "subnet-a2"]
vpc_cidr_block      = "10.0.0.0/16"
peer_vpc_cidr_blocks = ["10.1.0.0/16"]

create_security_group = true

enable_scheduler      = true
schedule_expression   = "rate(5 minutes)"
lambda_instance_count = 2

tags = {
  Project     = "LambdaPing"
  Environment = "production"
  VPC         = "A"
}
```

Deploy:

```bash
cd terraform
terraform workspace new vpc-a
terraform apply -var-file=vpc-a.tfvars
```

### VPC B Deployment

Create `terraform/vpc-b.tfvars`:

```hcl
aws_region           = "us-east-1"
dynamodb_table_name  = "LambdaPingRegistry"  # Same table
lambda_function_name = "LambdaPing-VPC-B"

vpc_id              = "vpc-bbbbbb"
subnet_ids          = ["subnet-b1", "subnet-b2"]
vpc_cidr_block      = "10.1.0.0/16"
peer_vpc_cidr_blocks = ["10.0.0.0/16"]

create_security_group = true

enable_scheduler      = true
schedule_expression   = "rate(5 minutes)"
lambda_instance_count = 2

tags = {
  Project     = "LambdaPing"
  Environment = "production"
  VPC         = "B"
}
```

Deploy:

```bash
terraform workspace new vpc-b
terraform apply -var-file=vpc-b.tfvars
```

## Step 5: Verify Deployment

### Check Lambda Functions

```bash
# List Lambda functions
aws lambda list-functions --query "Functions[?starts_with(FunctionName, 'LambdaPing')].FunctionName"

# Invoke VPC A instance
aws lambda invoke \
  --function-name LambdaPing-VPC-A \
  --payload '{}' \
  response-a.json

# Invoke VPC B instance
aws lambda invoke \
  --function-name LambdaPing-VPC-B \
  --payload '{}' \
  response-b.json

# Check responses
cat response-a.json | jq
cat response-b.json | jq
```

### Monitor Logs

```bash
# Tail logs from VPC A Lambda
aws logs tail /aws/lambda/LambdaPing-VPC-A --follow

# Tail logs from VPC B Lambda (in another terminal)
aws logs tail /aws/lambda/LambdaPing-VPC-B --follow
```

## Step 6: Query Inter-VPC Latency

### CloudWatch Insights Query

```
fields @timestamp, source_instance_id, target_instance_id, 
       source_vpc_id, target_vpc_id, rtt_ms
| filter measurement_type = "network_latency" and success = true
| parse @message /source_vpc_id: "(?<source_vpc_id>[^"]+)"/
| parse @message /target_vpc_id: "(?<target_vpc_id>[^"]+)"/
| stats avg(rtt_ms) as avg_latency, 
        min(rtt_ms) as min_latency, 
        max(rtt_ms) as max_latency,
        count() as measurements
  by source_vpc_id, target_vpc_id
```

### Export Results

```bash
# Export to CSV
./scripts/query_results.sh -t 24h | grep -A 1000 "Query Results" > latency_results.csv
```

## Advanced Scenarios

### Three or More VPCs

For complex topologies with multiple VPCs:

1. Create full mesh peering (every VPC peered with every other)
2. Update all route tables for all VPC pairs
3. Update all security groups to allow traffic from all peer VPC CIDRs
4. Deploy Lambda in each VPC with unique function name
5. All functions share the same DynamoDB table

Example security group rule for 3 VPCs:

```bash
# VPC A: Allow from VPC B and VPC C
aws ec2 authorize-security-group-ingress \
  --group-id $SG_A \
  --protocol udp \
  --port 9000-9100 \
  --cidr 10.1.0.0/16

aws ec2 authorize-security-group-ingress \
  --group-id $SG_A \
  --protocol udp \
  --port 9000-9100 \
  --cidr 10.2.0.0/16
```

### Transit Gateway Alternative

For large-scale deployments, consider using AWS Transit Gateway instead of VPC peering:

1. Create Transit Gateway
2. Attach all VPCs to Transit Gateway
3. Update route tables to route through Transit Gateway
4. Security groups need to allow from all VPC CIDRs
5. Deploy Lambda functions as above

### Cross-Region Deployment

For measuring latency across regions:

1. Set up inter-region VPC peering
2. Deploy DynamoDB global table or use DynamoDB replication
3. Deploy Lambda in each region pointing to local/global DynamoDB
4. Consider increased latency expectations (typically 50-200ms)

Example for cross-region:

```hcl
# us-east-1 deployment
aws_region = "us-east-1"
dynamodb_table_name = "LambdaPingRegistry"  # Global table

# us-west-2 deployment
aws_region = "us-west-2"
dynamodb_table_name = "LambdaPingRegistry"  # Same global table
```

## Troubleshooting

### No Inter-VPC Communication

1. **Verify peering status**:
   ```bash
   aws ec2 describe-vpc-peering-connections \
     --filters Name=status-code,Values=active
   ```

2. **Check route tables**:
   ```bash
   aws ec2 describe-route-tables \
     --route-table-ids rtb-xxxxx
   ```

3. **Test with EC2**:
   Deploy test EC2 instances in each VPC and verify connectivity before Lambda

### High Latency Between VPCs

- **Check AZ placement**: Ensure instances are in optimal Availability Zones
- **Network congestion**: Monitor VPC flow logs for packet loss
- **MTU issues**: Verify MTU settings match between VPCs
- **Peering limits**: Check if approaching VPC peering bandwidth limits

### Security Group Issues

```bash
# Test security group rules
aws ec2 describe-security-groups \
  --group-ids $SG_A $SG_B \
  --query 'SecurityGroups[*].[GroupId,IpPermissions]'
```

### DynamoDB Access Issues

Ensure Lambda execution role has permissions for DynamoDB:

```json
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
    }
  ]
}
```

## Cost Optimization

- **Reduce invocation frequency**: Use `rate(15 minutes)` instead of `rate(5 minutes)`
- **Use provisioned concurrency sparingly**: Only for critical measurements
- **Set DynamoDB TTL**: Automatically clean up old records
- **Regional endpoints**: Ensure DynamoDB VPC endpoints exist in each VPC

## Monitoring Dashboard

Create a CloudWatch dashboard showing:

1. **Latency by VPC pair** (line graph)
2. **Success rate by VPC** (bar chart)
3. **Lambda invocation count** (metric)
4. **DynamoDB read/write operations** (metric)
5. **VPC Data Transfer** (metric from VPC Flow Logs)

## Best Practices

1. **Tag everything**: Use consistent tagging for cost allocation
2. **Use workspaces**: Terraform workspaces for each VPC deployment
3. **Separate state files**: Keep Terraform state separate per VPC
4. **Document CIDR blocks**: Maintain a spreadsheet of all VPC CIDRs
5. **Automate testing**: Use AWS Lambda test events to verify connectivity
6. **Set up alerts**: CloudWatch alarms for high latency or failures
7. **Regular audits**: Periodically review security group rules and routes

## Example Results

Expected latency measurements:

- **Same VPC, same AZ**: 0.1-2 ms
- **Same VPC, different AZ**: 1-3 ms
- **Peered VPCs, same region**: 2-5 ms
- **Peered VPCs, different regions**: 50-200 ms (depends on distance)

Sample output:

```json
{
  "source_vpc": "vpc-aaaaaa",
  "target_vpc": "vpc-bbbbbb",
  "measurements": {
    "avg_latency": 3.2,
    "min_latency": 2.8,
    "max_latency": 4.1,
    "p95_latency": 3.9,
    "success_rate": 98.5
  }
}
```
