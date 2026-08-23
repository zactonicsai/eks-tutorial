# ---------------------------------------------------------------------------
# 04-cluster.tf  --  PHASE 3: THE CONTROL PLANE
# This is the part AWS runs for you. You never see the servers.
# ---------------------------------------------------------------------------

# A security group is a firewall. EKS makes one automatically, but making our
# own lets us attach extra rules later without fighting Terraform drift.
resource "aws_security_group" "cluster" {
  name        = "${local.cluster_name}-cluster-sg"
  description = "EKS control plane security group"
  vpc_id      = aws_vpc.this.id

  tags = { Name = "${local.cluster_name}-cluster-sg" }

  lifecycle {
    create_before_destroy = true
  }
}

# Send control-plane logs to CloudWatch. Create the log group OURSELVES so we
# control retention. If you let EKS create it, retention = "never expire" and
# the bill grows forever.
resource "aws_cloudwatch_log_group" "eks" {
  name              = "/aws/eks/${local.cluster_name}/cluster"
  retention_in_days = 30
}

resource "aws_eks_cluster" "this" {
  name     = local.cluster_name
  role_arn = aws_iam_role.cluster.arn
  version  = var.kubernetes_version

  vpc_config {
    # Give EKS BOTH private and public subnets. It places the elastic network
    # interfaces that let the control plane talk to your pods.
    subnet_ids = concat(
      [for s in aws_subnet.private : s.id],
      [for s in aws_subnet.public : s.id],
    )

    security_group_ids = [aws_security_group.cluster.id]

    # true  = the API endpoint is reachable from inside the VPC by private DNS
    # This should ALWAYS be true.
    endpoint_private_access = true

    # true = also reachable from the internet (needed for kubectl from a laptop)
    endpoint_public_access = true

    # Lock the public door down to known IPs in production.
    public_access_cidrs = var.public_api_access_cidrs
  }

  access_config {
    # "API" = the modern way. Permissions live in AWS IAM, managed by Access Entries.
    # The old way was the "aws-auth" ConfigMap, which was easy to corrupt and
    # could lock everyone out of the cluster permanently.
    authentication_mode = "API"

    # Whoever runs `terraform apply` becomes cluster admin. Keep true or you
    # may not be able to get in at all.
    bootstrap_cluster_creator_admin_permissions = true
  }

  # Turn on audit logs. "audit" and "authenticator" are the two you will
  # actually need the day something goes wrong.
  enabled_cluster_log_types = ["api", "audit", "authenticator", "controllerManager", "scheduler"]

  # Encrypt Kubernetes Secrets at rest with your own KMS key.
  encryption_config {
    provider {
      key_arn = aws_kms_key.eks.arn
    }
    resources = ["secrets"]
  }

  depends_on = [
    aws_iam_role_policy_attachment.cluster_policy,
    aws_cloudwatch_log_group.eks,
  ]
}

resource "aws_kms_key" "eks" {
  description             = "EKS secret envelope encryption for ${local.cluster_name}"
  enable_key_rotation     = true
  deletion_window_in_days = 7
}

resource "aws_kms_alias" "eks" {
  name          = "alias/${local.cluster_name}-eks"
  target_key_id = aws_kms_key.eks.key_id
}

# ---- OIDC PROVIDER (needed for IRSA, the older-but-still-common auth style) ----
# Kubernetes signs a JWT for each pod. This tells IAM "trust tokens signed by
# this cluster". Pod Identity does not need it, but many Helm charts still do.
data "tls_certificate" "oidc" {
  url = aws_eks_cluster.this.identity[0].oidc[0].issuer
}

resource "aws_iam_openid_connect_provider" "this" {
  url             = aws_eks_cluster.this.identity[0].oidc[0].issuer
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = [data.tls_certificate.oidc.certificates[0].sha1_fingerprint]
}
