# Capstone IaC (Terraform)

Provisions: RDS MySQL, Secrets Manager secret, security groups, ALB + target group,
launch template, Auto Scaling group with target tracking.

Reuses lab resources (VPC, subnets, DB subnet group, instance profile, Example-LT) as inputs/data sources.

## Prerequisites
- Terraform >= 1.5
- Lab started; credentials from AWS Academy Lab Details

1. Check your tools.
```bash
terraform version
aws --version
```
You need Terraform 1.5 or newer and the AWS CLI. The AWS CLI isn't strictly required to deploy, but we can use it to look up IDs and verify.

2. Create the project folder
