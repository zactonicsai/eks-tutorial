# ---------------------------------------------------------------------------
# 05-nodegroup.tf  --  PHASE 4: WORKER NODES
# These are real EC2 machines. This is where your bill mostly comes from.
# ---------------------------------------------------------------------------

# A launch template describes HOW to build each EC2 instance.
# You do not strictly need one, but without it you cannot set disk encryption,
# IMDSv2 rules, or custom tags on the underlying volumes.
resource "aws_launch_template" "node" {
  name_prefix = "${local.cluster_name}-node-"

  block_device_mappings {
    device_name = "/dev/xvda" # the root disk name on Amazon Linux 2023

    ebs {
      volume_size           = var.node_disk_size_gb
      volume_type           = "gp3"  # gp3 is faster AND cheaper than gp2. Always gp3.
      encrypted             = true
      delete_on_termination = true
    }
  }

  # Instance Metadata Service settings. This is a real security control.
  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required" # IMDSv2 only - blocks the classic SSRF credential theft

    # hop limit 1 means a *container* cannot reach the metadata service,
    # because the packet would need 2 hops. This forces apps to use
    # Pod Identity / IRSA instead of stealing the node's role. Good.
    http_put_response_hop_limit = 1
  }

  monitoring {
    enabled = true # 1-minute CloudWatch metrics instead of 5-minute
  }

  # Tags applied to the EC2 instances themselves.
  tag_specifications {
    resource_type = "instance"
    tags = {
      Name = "${local.cluster_name}-node"
    }
  }

  tag_specifications {
    resource_type = "volume"
    tags = {
      Name = "${local.cluster_name}-node-volume"
    }
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_eks_node_group" "default" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "default"
  node_role_arn   = aws_iam_role.node.arn

  # Nodes go in PRIVATE subnets. There is no reason for a worker to have a
  # public IP. This is the single easiest security win in the whole build.
  subnet_ids = [for s in aws_subnet.private : s.id]

  # AL2023 is the current default OS. AL2 is end-of-support.
  # Other options: BOTTLEROCKET_x86_64 (tiny, immutable, great for prod),
  # AL2023_ARM_64_STANDARD (Graviton, ~20% cheaper per vCPU).
  ami_type       = "AL2023_x86_64_STANDARD"
  capacity_type  = var.node_capacity_type
  instance_types = var.node_instance_types

  scaling_config {
    desired_size = var.node_desired_size
    min_size     = var.node_min_size
    max_size     = var.node_max_size
  }

  update_config {
    # During a version upgrade, take at most 1 node down at a time.
    # Use max_unavailable_percentage = 25 for big clusters instead.
    max_unavailable = 1
  }

  launch_template {
    id      = aws_launch_template.node.id
    version = aws_launch_template.node.latest_version
  }

  labels = {
    "workload-type" = "general"
  }

  lifecycle {
    # The cluster autoscaler / Karpenter changes desired_size at runtime.
    # Without this, every `terraform apply` would scale you back down.
    ignore_changes = [scaling_config[0].desired_size]
  }

  depends_on = [aws_iam_role_policy_attachment.node]
}
