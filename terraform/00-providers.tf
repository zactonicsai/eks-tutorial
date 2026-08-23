# ---------------------------------------------------------------------------
# 00-providers.tf
# Tells Terraform WHICH plugins to download and WHERE to build things.
# ---------------------------------------------------------------------------

terraform {
  # Minimum Terraform CLI version. Older versions do not understand some
  # syntax used below (like `moved` blocks and optional object attributes).
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws" # download from registry.terraform.io/hashicorp/aws
      version = "~> 5.60"       # "~>" = allow 5.60 up to (not including) 6.0
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }

  # OPTIONAL but STRONGLY recommended for real teams: remote state.
  # Uncomment after you create the bucket + table once, by hand.
  # backend "s3" {
  #   bucket       = "my-tfstate-bucket-123456789012"
  #   key          = "eks-observability/terraform.tfstate"
  #   region       = "us-east-1"
  #   encrypt      = true
  #   use_lockfile = true   # native S3 locking (replaces the old DynamoDB table)
  # }
}

provider "aws" {
  region = var.region

  # default_tags puts these tags on EVERY resource this provider creates.
  # That is how you make cost reports readable later.
  default_tags {
    tags = {
      Project     = var.project_name
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}

# A "data" block READS something that already exists. It never creates.
# This one asks AWS: "who am I?" -> account id, user/role ARN.
data "aws_caller_identity" "current" {}

# Asks AWS for the list of Availability Zones in this region that are usable.
data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"] # skip weird AZs like Local Zones
  }
}

# A handy shortcut: locals are just named values you compute once.
locals {
  cluster_name = "${var.project_name}-${var.environment}"

  # slice(list, start, end) takes the first N AZs. We want exactly 2 (or 3).
  azs = slice(data.aws_availability_zones.available.names, 0, var.az_count)

  account_id = data.aws_caller_identity.current.account_id
}
