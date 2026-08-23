#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 06b-hello-world.sh -- PHASE 6B: a dedicated web node group + a real workload
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"
K8S_DIR="$(cd "$(dirname "$0")/../k8s/hello-world" && pwd)"

: "${CLUSTER_NAME:?}"
: "${PRIV_SUBNET_1:?Run 02-network.sh first}"

WEB_NG="${WEB_NG:-web}"
WEB_INSTANCE_TYPE="${WEB_INSTANCE_TYPE:-t3.medium}"

# ---------------------------------------------------------------------------
# 1. The dedicated node group
# ---------------------------------------------------------------------------
if aws eks describe-nodegroup --region "$AWS_REGION" \
     --cluster-name "$CLUSTER_NAME" --nodegroup-name "$WEB_NG" >/dev/null 2>&1; then
  log "Node group '$WEB_NG' already exists, skipping creation."
else
  log "Creating dedicated web node group (5-8 min)..."

  # --labels and --taints are how we isolate this tier.
  #   label  = pods can FIND these nodes  (nodeSelector)
  #   taint  = these nodes REPEL everything else (needs a toleration)
  aws eks create-nodegroup \
    --region "$AWS_REGION" \
    --cluster-name "$CLUSTER_NAME" \
    --nodegroup-name "$WEB_NG" \
    --node-role "$NODE_ROLE_ARN" \
    --subnets "$PRIV_SUBNET_1" "$PRIV_SUBNET_2" \
    --instance-types "$WEB_INSTANCE_TYPE" \
    --ami-type AL2023_x86_64_STANDARD \
    --capacity-type ON_DEMAND \
    --disk-size 50 \
    --scaling-config "minSize=2,maxSize=6,desiredSize=2" \
    --update-config "maxUnavailable=1" \
    --labels "workload-type=web" \
    --taints "key=dedicated,value=web,effect=NO_SCHEDULE" >/dev/null
fi

log "Waiting for the web node group to become ACTIVE..."
aws eks wait nodegroup-active --region "$AWS_REGION" \
  --cluster-name "$CLUSTER_NAME" --nodegroup-name "$WEB_NG"
ok "Web node group ready."

log "VERIFY: nodes now carry the workload-type label"
kubectl get nodes -L workload-type
log "VERIFY: and the taint"
kubectl get nodes -o json \
  | jq -r '.items[] | select(.spec.taints != null)
           | "\(.metadata.name)\t\(.spec.taints[].key)=\(.spec.taints[].value):\(.spec.taints[].effect)"'

# ---------------------------------------------------------------------------
# 2. The workload
# ---------------------------------------------------------------------------
log "Applying hello-world manifests..."
kubectl apply -f "${K8S_DIR}/01-namespace.yaml"
kubectl apply -f "${K8S_DIR}/02-configmap.yaml"
kubectl apply -f "${K8S_DIR}/03-deployment.yaml"
kubectl apply -f "${K8S_DIR}/04-service.yaml"
kubectl apply -f "${K8S_DIR}/05-pdb-hpa.yaml"

# The ServiceMonitor/PrometheusRule need the Prometheus Operator CRDs.
if kubectl get crd servicemonitors.monitoring.coreos.com >/dev/null 2>&1; then
  kubectl apply -f "${K8S_DIR}/06-servicemonitor.yaml"
  ok "ServiceMonitor applied - Prometheus will pick it up within ~60s."
else
  warn "Prometheus Operator CRDs not found. Run 07-observability.sh, then:"
  warn "  kubectl apply -f ${K8S_DIR}/06-servicemonitor.yaml"
fi

log "Waiting for the rollout..."
kubectl -n web rollout status deploy/hello-world --timeout=300s

# ---------------------------------------------------------------------------
# 3. Verify
# ---------------------------------------------------------------------------
echo
log "VERIFY: pods, and WHICH NODES they landed on"
kubectl -n web get pods -o wide

log "VERIFY: did they honour the nodeSelector? (every node must be workload-type=web)"
for N in $(kubectl -n web get pods -o jsonpath='{.items[*].spec.nodeName}'); do
  LBL=$(kubectl get node "$N" -o jsonpath='{.metadata.labels.workload-type}')
  [ "$LBL" = "web" ] && ok "$N -> workload-type=$LBL" || die "$N has workload-type=$LBL - isolation FAILED"
done

log "VERIFY: are they spread across availability zones?"
kubectl -n web get pods -o json \
  | jq -r '.items[].spec.nodeName' | sort -u \
  | while read -r n; do
      echo "  $n  $(kubectl get node "$n" -o jsonpath='{.metadata.labels.topology\.kubernetes\.io/zone}')"
    done

log "VERIFY: endpoints exist (empty here = the Service selector matches nothing)"
kubectl -n web get endpoints hello-world

log "VERIFY: the page actually serves"
kubectl -n web run curltest --rm -i --restart=Never --image=curlimages/curl:8.10.1 \
  --overrides='{"spec":{"tolerations":[{"key":"dedicated","operator":"Equal","value":"web","effect":"NoSchedule"}],"nodeSelector":{"workload-type":"web"}}}' \
  -- curl -s http://hello-world.web.svc.cluster.local/healthz

log "VERIFY: metrics sidecar is exporting"
kubectl -n web run curltest2 --rm -i --restart=Never --image=curlimages/curl:8.10.1 \
  --overrides='{"spec":{"tolerations":[{"key":"dedicated","operator":"Equal","value":"web","effect":"NoSchedule"}],"nodeSelector":{"workload-type":"web"}}}' \
  -- curl -s http://hello-world.web.svc.cluster.local:9113/metrics | grep -c '^nginx_' \
  && ok "nginx metrics present"

log "VERIFY: HPA has a current reading (<unknown> means metrics-server is not ready)"
kubectl -n web get hpa hello-world

cat <<'MSG'

--------------------------------------------------------------------
SEE IT IN A BROWSER

  kubectl -n web port-forward svc/hello-world 8080:80
  -> http://localhost:8080

  Refresh a few times - the pod name at the bottom changes as the
  Service load-balances across replicas.

WATCH IT SELF-HEAL

  kubectl -n web delete pod -l app.kubernetes.io/name=hello-world
  kubectl -n web get pods -w        # replacements appear immediately
--------------------------------------------------------------------
MSG
ok "PHASE 6B COMPLETE."
