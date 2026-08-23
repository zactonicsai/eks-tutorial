#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 06-addons.sh -- PHASE 6: add-ons, Pod Identity, gp3 storage class
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"

latest_addon_version() {
  aws eks describe-addon-versions --region "$AWS_REGION" \
    --addon-name "$1" --kubernetes-version "$K8S_VERSION" \
    --query 'addons[0].addonVersions[0].addonVersion' --output text
}

install_addon() {
  local name="$1"; shift
  local ver; ver="$(latest_addon_version "$name")"
  if aws eks describe-addon --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" --addon-name "$name" >/dev/null 2>&1; then
    log "$name already installed, skipping."
    return
  fi
  log "Installing $name @ $ver"
  aws eks create-addon --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" \
    --addon-name "$name" --addon-version "$ver" \
    --resolve-conflicts OVERWRITE "$@" >/dev/null
  aws eks wait addon-active --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" --addon-name "$name"
  ok "$name active."
}

# 1. Pod Identity agent FIRST - everything else depends on it.
install_addon eks-pod-identity-agent

# 2. IAM role the EBS CSI driver will wear.
EBS_ROLE="${CLUSTER_NAME}-ebs-csi-role"
cat > /tmp/pod-identity-trust.json <<'JSON'
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": { "Service": "pods.eks.amazonaws.com" },
    "Action": ["sts:AssumeRole", "sts:TagSession"]
  }]
}
JSON

if ! aws iam get-role --role-name "$EBS_ROLE" >/dev/null 2>&1; then
  aws iam create-role --role-name "$EBS_ROLE" \
    --assume-role-policy-document file:///tmp/pod-identity-trust.json >/dev/null
  aws iam attach-role-policy --role-name "$EBS_ROLE" \
    --policy-arn arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy
  sleep 10
fi

# 3. EBS CSI driver, wired to that role via Pod Identity.
install_addon aws-ebs-csi-driver \
  --pod-identity-associations "roleArn=arn:aws:iam::${ACCOUNT_ID}:role/${EBS_ROLE},serviceAccount=ebs-csi-controller-sa"

# 4. metrics-server (kubectl top / HPA)
install_addon metrics-server

# 5. Fix kube-proxy so Prometheus can scrape it.
log "Patching kube-proxy metricsBindAddress (classic EKS gotcha)..."
aws eks update-addon --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" \
  --addon-name kube-proxy --resolve-conflicts OVERWRITE \
  --configuration-values '{"metricsBindAddress":"0.0.0.0:10249"}' >/dev/null 2>&1 \
  || warn "kube-proxy add-on not managed by EKS; patch the ConfigMap manually."

# 6. gp3 StorageClass. EKS ships gp2 as default; gp3 is ~20% cheaper and faster.
log "Creating gp3 StorageClass and making it the default..."
cat <<'YAML' | kubectl apply -f -
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: gp3
  annotations:
    storageclass.kubernetes.io/is-default-class: "true"
provisioner: ebs.csi.aws.com
parameters:
  type: gp3
  encrypted: "true"
  fsType: ext4
# WaitForFirstConsumer is critical: an EBS volume lives in ONE AZ. If the
# volume is created before the pod is scheduled, the pod may land in the
# wrong AZ and stay Pending forever.
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
reclaimPolicy: Delete
YAML

# Remove "default" from the old gp2 class so you never get two defaults.
kubectl patch storageclass gp2 \
  -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"false"}}}' 2>/dev/null || true

# ---------- VERIFY ----------
log "VERIFY: add-ons"
aws eks list-addons --region "$AWS_REGION" --cluster-name "$CLUSTER_NAME" --output table
log "VERIFY: storage classes (exactly one should say (default))"
kubectl get storageclass
log "VERIFY: system pods"
kubectl get pods -n kube-system
ok "PHASE 6 COMPLETE."
