#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 10-verify.sh -- end-to-end health check. Run this any time.
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"

FAILS=0
check() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$desc"; else warn "FAILED: $desc"; FAILS=$((FAILS+1)); fi
}

echo "=========== CLUSTER ==========="
check "API server reachable"            kubectl cluster-info
check "All nodes Ready"                 bash -c 'kubectl get nodes -o json | jq -e ".items | all(.status.conditions[] | select(.type==\"Ready\") | .status==\"True\")"'
kubectl get nodes -o wide

echo; echo "=========== SYSTEM PODS ==========="
kubectl get pods -n kube-system --no-headers | awk '{print $1, $3}' | column -t
NOT_RUNNING=$(kubectl get pods -A --field-selector=status.phase!=Running,status.phase!=Succeeded --no-headers 2>/dev/null | wc -l)
[ "$NOT_RUNNING" -eq 0 ] && ok "No unhealthy pods" || { warn "$NOT_RUNNING pods not Running:"; kubectl get pods -A --field-selector=status.phase!=Running,status.phase!=Succeeded; FAILS=$((FAILS+1)); }

echo; echo "=========== DNS ==========="
kubectl run dnstest --rm -it --restart=Never --image=busybox:1.36 --timeout=60s \
  -- nslookup kubernetes.default.svc.cluster.local 2>/dev/null | tail -5 \
  && ok "Cluster DNS works" || { warn "DNS FAILED"; FAILS=$((FAILS+1)); }

echo; echo "=========== STORAGE ==========="
kubectl get storageclass
DEFAULTS=$(kubectl get sc -o json | jq '[.items[] | select(.metadata.annotations."storageclass.kubernetes.io/is-default-class"=="true")] | length')
[ "$DEFAULTS" -eq 1 ] && ok "Exactly one default StorageClass" || { warn "Found $DEFAULTS default StorageClasses (must be exactly 1)"; FAILS=$((FAILS+1)); }

echo; echo "=========== METRICS ==========="
kubectl top nodes 2>/dev/null && ok "metrics-server works" || { warn "metrics-server not answering"; FAILS=$((FAILS+1)); }

echo; echo "=========== PROMETHEUS TARGETS ==========="
if kubectl -n monitoring get svc kube-prom-stack-kube-prome-prometheus >/dev/null 2>&1; then
  kubectl -n monitoring port-forward svc/kube-prom-stack-kube-prome-prometheus 19090:9090 >/dev/null 2>&1 &
  PF=$!; sleep 6
  DOWN=$(curl -s localhost:19090/api/v1/targets | jq -r '[.data.activeTargets[] | select(.health!="up")] | length')
  UP=$(curl -s localhost:19090/api/v1/targets | jq -r '[.data.activeTargets[] | select(.health=="up")] | length')
  echo "targets up: $UP   down: $DOWN"
  if [ "$DOWN" != "0" ]; then
    warn "Down targets:"
    curl -s localhost:19090/api/v1/targets | jq -r '.data.activeTargets[] | select(.health!="up") | "  \(.labels.job) -> \(.lastError)"'
    FAILS=$((FAILS+1))
  else ok "All Prometheus targets healthy"; fi
  kill $PF 2>/dev/null || true
else warn "Prometheus not installed yet."; fi

echo; echo "=========== ARGO CD ==========="
if kubectl get ns argocd >/dev/null 2>&1; then
  kubectl -n argocd get applications -o custom-columns='NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status' 2>/dev/null
else warn "Argo CD not installed yet."; fi

echo
[ "$FAILS" -eq 0 ] && ok "ALL CHECKS PASSED" || die "$FAILS check(s) failed."
