# ---------------------------------------------------------------------------
# 03-iam.tf  --  Permissions
# Two different robots need permission:
#   1. The EKS control plane (managed by AWS)
#   2. The worker nodes (EC2 instances you pay for)
# ---------------------------------------------------------------------------

# ---- 1. CONTROL PLANE ROLE ----
data "aws_iam_policy_document" "cluster_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type = "Service"
      # "Only the EKS service is allowed to wear this hat."
      identifiers = ["eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "cluster" {
  name               = "${local.cluster_name}-cluster-role"
  assume_role_policy = data.aws_iam_policy_document.cluster_assume.json
}

resource "aws_iam_role_policy_attachment" "cluster_policy" {
  role       = aws_iam_role.cluster.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

# ---- 2. WORKER NODE ROLE ----
data "aws_iam_policy_document" "node_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "node" {
  name               = "${local.cluster_name}-node-role"
  assume_role_policy = data.aws_iam_policy_document.node_assume.json
}

# for_each over a set of ARNs = 3 attachments without copy-pasting 3 blocks.
resource "aws_iam_role_policy_attachment" "node" {
  for_each = toset([
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",     # talk to the control plane
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryPullOnly", # pull images from ECR (least privilege)
    "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore",  # lets you `aws ssm start-session` instead of SSH
  ])

  role       = aws_iam_role.node.name
  policy_arn = each.value
}

# NOTE: AmazonEKS_CNI_Policy is deliberately NOT attached to the node role.
# Best practice is to give it to the VPC CNI *add-on* via Pod Identity
# (see 06-addons.tf) so a compromised pod cannot inherit network powers.

# ---- 3. ROLE FOR THE EBS CSI DRIVER (Prometheus needs disks!) ----
data "aws_iam_policy_document" "pod_identity_assume" {
  statement {
    effect = "Allow"
    actions = [
      "sts:AssumeRole",
      "sts:TagSession", # required by EKS Pod Identity
    ]
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ebs_csi" {
  name               = "${local.cluster_name}-ebs-csi-role"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_assume.json
}

resource "aws_iam_role_policy_attachment" "ebs_csi" {
  role       = aws_iam_role.ebs_csi.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
}

# ---- 4. ROLE FOR THE VPC CNI ADD-ON ----
resource "aws_iam_role" "vpc_cni" {
  name               = "${local.cluster_name}-vpc-cni-role"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_assume.json
}

resource "aws_iam_role_policy_attachment" "vpc_cni" {
  role       = aws_iam_role.vpc_cni.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
}
