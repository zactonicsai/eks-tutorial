#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 09-gitops-bootstrap.sh -- hand the cluster over to git
# Usage: ./09-gitops-bootstrap.sh https://github.com/you/eks-gitops.git main
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"

REPO_URL="${1:?Usage: $0 <git-repo-url> [branch]}"
BRANCH="${2:-main}"

# ---- If the repo is private, register a deploy key or PAT first ----
# kubectl -n argocd create secret generic my-repo \
#   --from-literal=type=git \
#   --from-literal=url="$REPO_URL" \
#   --from-literal=username=not-used \
#   --from-literal=password="$GITHUB_PAT"
# kubectl -n argocd label secret my-repo argocd.argoproj.io/secret-type=repository

log "Creating the root 'app-of-apps' Application..."
cat <<YAML | kubectl apply -f -
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: root
  namespace: argocd
  # This finalizer makes deleting 'root' also delete everything it created.
  # Remove it if you want deletion to be non-cascading.
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: ${REPO_URL}
    targetRevision: ${BRANCH}
    path: gitops/apps          # folder holding one YAML per child Application
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      prune: true       # delete things removed from git
      selfHeal: true    # undo anything changed by hand in the cluster
    syncOptions:
      - CreateNamespace=true
      - ApplyOutOfSyncOnly=true
    retry:
      limit: 5
      backoff:
        duration: 10s
        factor: 2
        maxDuration: 5m
YAML

ok "Root application created."
log "VERIFY:"
kubectl -n argocd get applications
echo
echo "Watch it sync:  kubectl -n argocd get applications -w"
