# Capstone IaC (Terraform)

Provisions: RDS MySQL, Secrets Manager secret, security groups, ALB + target group,
launch template, Auto Scaling group with target tracking.

Reuses lab resources (VPC, subnets, DB subnet group, instance profile, Example-LT) as inputs/data sources.

## Prerequisites
- Terraform >= 1.5
- Lab started; credentials from AWS Academy Lab Details
