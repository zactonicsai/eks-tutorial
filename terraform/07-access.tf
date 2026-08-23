# ---------------------------------------------------------------------------
# 07-access.tf  --  PHASE 5: WHO CAN DO WHAT
# EKS Access Entries map an IAM identity -> Kubernetes permissions.
# ---------------------------------------------------------------------------

resource "aws_eks_access_entry" "admins" {
  # for_each over the list of ARNs you passed in.
  for_each = toset(var.admin_principal_arns)

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = each.value

  # STANDARD = a normal human/role.
  # (EC2_LINUX and FARGATE_LINUX types exist for node identities.)
  type = "STANDARD"
}

resource "aws_eks_access_policy_association" "admins" {
  for_each = toset(var.admin_principal_arns)

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = each.value

  # AWS-managed policies you can pick from:
  #  AmazonEKSClusterAdminPolicy  -> full cluster-admin
  #  AmazonEKSAdminPolicy         -> admin, but cannot touch cluster-scoped RBAC
  #  AmazonEKSEditPolicy          -> can change workloads
  #  AmazonEKSViewPolicy          -> read only  <-- give this to most people
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster" # or "namespace" + namespaces = ["team-a"]
  }

  depends_on = [aws_eks_access_entry.admins]
}
