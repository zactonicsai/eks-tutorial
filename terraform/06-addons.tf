# ---------------------------------------------------------------------------
# 06-addons.tf  --  PHASE 6: ADD-ONS
# Add-ons are pieces of Kubernetes that AWS patches for you.
# ORDER MATTERS. Read the comments.
# ---------------------------------------------------------------------------

# Ask AWS what the newest compatible version of each add-on is, so we never
# hard-code a version that goes stale.
data "aws_eks_addon_version" "this" {
  for_each = toset([
    "vpc-cni",
    "coredns",
    "kube-proxy",
    "eks-pod-identity-agent",
    "aws-ebs-csi-driver",
    "metrics-server",
  ])

  addon_name         = each.key
  kubernetes_version = aws_eks_cluster.this.version
  most_recent        = true
}

# ---- Pod Identity Agent: install this FIRST ----
# It is a DaemonSet that hands AWS credentials to pods. Nothing else that
# uses Pod Identity will work until this is running.
resource "aws_eks_addon" "pod_identity" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = "eks-pod-identity-agent"
  addon_version = data.aws_eks_addon_version.this["eks-pod-identity-agent"].version

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "PRESERVE"

  depends_on = [aws_eks_node_group.default]
}

# ---- VPC CNI: gives every pod a real VPC IP address ----
resource "aws_eks_addon" "vpc_cni" {
  cluster_name  = aws_eks_cluster.this.name
  addon_name    = "vpc-cni"
  addon_version = data.aws_eks_addon_version.this["vpc-cni"].version

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "PRESERVE"

  # Give the CNI its own IAM role instead of putting network powers on the node.
  pod_identity_association {
    role_arn        = aws_iam_role.vpc_cni.arn
    service_account = "aws-node"
  }

  # configuration_values is raw JSON passed to the add-on's Helm chart.
  configuration_values = jsonencode({
    env = {
      # PREFIX DELEGATION: instead of grabbing IPs one at a time, the node
      # grabs a /28 block (16 IPs) at once. A t3.large goes from 35 max pods
      # to 110. Without this you WILL hit "too many pods" errors on small nodes.
      ENABLE_PREFIX_DELEGATION = tostring(var.enable_prefix_delegation)
      WARM_PREFIX_TARGET       = "1"

      # Send CNI logs to stdout so `kubectl logs` works.
      AWS_VPC_K8S_CNI_LOG_FILE = "stdout"
    }
    enableNetworkPolicy = "true" # lets you use Kubernetes NetworkPolicy objects
  })

  depends_on = [aws_eks_addon.pod_identity]
}

# ---- kube-proxy: routes Service IPs to pods ----
resource "aws_eks_addon" "kube_proxy" {
  cluster_name  = aws_eks_cluster.this.name
  addon_name    = "kube-proxy"
  addon_version = data.aws_eks_addon_version.this["kube-proxy"].version

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "PRESERVE"

  # GOTCHA: by default kube-proxy binds its /metrics port to 127.0.0.1, so
  # Prometheus gets "connection refused". This flips it to all interfaces.
  configuration_values = jsonencode({
    metricsBindAddress = "0.0.0.0:10249"
  })

  depends_on = [aws_eks_node_group.default]
}

# ---- CoreDNS: cluster DNS ----
resource "aws_eks_addon" "coredns" {
  cluster_name  = aws_eks_cluster.this.name
  addon_name    = "coredns"
  addon_version = data.aws_eks_addon_version.this["coredns"].version

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "PRESERVE"

  configuration_values = jsonencode({
    replicaCount = 2
    # Spread the 2 replicas across AZs so one AZ failure does not kill DNS.
    podDisruptionBudget = { maxUnavailable = 1 }
  })

  # GOTCHA: CoreDNS pods stay Pending until nodes exist. Always depend on the
  # node group, or `terraform apply` fails with a timeout.
  depends_on = [aws_eks_node_group.default]
}

# ---- EBS CSI driver: lets Prometheus/Grafana keep data on disks ----
resource "aws_eks_addon" "ebs_csi" {
  cluster_name  = aws_eks_cluster.this.name
  addon_name    = "aws-ebs-csi-driver"
  addon_version = data.aws_eks_addon_version.this["aws-ebs-csi-driver"].version

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "PRESERVE"

  pod_identity_association {
    role_arn        = aws_iam_role.ebs_csi.arn
    service_account = "ebs-csi-controller-sa"
  }

  depends_on = [aws_eks_addon.pod_identity]
}

# ---- metrics-server: powers `kubectl top` and HPA ----
resource "aws_eks_addon" "metrics_server" {
  cluster_name  = aws_eks_cluster.this.name
  addon_name    = "metrics-server"
  addon_version = data.aws_eks_addon_version.this["metrics-server"].version

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "PRESERVE"

  depends_on = [aws_eks_node_group.default]
}
