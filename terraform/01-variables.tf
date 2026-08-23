# ---------------------------------------------------------------------------
# 01-variables.tf
# Variables are the "knobs" of your module. Change these, not the code.
# ---------------------------------------------------------------------------

variable "region" {
  description = "AWS region to build in."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Short name used as a prefix for everything."
  type        = string
  default     = "learn-eks"

  validation {
    # Cluster names must be letters/numbers/hyphens and start with a letter.
    condition     = can(regex("^[a-zA-Z][a-zA-Z0-9-]{1,32}$", var.project_name))
    error_message = "project_name must start with a letter and contain only letters, numbers, and hyphens."
  }
}

variable "environment" {
  description = "dev / stage / prod."
  type        = string
  default     = "dev"
}

variable "vpc_cidr" {
  description = "The big IP range for the whole VPC. /16 gives 65,536 addresses."
  type        = string
  default     = "10.0.0.0/16"
}

variable "az_count" {
  description = "How many Availability Zones to spread across. 2 is the minimum EKS allows."
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "az_count must be 2 or 3."
  }
}

variable "kubernetes_version" {
  description = "EKS control plane version. Check `aws eks describe-addon-versions` for what is current."
  type        = string
  default     = "1.33"
}

variable "single_nat_gateway" {
  description = "true = one NAT Gateway for all AZs (cheap, but a single point of failure). false = one per AZ (HA, costs more)."
  type        = bool
  default     = true
}

variable "node_instance_types" {
  description = "EC2 sizes for the worker nodes. Give a LIST so Spot can fall back."
  type        = list(string)
  default     = ["t3.large"]
}

variable "node_capacity_type" {
  description = "ON_DEMAND (reliable) or SPOT (up to 90% cheaper, can be taken away with 2 min notice)."
  type        = string
  default     = "ON_DEMAND"

  validation {
    condition     = contains(["ON_DEMAND", "SPOT"], var.node_capacity_type)
    error_message = "node_capacity_type must be ON_DEMAND or SPOT."
  }
}

variable "node_desired_size" {
  description = "How many worker nodes to start with."
  type        = number
  default     = 2
}

variable "node_min_size" {
  type    = number
  default = 2
}

variable "node_max_size" {
  type    = number
  default = 4
}

variable "node_disk_size_gb" {
  description = "Root EBS volume per node. 20GB fills up fast once images pile up."
  type        = number
  default     = 50
}

variable "public_api_access_cidrs" {
  description = <<-EOT
    Who may reach the Kubernetes API over the internet.
    0.0.0.0/0 is fine for a lab. In production put YOUR office/VPN CIDR here.
  EOT
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "admin_principal_arns" {
  description = <<-EOT
    IAM roles/users that get cluster-admin via EKS Access Entries.
    Leave empty and only the identity that created the cluster is admin.
    Example: ["arn:aws:iam::111122223333:role/PlatformAdmin"]
  EOT
  type        = list(string)
  default     = []
}

variable "enable_prefix_delegation" {
  description = "VPC CNI feature that massively raises how many pods fit on a node."
  type        = bool
  default     = true
}
