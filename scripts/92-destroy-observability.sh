#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 92-destroy-observability.sh -- remove Argo CD, Prometheus, Grafana
#
# Order matters: Argo CD FIRST. If you delete the monitoring stack while Argo
# is still watching it with selfHeal enabled, Argo simply puts it back.
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"

kubectl cluster-info >/dev/null 2>&1 || { warn "No reachable cluster. Skipping."; exit 0; }

confirm "Uninstall Argo CD and the monitoring stack from '$CLUSTER_NAME'?"

# ---- 1. Argo CD first, or it will fight you ----
if kubectl get ns argocd >/dev/null 2>&1; then
  log "Removing Argo CD Applications (the finalizer cascades to their resources)..."
  # Remove finalizers first: an Application with a finalizer whose controller
  # is already gone will hang in Terminating forever.
  for APP in $(kubectl -n argocd get applications -o name 2>/dev/null); do
    run kubectl -n argocd patch "$APP" -p '{"metadata":{"finalizers":null}}' --type=merge
  done
  run kubectl -n argocd delete applications --all --ignore-not-found
  run helm uninstall argocd -n argocd
  run kubectl delete ns argocd --ignore-not-found
  ok "Argo CD removed."
else
  ok "Argo CD not installed."
fi

# ---- 2. The monitoring stack ----
if kubectl get ns monitoring >/dev/null 2>&1; then
  log "Uninstalling kube-prometheus-stack..."
  run helm uninstall kube-prom-stack -n monitoring

  log "Deleting the PVCs Helm leaves behind..."
  # helm uninstall does NOT remove StatefulSet PVCs. This is the #1 source of
  # "why am I still paying for EBS after I deleted everything".
  run kubectl -n monitoring delete pvc --all --ignore-not-found

  run kubectl delete ns monitoring --ignore-not-found
  ok "Monitoring stack removed."
else
  ok "Monitoring namespace not present."
fi

# ---- 3. The demo workloads ----
for NS in web demo; do
  kubectl get ns "$NS" >/dev/null 2>&1 && { run kubectl delete ns "$NS" --ignore-not-found; ok "namespace $NS removed"; }
done

# ---- 4. The Prometheus Operator CRDs ----
# Helm never removes CRDs. Left behind they are harmless but confusing, and
# they block a clean reinstall of a different chart version.
if [ "${DELETE_CRDS:-0}" = "1" ]; then
  confirm "Also delete the Prometheus Operator CRDs? (removes ALL ServiceMonitors cluster-wide)"
  for CRD in alertmanagerconfigs alertmanagers podmonitors probes prometheusagents \
             prometheuses prometheusrules scrapeconfigs servicemonitors thanosrulers; do
    run kubectl delete crd "${CRD}.monitoring.coreos.com" --ignore-not-found
  done
  ok "CRDs removed."
else
  log "CRDs left in place. Run with DELETE_CRDS=1 to remove them too."
fi

log "VERIFY:"
kubectl get ns
ok "Observability teardown complete."
