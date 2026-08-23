# Phase 7 — Prometheus

> **Time:** ~15 minutes, mostly waiting on Helm.
> This phase contains **the single most important EKS-specific gotcha in the course.** It is Lesson 7.5. Do not skip it.

---

## 📖 Lesson 7.1 — How Prometheus thinks

Prometheus stores **time series**: a number that changes over time, tagged with **labels**.

```
http_requests_total{method="GET", path="/login", status="200"}  4821
└──────── metric name ────────┘└──────── labels ──────────────┘  └value┘
```

The metric name plus one exact combination of labels is **one time series**. Change any label value and it is a different series.

### The four metric types

| Type | Behaviour | Example | Ask it for |
|---|---|---|---|
| **Counter** | Only goes up (resets to 0 on restart) | `http_requests_total` | *rate* of change |
| **Gauge** | Goes up and down | `memory_bytes_used` | current value |
| **Histogram** | Counts into buckets | `request_duration_seconds` | percentiles |
| **Summary** | Client-computed quantiles | `request_duration_seconds` | percentiles (cannot aggregate) |

> ⚠️ **Never graph a counter directly.** `http_requests_total` grows forever, so the graph is a boring line going up and to the right. You almost always want `rate(http_requests_total[5m])` — requests per second, averaged over the last 5 minutes. `rate()` also handles counter resets correctly, which naive subtraction does not.

### Scraping

Prometheus **pulls**. Every 30 seconds it makes an HTTP GET to `/metrics` on each target, which returns plain text:

```
# HELP node_memory_MemAvailable_bytes Memory available
# TYPE node_memory_MemAvailable_bytes gauge
node_memory_MemAvailable_bytes 3.221225472e+09
```

Every scrape also produces a free metric called `up`: **1** if the scrape succeeded, **0** if it failed. `up == 0` is the simplest and most valuable alert you can write.

---

## 📖 Lesson 7.2 — The Operator, and why it exists

Configuring vanilla Prometheus means editing a giant `prometheus.yml` and reloading it. In Kubernetes, where things appear and vanish constantly, that is unworkable.

The **Prometheus Operator** lets you configure Prometheus with normal Kubernetes objects (CRDs):

| CRD | Meaning |
|---|---|
| `Prometheus` | "Run a Prometheus with these settings" |
| `ServiceMonitor` | "Scrape the pods behind this Service" |
| `PodMonitor` | "Scrape these pods directly" (no Service needed) |
| `PrometheusRule` | "Here are alerting and recording rules" |
| `Alertmanager` | "Run an Alertmanager with this routing" |
| `ScrapeConfig` | Raw scrape config, for things outside the cluster |

The Operator watches these and regenerates `prometheus.yml` for you. **You add monitoring for a new app by shipping a 10-line ServiceMonitor beside it.** That is the whole appeal.

### A ServiceMonitor, line by line

```yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: demo-app
  labels:
    app.kubernetes.io/name: demo-app
spec:
  selector:
    matchLabels:
      app.kubernetes.io/name: demo-app   # finds SERVICES with this label
  namespaceSelector:
    matchNames: ["demo"]
  endpoints:
    - port: metrics       # the PORT NAME on the Service, not a number
      interval: 30s
      path: /metrics
```

> ⚠️ **`port: metrics` is the Service's port *name*, not a number.** This is the #1 ServiceMonitor mistake. If your Service port has no `name:`, the ServiceMonitor cannot match it and the target silently never appears. Name your ports.

> ⚠️ **The `selector` matches the Service's labels, not the Pod's.** People point it at pod labels and wonder why nothing happens.

---

## 📖 Lesson 7.3 — What kube-prometheus-stack installs

One Helm chart, seven components:

| Component | What it gives you |
|---|---|
| Prometheus Operator | The CRDs and the controller |
| Prometheus | The database and rule engine |
| Alertmanager | Routing, grouping, silencing |
| Grafana | Dashboards (Phase 8) |
| node-exporter (DaemonSet) | Per-**node** CPU, RAM, disk, network |
| kube-state-metrics | State of Kubernetes **objects** |
| Default dashboards + alerts | ~30 dashboards, ~100 tested alert rules |

That last row is the real reason to use this chart rather than assembling it yourself. Those alert rules encode years of community experience.

---

## 📖 Lesson 7.4 — Storage sizing

**Rules of thumb:**

- **Memory:** roughly **4 KB per active series**, ×2 for query headroom. 500k series → ~4 GB.
- **Disk:** roughly **1–2 bytes per sample after compression.**

```
disk = series × (retention_seconds / scrape_interval) × 2 bytes
```

Example: 500,000 series, 15-day retention, 30s scrapes:

```
500,000 × (1,296,000 / 30) × 2 bytes ≈ 43 GB
```

So a 50 GB volume is right for a small-to-medium cluster. We also set `retentionSize: 40GB` as a hard stop, because **a full Prometheus disk causes a crash loop**, and a crash-looping Prometheus is worse than one that quietly drops old data.

> ⭐ **Set both `retention` (time) and `retentionSize` (bytes).** Whichever hits first wins. Time alone is a guess; size alone loses your time guarantee. Set the size to about 80% of the volume.

### Resources

```yaml
resources:
  requests: { cpu: 500m, memory: 2Gi }
  limits:   { memory: 6Gi }
```

> ⚠️ **Notice there is no CPU limit — that is deliberate.** Kubernetes enforces CPU limits by *throttling*, and a throttled Prometheus misses scrapes. Missed scrapes create gaps, and gaps break `rate()` calculations and fire false alerts. Set a CPU **request** (so the scheduler reserves capacity) and **no CPU limit**. Memory is different: it is not throttled, it is OOM-killed, so a memory limit is a genuine safety net for the node.

---

## 📖 Lesson 7.5 — ⚠️⚠️ THE BIG EKS GOTCHA ⚠️⚠️

**kube-prometheus-stack was written for self-managed Kubernetes, where you can reach every control-plane component. On EKS, you cannot.**

etcd, kube-scheduler, and kube-controller-manager run in an AWS-owned account. There is no IP you can scrape. But the chart ships ServiceMonitors for all three anyway.

**Install with defaults and, within 15 minutes:**

- 3 permanently-red targets in the Prometheus UI
- `TargetDown` alerts firing forever
- `KubeSchedulerDown`, `KubeControllerManagerDown`, `etcdMembersDown` in Alertmanager
- Grafana panels showing "No data"

The real damage is cultural: **your team learns on day one that alerts are noise, and starts ignoring them.** Two months later a genuine alert gets ignored too.

**The fix is three lines:**

```yaml
kubeControllerManager: { enabled: false }
kubeScheduler:         { enabled: false }
kubeEtcd:              { enabled: false }
```

**kube-proxy is different** — it *is* reachable, but only after the `metricsBindAddress` fix from Phase 6. We did that, so we leave `kubeProxy: { enabled: true }`.

### Can you get control-plane metrics on EKS at all?

Partly, yes. The api-server exposes `/metrics` through the normal endpoint, and `kubeApiServer: { enabled: true }` scrapes it — that gives you request latency, error rates, and etcd request duration *as seen by the api-server*. You do not get scheduler queue depth or raw etcd internals. For most teams the api-server metrics plus EKS control-plane CloudWatch metrics are enough.

---

## 📖 Lesson 7.6 — Cardinality, the way Prometheus dies

**Cardinality** = the number of distinct time series. Each label value combination is a separate series.

```
http_requests_total{path="/users/12345"}
http_requests_total{path="/users/12346"}
http_requests_total{path="/users/12347"}
```

Put a **user ID** in a label and one million users means one million series. That is roughly 4 GB of RAM for one metric.

**Never use as label values:** user IDs, request IDs, session IDs, email addresses, full URLs with parameters, timestamps, container IDs, pod IPs.

**Do use:** HTTP method, status code, *templated* route (`/users/:id`), service name, namespace, environment.

Our values file sets guard rails:

```yaml
enforcedSampleLimit: 50000    # refuse a target returning >50k series
enforcedLabelLimit: 60        # refuse a metric with >60 labels
```

These stop one badly-instrumented app from taking Prometheus down with it. The target goes red, which is annoying but *contained* — far better than OOM-killing the whole monitoring stack.

**Find your worst offenders:**

```promql
# Which metric names have the most series?
topk(10, count by (__name__)({__name__=~".+"}))

# Which scrape jobs produce the most?
topk(10, count by (job)({__name__=~".+"}))

# Total series (the number to watch over time)
prometheus_tsdb_head_series
```

---

## 📖 Lesson 7.7 — PromQL survival kit

```promql
# 1. Is a target up?
up{job="demo-app"}

# 2. CPU cores used per pod (rate over 5 min, summed across containers)
sum by (pod) (rate(container_cpu_usage_seconds_total{namespace="demo"}[5m]))

# 3. Memory actually in use (working set is the right one, not "usage")
sum by (pod) (container_memory_working_set_bytes{namespace="demo"})

# 4. Node memory used, as a percentage
100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)

# 5. Pods not in Running state
sum by (namespace, phase) (kube_pod_status_phase{phase!="Running"})

# 6. Containers restarting in the last hour
increase(kube_pod_container_status_restarts_total[1h]) > 0

# 7. 95th percentile request latency (the histogram pattern - memorise this)
histogram_quantile(0.95,
  sum by (le) (rate(http_request_duration_seconds_bucket[5m])))

# 8. Disk will be full in under 4 hours (predictive alerting!)
predict_linear(node_filesystem_avail_bytes{mountpoint="/"}[6h], 4*3600) < 0

# 9. Pods requesting more CPU than the node has
sum by (node) (kube_pod_container_resource_requests{resource="cpu"})
  / on(node) kube_node_status_allocatable{resource="cpu"} > 0.9
```

**Three things to internalise:**

1. **`rate()` is for counters, and the window must cover at least 4 scrapes.** With a 30s interval, `[2m]` is the minimum; `[5m]` is the safe default.
2. **`sum by (pod)` collapses everything except the `pod` label.** Without `by`, you sum across the whole cluster into one number.
3. **`container_memory_working_set_bytes`, not `container_memory_usage_bytes`.** The latter includes reclaimable page cache and overstates usage. Working set is what the OOM killer actually looks at.

---

## 🔧 Build it

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

kubectl create namespace monitoring

# Password first - never in the values file, which goes in git
kubectl -n monitoring create secret generic grafana-admin \
  --from-literal=admin-user=admin \
  --from-literal=admin-password="$(openssl rand -base64 24 | tr -d '/+=' | head -c 20)"

helm upgrade --install kube-prom-stack prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --values helm/kube-prometheus-stack-values.yaml \
  --atomic \
  --timeout 15m
```

| Flag | Why |
|---|---|
| `upgrade --install` | Idempotent — installs if absent, upgrades if present. Use this always, never bare `install`. |
| `--atomic` | On failure, roll the whole release back. Without it, a timeout leaves half-installed wreckage you have to clean by hand. |
| `--timeout 15m` | CRDs plus three StatefulSets on cold EBS volumes is genuinely slow. The 5m default fails on a fresh cluster. |

### Key values, explained

```yaml
serviceMonitorSelectorNilUsesHelmValues: false
```

> ⚠️ **This unhelpfully-named flag catches everyone.** By default, Prometheus only picks up ServiceMonitors labelled `release: kube-prom-stack`. You create a perfectly good ServiceMonitor for your app, and Prometheus ignores it with no error anywhere. Setting this to `false` makes Prometheus discover ServiceMonitors in **every namespace regardless of labels** — which is what almost everyone actually wants. Set the same for `podMonitor`, `rule`, `probe`, and `scrapeConfig`.

```yaml
externalLabels:
  cluster: learn-eks-dev
  region: us-east-1
```

Added to every series leaving this Prometheus. **The moment you have two clusters, you cannot tell their metrics apart without this.** Add it from day one; retrofitting means old data lacks the label.

```yaml
alertmanager:
  config:
    route:
      group_by: ["namespace", "alertname"]
      group_wait: 30s
      group_interval: 5m
      repeat_interval: 12h
```

| Setting | Meaning |
|---|---|
| `group_by` | Alerts with the same namespace+name become one notification |
| `group_wait` | Wait 30s before sending, to batch alerts that fire together |
| `group_interval` | Wait 5m before sending an update about an existing group |
| `repeat_interval` | Re-notify about a still-firing alert every 12h |

> ⭐ Without grouping, a node dying sends you **one page per pod on that node.** Forty pages at 3am, all saying the same thing. `group_by` is the difference between usable alerting and a team that mutes the channel.

**The Watchdog alert** ships enabled and fires **always, on purpose**. It is a heartbeat: if you *stop* receiving it, your alerting pipeline is broken. Route it to a dead-man's-switch service, or to `"null"` as we do.

---

## ✅ Verify

```bash
# 1. Everything Running
kubectl -n monitoring get pods
kubectl -n monitoring get statefulsets

# 2. Storage is real, not emptyDir
kubectl -n monitoring get pvc
kubectl -n monitoring get pvc -o custom-columns=NAME:.metadata.name,STATUS:.status.phase,SIZE:.spec.resources.requests.storage,SC:.spec.storageClassName
# ALL must be Bound. Any Pending = go back to Phase 6.

# 3. Open the UI
kubectl -n monitoring port-forward svc/kube-prom-stack-kube-prome-prometheus 9090:9090
```

Then in a second terminal:

```bash
# 4. Any unhealthy targets? (the money question)
curl -s localhost:9090/api/v1/targets \
  | jq -r '.data.activeTargets[] | select(.health!="up") | "\(.labels.job)\t\(.health)\t\(.lastError)"'
# EMPTY OUTPUT = perfect.

# 5. Target summary
curl -s localhost:9090/api/v1/targets \
  | jq -r '.data.activeTargets[] | "\(.health) \(.labels.job)"' | sort | uniq -c

# 6. Is anything firing that should not be?
curl -s localhost:9090/api/v1/alerts \
  | jq -r '.data.alerts[] | "\(.labels.alertname)\t\(.state)"' | sort | uniq -c
# Only "Watchdog" should be firing.

# 7. Actually query some data
curl -s --data-urlencode 'query=up' localhost:9090/api/v1/query | jq '.data.result | length'
curl -s --data-urlencode 'query=count(kube_pod_info)' localhost:9090/api/v1/query | jq -r '.data.result[0].value[1]'
curl -s --data-urlencode 'query=prometheus_tsdb_head_series' localhost:9090/api/v1/query | jq -r '.data.result[0].value[1]'

# 8. Is data surviving restarts? (the persistence proof)
kubectl -n monitoring delete pod prometheus-kube-prom-stack-kube-prome-prometheus-0
kubectl -n monitoring wait --for=condition=Ready pod/prometheus-kube-prom-stack-kube-prome-prometheus-0 --timeout=300s
# Re-run the port-forward and query for data from BEFORE the restart:
curl -s --data-urlencode 'query=up[10m]' localhost:9090/api/v1/query | jq '.data.result | length'
# Non-zero = persistence works.
```

**Pass criteria:**
- ✅ All pods `Running`, all PVCs `Bound`
- ✅ Zero targets with `health != "up"`
- ✅ Only `Watchdog` firing
- ✅ `prometheus_tsdb_head_series` returns a number (a few tens of thousands is normal)
- ✅ Data survives a pod delete

**Browse the UI at <http://localhost:9090>:** `/targets` for health, `/alerts` for rules, `/graph` to experiment with PromQL, `/tsdb-status` for your top cardinality offenders.

---

## ⚠️ Gotchas

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | 3 targets permanently down on a fresh install | EKS hides etcd/scheduler/controller-manager | `enabled: false` for all three |
| 2 | kube-proxy target refused | `metricsBindAddress` = 127.0.0.1 | Phase 6 fix, or disable |
| 3 | Your ServiceMonitor is ignored, no error | `serviceMonitorSelectorNilUsesHelmValues: true` | Set it `false` |
| 4 | ServiceMonitor exists, still no target | `port:` used a number instead of the port **name** | Use the name; name the Service port |
| 5 | All history lost on every restart | No `storageSpec` → emptyDir | Add `storageSpec` |
| 6 | PVC `Pending` | StorageClass or CSI problem | Phase 6 |
| 7 | Prometheus OOM-killed repeatedly | Cardinality explosion | Find it with `topk(10, count by (__name__)(...))`; drop the label |
| 8 | Missed scrapes, gaps in graphs | CPU **limit** causing throttling | Remove the CPU limit |
| 9 | Crash loop, `no space left on device` | Disk full | Set `retentionSize` to ~80% of volume |
| 10 | Helm upgrade fails on CRDs | Helm never upgrades CRDs | `kubectl apply --server-side` the CRDs manually first |
| 11 | `annotations: Too long: 262144 bytes` | Client-side apply on huge CRDs | `kubectl apply --server-side --force-conflicts` |
| 12 | Alerts fire but nobody is paged | Default receiver is `"null"` | Configure a real receiver |
| 13 | 40 pages for one node failure | No `group_by` | Group by namespace + alertname |
| 14 | Two clusters' metrics indistinguishable | No `externalLabels` | Add `cluster` |

### The CRD upgrade runbook

Helm installs CRDs on first install and **never touches them again**. So a chart upgrade that needs new CRD fields fails, or silently ignores your new config.

```bash
# 1. Find the chart's CRD version
helm show chart prometheus-community/kube-prometheus-stack | grep version

# 2. Apply the CRDs for the target version, server-side
VER=v0.76.0   # the prometheus-operator version bundled with your target chart
for CRD in alertmanagerconfigs alertmanagers podmonitors probes prometheusagents \
           prometheuses prometheusrules scrapeconfigs servicemonitors thanosrulers; do
  kubectl apply --server-side --force-conflicts -f \
    "https://raw.githubusercontent.com/prometheus-operator/prometheus-operator/${VER}/example/prometheus-operator-crd/monitoring.coreos.com_${CRD}.yaml"
done

# 3. Then upgrade the chart
helm upgrade kube-prom-stack prometheus-community/kube-prometheus-stack -n monitoring -f values.yaml
```

`--server-side` is essential: these CRDs exceed the 256 KB annotation limit that client-side apply uses.

---

## ⭐ Best practices

| Practice | Lab | Production |
|---|---|---|
| Replicas | 1 | 2 + Thanos/Mimir, or **Amazon Managed Prometheus** |
| Retention | 15d local | 15d local + **years in object storage** |
| Storage | 50 GB gp3 | Sized from the formula, with alerts at 75% |
| CPU limit | none | none |
| Cardinality | limits set | Limits + a weekly review of `topk` |
| Alert receiver | null | PagerDuty/Slack, with a **runbook_url on every alert** |
| Watchdog | null | A real dead-man's-switch (healthchecks.io, Cronitor) |
| Access | port-forward | OIDC-authenticated ingress, **never public** |

> ⚠️ **Prometheus has no authentication at all.** Anyone who can reach port 9090 can read every metric and, via `/api/v1/admin/tsdb/delete_series`, delete data. Never expose it with a plain LoadBalancer. Use port-forward, or an authenticating proxy.

### Should you use Amazon Managed Prometheus instead?

| | Self-managed (this course) | Amazon Managed Prometheus (AMP) |
|---|---|---|
| Ops burden | You run it | AWS runs it |
| Retention | Your disk | 150 days included |
| Cost | ~$15/mo of EBS + node capacity | Per-sample ingested + per-query |
| Auth | None built in | SigV4 / IAM |
| HA | You build it | Built in |
| Learning value | High | Low |

**Recommendation:** build it yourself once, so you understand it. Then, for production at any real scale, seriously consider AMP — it removes the two hardest problems (HA and long-term storage). A common middle path is to run Prometheus in-cluster in **agent mode** and remote-write to AMP.

---

## 📝 Quiz — Phase 7

1. Name the four metric types and say which one you must never graph directly, and why.
2. What does the `up` metric mean and why is it valuable for free?
3. What are the three ServiceMonitors you must disable on EKS, and why?
4. Your ServiceMonitor exists but no target appears, and there is no error. Give two likely causes.
5. Why does the values file set a CPU *request* but no CPU *limit*?
6. Estimate the disk needed for 300,000 series at 15-day retention with 30s scrapes.
7. Give three label values you must never use, and explain what happens if you do.
8. Why `container_memory_working_set_bytes` rather than `container_memory_usage_bytes`?
9. What does `serviceMonitorSelectorNilUsesHelmValues: false` do, and what breaks if it is `true`?
10. What is the Watchdog alert for, and why would you ever route it somewhere real?
11. A node dies and you get 40 notifications. What setting fixes it?
12. Why does `helm upgrade` sometimes fail with a 262144-byte annotation error, and what is the fix?
13. Why should Prometheus never be exposed via a public LoadBalancer?

**Answers:** `11-quiz-answers.md`

---

**Next:** [`08-grafana.md`](08-grafana.md) — dashboards.
