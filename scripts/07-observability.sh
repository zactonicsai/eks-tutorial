#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 07-observability.sh -- PHASE 7 & 8: Prometheus + Grafana
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"
HELM_DIR="$(cd "$(dirname "$0")/../helm" && pwd)"

NS=monitoring

log "Adding the Helm repository..."
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update prometheus-community

kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -

# ---------- Grafana admin password ----------
# Generate it, store it as a Secret, never put it in git.
if ! kubectl -n "$NS" get secret grafana-admin >/dev/null 2>&1; then
  GRAFANA_PASS="$(openssl rand -base64 24 | tr -d '/+=' | head -c 20)"
  kubectl -n "$NS" create secret generic grafana-admin \
    --from-literal=admin-user=admin \
    --from-literal=admin-password="$GRAFANA_PASS"
  ok "Grafana password created. Retrieve it any time with:"
  echo "    kubectl -n $NS get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo"
fi

# ---------- Install ----------
# --atomic: if anything fails, roll the whole release back instead of leaving
#           a half-installed mess.
# --timeout 15m: CRDs + 4 StatefulSets on cold EBS volumes is genuinely slow.
log "Installing kube-prometheus-stack (10-15 minutes on first run)..."
helm upgrade --install kube-prom-stack prometheus-community/kube-prometheus-stack \
  --namespace "$NS" \
  --values "${HELM_DIR}/kube-prometheus-stack-values.yaml" \
  --set prometheus.prometheusSpec.externalLabels.cluster="$CLUSTER_NAME" \
  --set prometheus.prometheusSpec.externalLabels.region="$AWS_REGION" \
  --atomic \
  --timeout 15m

# ---------- VERIFY ----------
log "VERIFY: everything should be Running / 1-1 Ready"
kubectl -n "$NS" get pods
kubectl -n "$NS" get pvc

log "VERIFY: are the persistent volumes actually bound?"
kubectl -n "$NS" get pvc -o custom-columns=NAME:.metadata.name,STATUS:.status.phase,SIZE:.spec.resources.requests.storage,SC:.spec.storageClassName

log "VERIFY: how many scrape targets are healthy?"
kubectl -n "$NS" port-forward svc/kube-prom-stack-kube-prome-prometheus 9090:9090 >/dev/null 2>&1 &
PF_PID=$!
sleep 5
# Ask Prometheus itself which targets are down.
curl -s localhost:9090/api/v1/targets \
  | jq -r '.data.activeTargets[] | "\(.health)\t\(.labels.job)\t\(.scrapeUrl)"' \
  | sort | uniq -c | sort -rn || warn "jq/curl check skipped"
kill $PF_PID 2>/dev/null || true

cat <<'MSG'

--------------------------------------------------------------------
OPEN THE UIs (each command blocks; run in separate terminals)

  Grafana:
    kubectl -n monitoring port-forward svc/kube-prom-stack-grafana 3000:80
    -> http://localhost:3000   (user: admin)

  Prometheus:
    kubectl -n monitoring port-forward svc/kube-prom-stack-kube-prome-prometheus 9090:9090
    -> http://localhost:9090/targets

  Alertmanager:
    kubectl -n monitoring port-forward svc/kube-prom-stack-kube-prome-alertmanager 9093:9093
--------------------------------------------------------------------
MSG
ok "PHASES 7 & 8 COMPLETE."
