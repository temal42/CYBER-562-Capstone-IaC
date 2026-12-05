# Capstone IaC (Terraform)

Provisions: RDS MySQL with an RDS-managed Secrets Manager password, an app connection
secret, security groups, ALB + target group, launch template, Auto Scaling group with
target tracking, and a private SSM admin host.

Reuses lab resources (VPC, subnets, DB subnet group, instance profile, Project-LT) as inputs/data sources.

## How the pieces fit together

```
Internet --> ALB (public subnets) --> Web servers in Auto Scaling group (private subnets) --> RDS MySQL (database subnets)
                                              |
                                              +--> Secrets Manager (RDS-managed password + app connection secret)
```

- The ALB is the only internet-facing resource; admin access uses Systems Manager.
- Web servers accept traffic only from the load balancer.
- The database accepts traffic only from the web servers.

## Prerequisites
- Terraform >= 1.5
- Lab started; credentials from AWS Academy Lab Details

---

# Part 1: Setup

## 1. Check your tools
```bash
terraform version
aws --version
```
You need Terraform 1.5 or newer and the AWS CLI. The AWS CLI isn't strictly required to deploy, but we use it to look up IDs and verify.

## 2. Create the project folder
```bash
mkdir capstone-iac && cd capstone-iac
```
Terraform reads every `.tf` file in the folder together, so we can split the code into several files is only for readability.

## 3. Create a .gitignore file first
Don't accidentally commit any secrets :).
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

## 4. Get credentials

Start the lab, open AWS Details, and copy the three credentials (access key, secret key, session token). Export them as environment variables in your terminal. They expire each session, so you'll repeat this every time you come back.

```bash
export AWS_ACCESS_KEY_ID="paste-here"
export AWS_SECRET_ACCESS_KEY="paste-here"
export AWS_SESSION_TOKEN="paste-here"
export AWS_DEFAULT_REGION="us-east-1"
```

Windows PowerShell uses a different syntax:
```powershell
$env:AWS_ACCESS_KEY_ID="paste-here"
$env:AWS_SECRET_ACCESS_KEY="paste-here"
$env:AWS_SESSION_TOKEN="paste-here"
$env:AWS_DEFAULT_REGION="us-east-1"
```

Both Terraform and the AWS CLI read these variables automatically, which is why no credentials appear in the code. `export` makes the variable available to any program you start from that same terminal window, and the variables disappear when you close it.

Confirm they work:
```bash
aws sts get-caller-identity
```
You should see an account ID and a role ARN containing something like `voclabs`. If you get an expired-token error, copy fresh credentials.

## 5. Look up the lab's existing resources

The assignment says to reference the pre-provisioned VPC and DB subnet group rather than recreate them, so we need their identifiers. These commands only read information; they don't change anything.

```bash
# VPC ID
aws ec2 describe-vpcs \
  --query 'Vpcs[].[VpcId,Tags[?Key==`Name`]|[0].Value]' --output table

# Subnets (note which are public, private app, and database pairs)
aws ec2 describe-subnets --filters Name=vpc-id,Values=<vpc-id> \
  --query 'Subnets[].[SubnetId,AvailabilityZone,CidrBlock,Tags[?Key==`Name`]|[0].Value]' \
  --output table

# DB subnet group name
aws rds describe-db-subnet-groups --query 'DBSubnetGroups[].DBSubnetGroupName'
```

Replace `<vpc-id>` in the second command with the ID from the first.

Write down which subnet IDs are the **public pair**, the **private app pair**, and the **database pair**. If the Name tags don't make it obvious, check the console (VPC > Subnets > Route table): a public subnet has a route to an Internet Gateway.

Also look up the launch template and instance profile names:
```bash
aws ec2 describe-launch-templates --query 'LaunchTemplates[].LaunchTemplateName'
aws iam list-instance-profiles --query 'InstanceProfiles[].InstanceProfileName'
```
The assignment calls its template `Example-LT`; this active lab provides `Project-LT` and `Inventory-App-Role`.

## 6. Write the Terraform: variables.tf (the inputs)

```hcl
variable "region" {
  type    = string
  default = "us-east-1"
}

variable "vpc_id" {
  type        = string
  description = "Lab VPC ID (pre-provisioned, not created here)"
}

variable "db_subnet_group_name" {
  type        = string
  description = "Pre-provisioned DB subnet group (the lab's private database subnets)"
}

variable "secret_name" {
  type        = string
  default     = "Mydbsecret"
  description = "Secrets Manager secret name. Must match what the PHP app expects."
}

variable "db_username" {
  type    = string
  default = "admin"
}

variable "db_name" {
  type    = string
  default = "countries"
}

variable "db_instance_class" {
  type    = string
  default = "db.t3.micro"
}
```

Variables with no default (`vpc_id`, `db_subnet_group_name`) must be supplied. Everything else has a default you can override.

## 7. terraform.tfvars: your actual values

```hcl
vpc_id               = "vpc-xxxxxxxx"
db_subnet_group_name = "your-db-subnet-group"
```

Fill these in from step 5. This file is git-ignored, so it stays on your computer.

## 8. main.tf, section 1: provider setup

```hcl
terraform {
  required_version = ">= 1.5"
  required_providers {
    aws    = { source = "hashicorp/aws", version = "~> 5.0" }
  }
}

provider "aws" {
  region = var.region
}
```

- The `aws` provider has no credentials in it because it picks them up from your environment variables.
- RDS generates and manages its master password in Secrets Manager.

## 9. main.tf, section 2: IAM design (comments only)

```hcl
# IAM DESIGN
#
# The lab doesn't let me create IAM roles or users, so I reuse the role the
# lab already provides. With full access, I would set up the following:
#
# 1. A role for the web servers
#    - It can read ONLY the database secret, nothing else in the account.
#      (Giving the minimum permissions needed is called "least privilege".)
#    - Administrators use Systems Manager to reach a private admin host.
#
# 2. Separate roles for people
#    - Admin: full control, but must use MFA (a second login code).
#    - Deployer: can only run this Terraform code.
#    - Auditor: can look at things but not change them.
#    - Everyone logs in through single sign-on, with no permanent
#      passwords or access keys that could leak.
#
# 3. Guardrails on the deployer
#    - Limits on what the deployer can do, and account-wide rules that stop
#      anyone from turning off security logging (CloudTrail, GuardDuty) or
#      using regions we don't need.
#
# 4. A locked encryption key
#    - The key that protects the secret and the database can only be used
#      by the web servers' role.
```

---

# Part 2: Step 1 of the lab, the database

## 10. main.tf, section 3: security groups

```hcl
# App servers' security group. Step 3 adds the rules that let the load balancer
# (and the private admin host) reach it. It must exist now so the DB can reference it.
resource "aws_security_group" "app" {
  name_prefix = "capstone-app-"
  description = "App servers"
  vpc_id      = var.vpc_id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle { create_before_destroy = true }
}

# Database security group: MySQL only from the app servers
resource "aws_security_group" "db" {
  name_prefix = "capstone-db-"
  description = "MySQL only from the app servers"
  vpc_id      = var.vpc_id

  ingress {
    description     = "MySQL from app SG only"
    from_port       = 3306
    to_port         = 3306
    protocol        = "tcp"
    security_groups = [aws_security_group.app.id]
  }

  lifecycle { create_before_destroy = true }
}
```

- **App SG:** the firewall for the web servers. It allows traffic out so they can install software and reach the database and Secrets Manager.
- **DB SG:** the firewall for the database. It accepts MySQL (port 3306) only from servers in the App SG, so nothing else can connect. It has no outbound rules, since a database only answers requests.
- **Build order:** the DB SG points to the App SG, so Terraform creates the App SG first.
- **Naming:** `name_prefix` and `create_before_destroy` let Terraform replace a group without a name clash.

## 11. main.tf, section 4: let RDS manage the master password

RDS generates the master password and stores it in a Secrets Manager secret
associated with the DB instance. Terraform does not set a literal `password`.

## 12. main.tf, section 5: the RDS instance

```hcl
resource "aws_db_instance" "main" {
  identifier             = "capstone-mysql"
  engine                 = "mysql"
  instance_class         = var.db_instance_class
  allocated_storage      = 20
  db_name                = var.db_name
  username               = var.db_username
  manage_master_user_password = true
  db_subnet_group_name   = var.db_subnet_group_name
  vpc_security_group_ids = [aws_security_group.db.id]

  publicly_accessible     = false
  storage_encrypted       = true
  multi_az                = false
  backup_retention_period = 0
  skip_final_snapshot     = true
  deletion_protection     = false
}
```

- `engine = "mysql"`, `db_name = "countries"`: required by the lab.
- `db.t3.micro`, 20 GB, `multi_az = false`, `backup_retention_period = 0`: smallest and cheapest, to protect your lab budget. Production would use Multi-AZ and backups.
- `db_subnet_group_name`: the lab's group, which places the database in its private subnets.
- `publicly_accessible = false`: no internet route to the database.
- `storage_encrypted = true`: encryption at rest.
- `skip_final_snapshot` and `deletion_protection = false`: lab-only settings so `terraform destroy` works cleanly.
- Extra features (Performance Insights, enhanced monitoring, read replicas) are left off on purpose, because the lab warns they can cost money.

After the DB resource, read the RDS-managed secret version:

```hcl
data "aws_secretsmanager_secret_version" "rds_master" {
  secret_id  = one(aws_db_instance.main.master_user_secret[*].secret_arn)
  depends_on = [aws_db_instance.main]
}
```

## 13. main.tf, section 6: the secret

```hcl
resource "aws_secretsmanager_secret" "db" {
  name                    = var.secret_name
  description             = "Capstone DB connection info"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "db" {
  secret_id = aws_secretsmanager_secret.db.id
  secret_string = jsonencode({
    username  = var.db_username
    user_name = var.db_username
    password  = jsondecode(data.aws_secretsmanager_secret_version.rds_master.secret_string).password
    host      = aws_db_instance.main.address
    port      = aws_db_instance.main.port
    db        = var.db_name
    dbname    = var.db_name
    engine    = "mysql"
  })
}
```

- RDS owns its master credential secret. The separate `Mydbsecret` connection secret
  mirrors that generated password and adds the database endpoint and name. Confirm the
  PHP app's exact secret field names before relying on database queries.
- `host` comes from the RDS instance, so Terraform builds the app secret after the database exists.
- `recovery_window_in_days = 0` deletes the secret immediately on destroy. Otherwise AWS holds the name for days and a redeploy fails with "scheduled for deletion." Lab-only setting.
- The app secret is named `Mydbsecret`; the RDS-managed secret is separate and AWS controls its name.

## 14. Deploy the database and verify (checkpoint)

Add a small outputs block to `main.tf`:
```hcl
output "db_endpoint" {
  value = aws_db_instance.main.address
}

output "secret_arn" {
  value = aws_secretsmanager_secret.db.arn
}
```
(The password is never output, since it would print in your terminal.)

Run:
```bash
terraform fmt        # tidies formatting
terraform init       # downloads the AWS provider
terraform validate   # checks syntax
terraform plan       # preview: read it before applying
terraform apply      # type "yes" to confirm
```
RDS takes about 5-10 minutes. If you see `AccessDenied` on a specific action, that's a lab restriction; note the action and the error for your design summary.

Verify:
```bash
aws rds describe-db-instances --db-instance-identifier capstone-mysql \
  --query 'DBInstances[0].[DBInstanceStatus,PubliclyAccessible,StorageEncrypted,DBName]'
```
Expect `available`, `false`, `true`, and `countries`.

Confirm RDS itself is managing the master password:
```bash
aws rds describe-db-instances --db-instance-identifier capstone-mysql \
  --query 'DBInstances[0].MasterUserSecret.SecretArn' --output text
```
This should return the ARN of the RDS-managed secret.

```bash
aws secretsmanager describe-secret --secret-id Mydbsecret --query Name
```
This confirms the secret exists without printing the password. In the console, check **EC2 > Security Groups** that the DB group's only inbound rule is 3306 from the app SG. **Take screenshots for your presentation.**

---

# Part 3: Step 2 of the lab, the Application Load Balancer

An ALB (Application Load Balancer) is the single public front door. It spreads web traffic across your servers and stops sending traffic to any server that fails its health check.

## 15. Add variables (append to variables.tf)

```hcl
variable "public_subnet_ids" {
  type        = list(string)
  description = "The pair of PUBLIC subnets (the ALB goes here)"
}
```
Add the value to `terraform.tfvars`:
```hcl
public_subnet_ids = ["subnet-aaa", "subnet-bbb"]
```
The lab requires at least two Availability Zones, so use two subnets in different zones.

## 16. main.tf: security group for the ALB

```hcl
resource "aws_security_group" "alb" {
  name_prefix = "capstone-alb-"
  description = "Public HTTP to the load balancer"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTP from anywhere (lab does not require HTTPS)"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle { create_before_destroy = true }
}
```
This is the only place in the design that accepts traffic from the whole internet, because the lab says the website is public.

## 17. main.tf: let the ALB reach the app servers

Replace your `aws_security_group.app` block from step 10 with this version (it adds two ingress rules):

```hcl
resource "aws_security_group" "app" {
  name_prefix = "capstone-app-"
  description = "App servers: HTTP only from the ALB, SSH only from private admin host"
  vpc_id      = var.vpc_id

  ingress {
    description     = "HTTP from ALB only"
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  ingress {
    description     = "SSH from admin bastion only"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.bastion.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle { create_before_destroy = true }
}
```
- The web servers accept web traffic **only from the ALB**, so nobody can reach them directly.
- App servers accept SSH only from the private admin host security group. Reach the admin host through Systems Manager.
- The existing Academy key pair (`vockey`) remains configured for SSH access; keep its private `.pem` file on your computer and never commit or share it.

## 18. main.tf: ALB, target group, and listener

```hcl
resource "aws_lb" "app" {
  name               = "capstone-alb"
  load_balancer_type = "application"
  subnets            = var.public_subnet_ids
  security_groups    = [aws_security_group.alb.id]
}

resource "aws_lb_target_group" "app" {
  name     = "capstone-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = var.vpc_id

  health_check {
    path    = "/"
    matcher = "200-399"
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}
```
- **Load balancer:** the public front door, placed in the public subnets.
- **Target group:** the list of servers the ALB sends traffic to. It checks `/` on each server; any server that fails is taken out of rotation.
- **Listener:** says "traffic arriving on port 80 goes to the target group."

---

# Part 4: Step 3 of the lab, the Auto Scaling group

## 19. Add variables (append to variables.tf)

```hcl
variable "app_subnet_ids" {
  type        = list(string)
  description = "The pair of PRIVATE app subnets (the Auto Scaling group goes here)"
}

variable "instance_profile_name" {
  type        = string
  default     = "Inventory-App-Role"
  description = "Pre-provisioned lab instance profile. IAM cannot be created in the lab."
}

variable "source_launch_template_name" {
  type        = string
  default     = "Project-LT"
  description = "Lab's launch template. We read its AMI and user data (PHP app + SQL dump)."
}

variable "ssh_key_name" {
  type        = string
  default     = "vockey"
  description = "Existing Academy key pair used for SSH access to private app servers"
}

variable "asg_min" {
  type    = number
  default = 2
}

variable "asg_max" {
  type    = number
  default = 4
}

variable "asg_desired" {
  type    = number
  default = 2
}
```
Add your private subnets to `terraform.tfvars`:
```hcl
app_subnet_ids = ["subnet-ccc", "subnet-ddd"]
```

## 20. main.tf: read the lab's launch template

```hcl
data "aws_launch_template" "source" {
  name = var.source_launch_template_name
}
```
A `data` block reads something that already exists instead of creating it. This is how we reuse the lab's launch template. The assignment text calls it `Example-LT`; your active lab provides `Project-LT`. Use the name that exists in your account.

## 21. main.tf: our launch template

```hcl
resource "aws_launch_template" "app" {
  name_prefix   = "capstone-app-"
  image_id      = data.aws_launch_template.source.image_id
  instance_type = "t2.micro"
  key_name      = var.ssh_key_name
  user_data     = data.aws_launch_template.source.user_data # already base64-encoded

  iam_instance_profile {
    name = var.instance_profile_name
  }

  vpc_security_group_ids = [aws_security_group.app.id]

  metadata_options {
    http_tokens                 = "required" # IMDSv2 only (safer)
    http_put_response_hop_limit = 1
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "capstone-app" }
  }

  lifecycle { create_before_destroy = true }
}
```
- A launch template is the recipe for each server: which image, what size, which role, which firewall, and what to run on startup.
- We copy the image and startup script from `Project-LT` and attach **our own** security group.
- `t2.micro` is required by the lab. `http_tokens = "required"` forces the more secure version of the instance metadata service.

## 22. main.tf: the Auto Scaling group

```hcl
resource "aws_autoscaling_group" "app" {
  name                      = "capstone-asg"
  min_size                  = var.asg_min
  max_size                  = var.asg_max
  desired_capacity          = var.asg_desired
  vpc_zone_identifier       = var.app_subnet_ids
  target_group_arns         = [aws_lb_target_group.app.arn]
  health_check_type         = "ELB"
  health_check_grace_period = 300

  launch_template {
    id      = aws_launch_template.app.id
    version = aws_launch_template.app.latest_version
  }

  # The servers read the secret when they start, so it must exist first.
  depends_on = [aws_secretsmanager_secret_version.db]
}
```
- Servers are launched in the **private** subnets across two zones, so one zone failing doesn't take the site down.
- `target_group_arns` attaches the servers to the load balancer automatically.
- `health_check_type = "ELB"` means a server that fails the ALB check gets replaced.
- `health_check_grace_period` gives new servers 5 minutes to boot before being judged.

## 23. main.tf: scale automatically

```hcl
resource "aws_autoscaling_policy" "cpu" {
  name                   = "capstone-cpu-target-tracking"
  autoscaling_group_name = aws_autoscaling_group.app.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = 50
  }
}
```
This is the lab's "target tracking policy." It keeps average CPU near 50%: busy servers trigger more instances (up to `asg_max`), and quiet periods scale back down.

## 24. main.tf: more outputs

Add:
```hcl
output "alb_dns_name" {
  value = aws_lb.app.dns_name
}

output "target_group_arn" {
  value = aws_lb_target_group.app.arn
}

output "app_sg_id" {
  value = aws_security_group.app.id
}

output "bastion_private_ip" {
  value = aws_instance.bastion.private_ip
}
```
`alb_dns_name` is your website URL.

## 25. Deploy everything

```bash
terraform fmt
terraform validate
terraform plan
terraform apply
```
Wait 5-10 minutes for the instances to boot, then check the servers are healthy:
```bash
aws elbv2 describe-target-health --target-group-arn $(terraform output -raw target_group_arn) \
  --query 'TargetHealthDescriptions[].[Target.Id,TargetHealth.State]' --output table
```
You want `healthy`. While they're `initial` or `unhealthy`, give them a few more minutes.

---

# Part 5: Step 4 of the lab, import the data (manual step)

This step is not in Terraform. The database is private (no internet path), so the import has to run from a server inside the VPC. The SQL dump file ships inside the Project-LT image, so it's already on the app servers.

## 26. Get onto an app server
Use Systems Manager Run Command or Session Manager to access an app instance in a private subnet. The app instances are registered with Systems Manager through the lab's instance profile. Keep port 22 closed to the internet.

## 27. Find the dump file and install the MySQL client
```bash
sudo find / -name "*.sql" 2>/dev/null          # locate the dump file
sudo dnf install -y mariadb105                 # MySQL client on Amazon Linux 2023
```

## 28. Read the DB details from Secrets Manager
```bash
aws secretsmanager get-secret-value --secret-id Mydbsecret \
  --query SecretString --output text
```
This prints JSON containing `host`, `username`, and `password`. Don't paste it into screenshots, chats, or your presentation.

## 29. Import
```bash
mysql -h <host> -u <username> -p countries < /path/to/dump.sql
```
It prompts for the password (paste it from step 28). Verify:
```bash
mysql -h <host> -u <username> -p -e "USE countries; SHOW TABLES;"
```
You should see the tables from the dump.

---

# Part 6: Step 5 of the lab, test the application

## 30. Open the website
```bash
terraform output alb_dns_name
```
Paste the address into a browser (`http://...`). Use the app's query page, for example look up life expectancy for a country. If data comes back, the whole chain works: ALB, web server, Secrets Manager, RDS.

**Take screenshots or a screen recording** of: the site loading, a query returning data, the target group showing healthy targets, and the security group rules. Your instructor wants evidence that you built and tested it.

## 31. Optional: test the lab's grader
In the Vocareum lab, choose **Submit** at the top of the lab instructions to see how many points the lab awards for each task. You can submit multiple times.

---

# Teardown (important for your lab budget)

```bash
terraform destroy      # type "yes" to confirm
```
Then confirm in the console that the RDS instance, load balancer, and EC2 instances are gone. These drain the lab budget fastest. If you're only taking a break, destroying and redeploying (about 15 minutes) is safer than leaving things running, but remember the SQL import (Part 5) must be redone after each redeploy because the database is recreated empty.

---

# Troubleshooting

| Problem | Likely cause |
|---|---|
| `ExpiredToken` or `Unable to locate credentials` | Lab credentials expired. Copy fresh ones from AWS Details (step 4). |
| `AccessDenied` during apply | A lab restriction. Note the action; document it as something you couldn't do in code. |
| Targets stay `unhealthy` | App not started yet (wait), security group blocks ALB, or health check path `/` doesn't return 200-399. |
| Website loads but queries fail | Secret name or keys don't match what the PHP app reads (step 13), or the SQL import wasn't done (Part 5). |
| Redeploy says secret scheduled for deletion | `recovery_window_in_days = 0` missing. |
| `terraform plan` asks for variable values | Missing entry in `terraform.tfvars`. |

---

# Design summary notes (for your written summary and presentation)

**Tooling:** Terraform. Alternatives considered: CloudFormation (runs from the console with no credentials to manage, but can't read the existing Project-LT's contents and is more verbose), AWS CDK and Pulumi (more powerful, but extra tooling for a small project). Terraform's data sources let us reference the lab's existing VPC, subnets, DB subnet group, and launch template cleanly.

**Security decisions:** only the ALB is internet-facing; web servers are in private subnets and accept traffic only from the ALB; the database is private, encrypted, and accepts connections only from the web servers; RDS generates and manages the master password in Secrets Manager, and the app connection secret is also stored there; IMDSv2 is required on instances.

**Couldn't do in code:** the SQL dump import (the database is private, so it must run from inside the VPC) and IAM (the lab blocks creating roles and policies).

**What I'd recommend with full access:** HTTPS with an ACM certificate and AWS WAF on the ALB; RDS Multi-AZ with automated backups; least-privilege IAM roles and Session Manager instead of SSH; a KMS customer-managed key; Secrets Manager rotation; VPC endpoints so Secrets Manager traffic stays inside the VPC; CloudTrail, GuardDuty, and Security Hub; ElastiCache for repeated queries; remote encrypted Terraform state; a CI/CD pipeline for deployments.

---

# Submission checklist
- [ ] Wait to submit until after your presentation
- [ ] Presentation file (not screenshots)
- [ ] IaC files: `main.tf`, `variables.tf`, `terraform.tfvars.example`, `.gitignore`, `README.md`
- [ ] Do **not** include `terraform.tfvars`, `terraform.tfstate`, or the `.terraform/` folder (delete them before zipping; a zip ignores `.gitignore`)
- [ ] Architecture diagram, working app demo, design-decisions summary (with the tooling section above)
