terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.0" }
  }
}

# Credentials come from the environment (AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY,
# AWS_SESSION_TOKEN from the lab's "AWS Details"). Nothing is hardcoded here.
provider "aws" {
  region = var.region
}

############################################################################
# IAM DESIGN
#
# The lab doesn't let us create IAM roles or users, so we reuse the roles the
# lab already provides. With full access, we would setup the following:
#
# 1. A role for the web servers
#    - It can read ONLY the database secret, nothing else in the account.
#      (Giving the minimum permissions needed is called "least privilege".)
#    - It can let admins log in through Session Manager instead of SSH.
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
############################################################################

# ---- Lab resources referenced as data sources ----
data "aws_launch_template" "source" {
  name = var.source_launch_template_name
}

############################################################################
# Security groups
############################################################################
resource "aws_security_group" "alb" {
  name_prefix = "capstone-alb-"
  description = "Public HTTP to the load balancer"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTP from anywhere (no HTTPS required by the lab)"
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

resource "aws_security_group" "app" {
  name_prefix = "capstone-app-"
  description = "App servers: HTTP from ALB and SSH from bastion"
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

resource "aws_security_group" "bastion" {
  name_prefix = "capstone-bastion-"
  description = "Private admin access host"
  vpc_id      = var.vpc_id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle { create_before_destroy = true }
}

resource "aws_instance" "bastion" {
  ami                         = data.aws_launch_template.source.image_id
  instance_type               = "t2.micro"
  subnet_id                   = var.app_subnet_ids[0]
  associate_public_ip_address = false
  key_name                    = var.ssh_key_name
  vpc_security_group_ids      = [aws_security_group.bastion.id]

  iam_instance_profile = var.instance_profile_name

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  tags = { Name = "capstone-bastion" }
}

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

resource "aws_db_instance" "main" {
  identifier                  = "capstone-mysql"
  engine                      = "mysql"
  instance_class              = var.db_instance_class
  allocated_storage           = 20
  db_name                     = var.db_name
  username                    = var.db_username
  manage_master_user_password = true
  db_subnet_group_name        = var.db_subnet_group_name
  vpc_security_group_ids      = [aws_security_group.db.id]

  publicly_accessible     = false
  storage_encrypted       = true
  multi_az                = false # lab budget; recommend true for production
  backup_retention_period = 0     # lab budget; recommend 7+ days in production
  skip_final_snapshot     = true  # lab only
  deletion_protection     = false # lab only; enable in production
}

data "aws_secretsmanager_secret_version" "rds_master" {
  secret_id  = one(aws_db_instance.main.master_user_secret[*].secret_arn)
  depends_on = [aws_db_instance.main]
}

############################################################################
# Secrets Manager: connection info the PHP app reads at runtime.
# ASSUMPTION: key names below cover common variants -- verify against the
# provided PHP application's Secrets Manager lookup and trim or rename to match.
############################################################################
resource "aws_secretsmanager_secret" "db" {
  name                    = var.secret_name
  description             = "Capstone DB connection info"
  recovery_window_in_days = 0 # allows destroy + redeploy with the same name (lab only)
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

############################################################################
# Load balancer
############################################################################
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

############################################################################
# Launch template (built from the lab's Project-LT: same AMI + user data)
############################################################################
resource "aws_launch_template" "app" {
  name_prefix   = "capstone-app-"
  image_id      = data.aws_launch_template.source.image_id
  instance_type = "t2.micro"
  key_name      = var.ssh_key_name
  user_data     = data.aws_launch_template.source.user_data # already base64

  iam_instance_profile {
    name = var.instance_profile_name
  }

  vpc_security_group_ids = [aws_security_group.app.id]

  metadata_options {
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 1
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "capstone-app" }
  }

  lifecycle { create_before_destroy = true }
}

############################################################################
# Auto Scaling group (private subnets) + target tracking policy
############################################################################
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

  # Instances read the secret at boot/runtime, so it must exist first.
  depends_on = [aws_secretsmanager_secret_version.db]
}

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

############################################################################
# Outputs
############################################################################
output "alb_dns_name" {
  value = aws_lb.app.dns_name
}

output "db_endpoint" {
  value = aws_db_instance.main.address
}

output "secret_arn" {
  value = aws_secretsmanager_secret.db.arn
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
