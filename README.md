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
3. Create a .gitignore file first
This is so you don't accidentally commit any secrets
```
# Downloaded tools. Terraform re-downloads them, so no need to save them.
.terraform/

# Terraform's notebook of what it built. It contains your database password, so keep it private.
*.tfstate

# Automatic backup copies of that same notebook. Also private.
*.tfstate.*

# Your personal lab settings (like your VPC ID). Keep them on your computer only.
*.tfvars

# Error log from a Terraform crash. It might contain private info.
crash.log
```

4. Get credentials

Start the lab, open AWS Details, and copy the three credentials (access key, secret key, session token). Export them as environment variables in your terminal. They expire each session, so you'll repeat this every time you come back.

```bash
export AWS_ACCESS_KEY_ID="paste-here"
export AWS_SECRET_ACCESS_KEY="paste-here"
export AWS_SESSION_TOKEN="paste-here"
export AWS_DEFAULT_REGION="us-east-1"
```
Both Terraform and the AWS CLI can read these variables automatically, which is why no credentials appear in the code.

'export' makes the variable available to any program you start from that same terminal window.

Terraform and the AWS CLI are written to look for variables with these exact names. When you run terraform apply, Terraform checks the environment, finds all three, and uses them to log in to your lab account.

Confirm they work:

```bash
aws sts get-caller-identity
```

You should see an account ID and a role ARN containing something like voclabs. If you get an expired-token error, copy fresh credentials.

5. Look up the lab's existing resources

The assignment says to reference the pre-provisioned VPC and DB subnet group rather than recreate them, so we are going to need their identifiers.
