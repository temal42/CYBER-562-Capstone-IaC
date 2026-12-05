variable "region" {
  type    = string
  default = "us-east-1"
}

# ---- Pre-provisioned lab resources (inputs, NOT recreated) ----
variable "vpc_id" {
  type        = string
  description = "Lab VPC ID"
}

variable "public_subnet_ids" {
  type        = list(string)
  description = "The pair of PUBLIC subnets (ALB goes here)"
}

variable "app_subnet_ids" {
  type        = list(string)
  description = "The pair of PRIVATE app subnets (Auto Scaling group goes here)"
}

variable "db_subnet_group_name" {
  type        = string
  description = "Pre-provisioned DB subnet group (uses the third pair of subnets)"
}

variable "instance_profile_name" {
  type        = string
  default     = "LabInstanceProfile"
  description = "Pre-provisioned lab instance profile (wraps LabRole). IAM cannot be created in the lab."
}

variable "source_launch_template_name" {
  type        = string
  default     = "Example-LT"
  description = "Lab's launch template; we read its AMI and user data (PHP app + SQL dump) and build our own template from it."
}

variable "bastion_sg_id" {
  type        = string
  default     = null
  description = "Optional: security group of the admin/bastion host allowed to SSH to app servers"
}

# ---- Database / secret ----
variable "secret_name" {
  type        = string
  default     = "Mydbsecret"
  description = "Secrets Manager secret name. MUST match whatever the PHP app / user data expects."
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

# ---- Auto Scaling ----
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
