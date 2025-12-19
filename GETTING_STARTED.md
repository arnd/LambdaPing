# Getting Started with LambdaPing

Welcome! This guide will help you quickly deploy and use LambdaPing.

## What is LambdaPing?

LambdaPing is a serverless network latency measurement tool that uses AWS Lambda functions to measure UDP round-trip time between instances across VPCs and subnets.

## Prerequisites

- AWS Account
- AWS CLI configured
- Terraform OR CloudFormation access
- Existing VPC with subnets

## 5-Minute Quick Deploy

### Using Terraform (Recommended)

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars

# Edit terraform.tfvars with your VPC details:
# - vpc_id = "vpc-xxxxx"
# - subnet_ids = ["subnet-xxxxx", "subnet-yyyyy"]
# - vpc_cidr_block = "10.0.0.0/16"

terraform init
terraform apply  # Type 'yes' when prompted
```

### Using CloudFormation

```bash
cd cloudformation
cp parameters.json.example parameters.json

# Edit parameters.json with your VPC details

cd ..
./scripts/deploy_cloudformation.sh
```

## Verify Deployment

Wait 10-15 minutes for Lambda instances to run, then:

```bash
cd scripts
./query_results.sh -t 30m
```

You should see latency measurements between Lambda instances!

## What's Next?

1. **View Logs**: `aws logs tail /aws/lambda/LambdaPing --follow`
2. **Read Full Docs**: See [README.md](README.md)
3. **Multi-VPC Setup**: See [docs/multi-vpc-deployment.md](docs/multi-vpc-deployment.md)
4. **Troubleshooting**: See [docs/troubleshooting.md](docs/troubleshooting.md)

## Common First-Time Issues

**No peers found?** 
- Wait 10 minutes for scheduler to invoke multiple instances

**All measurements fail?**
- Check security group allows UDP port 9000-9100
- Verify subnet route tables

**Lambda timeouts?**
- Increase timeout: `aws lambda update-function-configuration --function-name LambdaPing --timeout 120`

## Clean Up

```bash
# Terraform
cd terraform && terraform destroy

# CloudFormation
aws cloudformation delete-stack --stack-name LambdaPing
```

## Support

See detailed documentation:
- [README.md](README.md) - Complete reference
- [docs/quickstart.md](docs/quickstart.md) - Detailed quick start
- [docs/troubleshooting.md](docs/troubleshooting.md) - Common issues

Happy measuring! 🎯
