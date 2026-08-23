# ---------------------------------------------------------------------------
# 09-webserver-nodegroup.tf  --  PHASE 6B: a DEDICATED node group for web tier
#
# Why a second node group at all? Three reasons:
#   1. Blast radius  - a runaway web pod cannot starve CoreDNS or Prometheus
#   2. Right-sizing  - web servers want lots of small cheap nodes; databases
#                      want few big ones. One group cannot be both.
#   3. Cost          - the web tier is stateless, so it can run on Spot while
#                      the system tier stays On-Demand.
# ---------------------------------------------------------------------------

variable "web_node_instance_types" {
  description = "List several types so Spot has multiple capacity pools to draw from."
  type        = list(string)
  default     = ["t3.medium", "t3a.medium", "t2.medium"]
}

variable "web_node_capacity_type" {
  description = "SPOT is fine for a stateless web tier. Use ON_DEMAND if you want a quiet lab."
  type        = string
  default     = "ON_DEMAND"
}

variable "web_node_desired_size" {
  type    = number
  default = 2
}

variable "web_node_min_size" {
  type    = number
  default = 2
}

variable "web_node_max_size" {
  type    = number
  default = 6
}

variable "web_node_taint_enabled" {
  description = <<-EOT
    true  = only pods that explicitly tolerate "dedicated=web" may land here.
    false = anything may land here; the label still lets you PREFER it.
    Start with true - it is the whole point of a dedicated group.
  EOT
  type    = bool
  default = true
}

resource "aws_eks_node_group" "web" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "web"
  node_role_arn   = aws_iam_role.node.arn # same role - these nodes need nothing extra

  # Private subnets, as always. The ALB lives in public; the nodes do not.
  subnet_ids = [for s in aws_subnet.private : s.id]

  ami_type       = "AL2023_x86_64_STANDARD"
  capacity_type  = var.web_node_capacity_type
  instance_types = var.web_node_instance_types

  scaling_config {
    desired_size = var.web_node_desired_size
    min_size     = var.web_node_min_size
    max_size     = var.web_node_max_size
  }

  update_config {
    max_unavailable = 1
  }

  launch_template {
    id      = aws_launch_template.node.id
    version = aws_launch_template.node.latest_version
  }

  # ---- LABELS: how pods FIND these nodes ----
  # A label is just a key=value sticker. `nodeSelector` in a pod matches it.
  labels = {
    "workload-type"                 = "web"
    "node.kubernetes.io/lifecycle"  = lower(var.web_node_capacity_type)
  }

  # ---- TAINT: how these nodes REPEL everything else ----
  # A taint is the opposite of a label. It says "keep out unless you carry a
  # matching toleration". Without it, Prometheus or CoreDNS could get scheduled
  # here and you have not actually isolated anything.
  #
  # dynamic{} builds the block zero or one times depending on the variable.
  dynamic "taint" {
    for_each = var.web_node_taint_enabled ? [1] : []
    content {
      key   = "dedicated"
      value = "web"
      # NO_SCHEDULE  = new pods without the toleration are rejected
      # NO_EXECUTE   = also EVICTS pods already running that lack it
      # PREFER_NO_SCHEDULE = a soft hint, not a rule
      effect = "NO_SCHEDULE"
    }
  }

  lifecycle {
    # The autoscaler owns desired_size at runtime. See Phase 4.
    ignore_changes = [scaling_config[0].desired_size]
  }

  depends_on = [aws_iam_role_policy_attachment.node]

  tags = {
    Name = "${local.cluster_name}-web"
    Tier = "web"
  }
}

output "web_nodegroup_name" {
  value = aws_eks_node_group.web.node_group_name
}

output "web_nodegroup_status" {
  value = aws_eks_node_group.web.status
}
