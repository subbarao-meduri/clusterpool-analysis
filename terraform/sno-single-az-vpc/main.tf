# ═══════════════════════════════════════════════════════════════════════
# Single-AZ VPC for SNO Clusters
# ═══════════════════════════════════════════════════════════════════════
# Purpose: Create an optimized single-AZ VPC for Single Node OpenShift
# Cost: 1 EIP instead of 6 = 83% reduction
# ═══════════════════════════════════════════════════════════════════════

terraform {
  required_version = ">= 1.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# ═══════════════════════════════════════════════════════════════════════
# Variables
# ═══════════════════════════════════════════════════════════════════════

variable "aws_region" {
  description = "AWS region for the VPC"
  type        = string
  default     = "us-east-1"
}

variable "availability_zone" {
  description = "Single availability zone for SNO clusters"
  type        = string
  default     = "us-east-1a"
}

variable "vpc_name" {
  description = "Name prefix for the VPC and related resources"
  type        = string
  default     = "sno-shared-vpc"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidr" {
  description = "CIDR block for public subnet"
  type        = string
  default     = "10.0.0.0/24"
}

variable "private_subnet_cidr" {
  description = "CIDR block for private subnet (for /22: third octet divisible by 4; for /23: must be even)"
  type        = string
  default     = "10.0.4.0/22"  # 1024 IPs for ~50 SNO clusters
}

variable "tags" {
  description = "Additional tags for all resources"
  type        = map(string)
  default = {
    ManagedBy   = "Terraform"
    Purpose     = "SNO-Clusters"
    Environment = "dev07"
  }
}

# ═══════════════════════════════════════════════════════════════════════
# VPC
# ═══════════════════════════════════════════════════════════════════════

resource "aws_vpc" "sno_vpc" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = merge(
    var.tags,
    {
      Name = var.vpc_name
    }
  )
}

# ═══════════════════════════════════════════════════════════════════════
# Internet Gateway
# ═══════════════════════════════════════════════════════════════════════

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.sno_vpc.id

  tags = merge(
    var.tags,
    {
      Name = "${var.vpc_name}-igw"
    }
  )
}

# ═══════════════════════════════════════════════════════════════════════
# Public Subnet
# ═══════════════════════════════════════════════════════════════════════

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.sno_vpc.id
  cidr_block              = var.public_subnet_cidr
  availability_zone       = var.availability_zone
  map_public_ip_on_launch = true

  tags = merge(
    var.tags,
    {
      Name = "${var.vpc_name}-public-${var.availability_zone}"
      Type = "public"
    }
  )
}

# ═══════════════════════════════════════════════════════════════════════
# Private Subnet
# ═══════════════════════════════════════════════════════════════════════

resource "aws_subnet" "private" {
  vpc_id            = aws_vpc.sno_vpc.id
  cidr_block        = var.private_subnet_cidr
  availability_zone = var.availability_zone

  tags = merge(
    var.tags,
    {
      Name = "${var.vpc_name}-private-${var.availability_zone}"
      Type = "private"
    }
  )
}

# ═══════════════════════════════════════════════════════════════════════
# Elastic IP for NAT Gateway
# ═══════════════════════════════════════════════════════════════════════

resource "aws_eip" "nat" {
  domain = "vpc"

  tags = merge(
    var.tags,
    {
      Name = "${var.vpc_name}-nat-eip"
    }
  )

  depends_on = [aws_internet_gateway.igw]
}

# ═══════════════════════════════════════════════════════════════════════
# NAT Gateway
# ═══════════════════════════════════════════════════════════════════════

resource "aws_nat_gateway" "nat" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public.id

  tags = merge(
    var.tags,
    {
      Name = "${var.vpc_name}-nat-${var.availability_zone}"
    }
  )

  depends_on = [aws_internet_gateway.igw]
}

# ═══════════════════════════════════════════════════════════════════════
# Route Tables
# ═══════════════════════════════════════════════════════════════════════

# Public Route Table
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.sno_vpc.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }

  tags = merge(
    var.tags,
    {
      Name = "${var.vpc_name}-public-rt"
    }
  )
}

# Private Route Table
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.sno_vpc.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat.id
  }

  tags = merge(
    var.tags,
    {
      Name = "${var.vpc_name}-private-rt"
    }
  )
}

# ═══════════════════════════════════════════════════════════════════════
# Route Table Associations
# ═══════════════════════════════════════════════════════════════════════

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "private" {
  subnet_id      = aws_subnet.private.id
  route_table_id = aws_route_table.private.id
}

# ═══════════════════════════════════════════════════════════════════════
# Outputs
# ═══════════════════════════════════════════════════════════════════════

output "vpc_id" {
  description = "ID of the VPC"
  value       = aws_vpc.sno_vpc.id
}

output "vpc_cidr" {
  description = "CIDR block of the VPC"
  value       = aws_vpc.sno_vpc.cidr_block
}

output "public_subnet_id" {
  description = "ID of the public subnet"
  value       = aws_subnet.public.id
}

output "private_subnet_id" {
  description = "ID of the private subnet"
  value       = aws_subnet.private.id
}

output "availability_zone" {
  description = "Availability zone used"
  value       = var.availability_zone
}

output "nat_gateway_id" {
  description = "ID of the NAT gateway"
  value       = aws_nat_gateway.nat.id
}

output "elastic_ip" {
  description = "Elastic IP address for NAT gateway"
  value       = aws_eip.nat.public_ip
}

output "install_config_subnets" {
  description = "Subnet IDs for install-config.yaml (copy this)"
  value = {
    public_subnet  = aws_subnet.public.id
    private_subnet = aws_subnet.private.id
  }
}

# Output for easy copying to install-config
output "install_config_yaml_snippet" {
  description = "YAML snippet for install-config.yaml platform section"
  value = <<-EOT
    platform:
      aws:
        region: ${var.aws_region}
        subnets:
          - ${aws_subnet.public.id}
          - ${aws_subnet.private.id}
  EOT
}

