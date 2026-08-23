# ---------------------------------------------------------------------------
# 08-outputs.tf  --  values printed after apply, and readable by other modules
# ---------------------------------------------------------------------------

output "cluster_name" {
  value = aws_eks_cluster.this.name
}

output "cluster_endpoint" {
  description = "The HTTPS URL kubectl talks to."
  value       = aws_eks_cluster.this.endpoint
}

output "cluster_version" {
  value = aws_eks_cluster.this.version
}

output "oidc_provider_arn" {
  value = aws_iam_openid_connect_provider.this.arn
}

output "oidc_provider_url" {
  value = replace(aws_eks_cluster.this.identity[0].oidc[0].issuer, "https://", "")
}

output "vpc_id" {
  value = aws_vpc.this.id
}

output "private_subnet_ids" {
  value = [for s in aws_subnet.private : s.id]
}

output "public_subnet_ids" {
  value = [for s in aws_subnet.public : s.id]
}

output "node_security_group_id" {
  description = "The SG EKS auto-created for nodes. Attach extra rules here."
  value       = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
}

output "configure_kubectl" {
  description = "Copy-paste this to connect."
  value       = "aws eks update-kubeconfig --region ${var.region} --name ${aws_eks_cluster.this.name}"
}
