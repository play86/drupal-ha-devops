variable "region" {
  default = "us-east-1"
}

variable "project_name" {
  default = "drupal-ha"
}

variable "vpc_cidr" {
  default = "10.0.0.0/16"
}

variable "public_subnet_cidrs" {
  default = ["10.0.1.0/24", "10.0.2.0/24"]
}

variable "app_subnet_cidrs" {
  default = ["10.0.11.0/24", "10.0.12.0/24"]
}

variable "db_subnet_cidrs" {
  default = ["10.0.21.0/24", "10.0.22.0/24"]
}

variable "my_ip" {
  type = string
}

variable "public_key_path" {
  default = "~/.ssh/prestashop-key.pub"
}

variable "instance_type" {
  default = "t3.micro"
}

variable "db_password" {
  type      = string
  sensitive = true
}

variable "db_multi_az" {
  default = false
}
variable "alert_email" {
  type = string
}
