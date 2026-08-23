#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 08-argocd.sh -- PHASE 9: Argo CD + GitOps bootstrap
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"
HELM_DIR="$(cd "$(dirname "$0")/../helm" && pwd)"
NS=argocd

helm repo add argo https://argoproj.github.io/argo-helm
helm repo update argo

kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -

log "Installing Argo CD..."
helm upgrade --install argocd argo/argo-cd \
  --namespace "$NS" \
  --values "${HELM_DIR}/argocd-values.yaml" \
  --atomic --timeout 10m

log "Waiting for the Argo CD server to be ready..."
kubectl -n "$NS" rollout status deploy/argocd-server --timeout=300s

# ---------- Get the bootstrap password ----------
# Argo generates a random admin password into this Secret on first install.
ARGO_PASS=$(kubectl -n "$NS" get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d)

cat <<MSG

--------------------------------------------------------------------
ARGO CD IS UP

  kubectl -n argocd port-forward svc/argocd-server 8080:80
  -> http://localhost:8080

  username: admin
  password: ${ARGO_PASS}

FIRST THING YOU SHOULD DO:
  argocd login localhost:8080 --username admin --password '${ARGO_PASS}' --insecure
  argocd account update-password
  kubectl -n argocd delete secret argocd-initial-admin-secret
--------------------------------------------------------------------
MSG

# ---------- VERIFY ----------
kubectl -n "$NS" get pods
ok "PHASE 9 COMPLETE. Next: point Argo at your git repo with 09-gitops-bootstrap.sh"
