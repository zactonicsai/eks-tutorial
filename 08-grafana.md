# Phase 8 — Grafana

> **Time:** already installed by the Phase 7 Helm chart. This phase is about using and exposing it properly.

---

## 📖 Lesson 8.1 — What Grafana is (and is not)

Grafana **stores no metrics.** It is a picture-drawing front end. Every panel is a query sent live to a **datasource** — Prometheus, in our case.

```
Browser ──▶ Grafana ──PromQL──▶ Prometheus ──▶ answer ──▶ chart
```

This matters practically: **if Grafana shows "No data," the problem is almost always in Prometheus, not Grafana.** Check `/targets` before you touch a dashboard.

Grafana *does* store its own configuration: dashboards, users, folders, alert rules, and API keys — by default in an embedded SQLite file. Which brings us to the first gotcha.

---

## 📖 Lesson 8.2 — Persistence, and the better answer

```yaml
grafana:
  persistence:
    enabled: true
    storageClassName: gp3
    size: 10Gi
```

> ⚠️ **Without this, every Grafana restart wipes every dashboard you made by hand.** Grafana's SQLite lives at `/var/lib/grafana`; with no volume that is emptyDir, gone on restart. People lose an afternoon of dashboard work to this.

But persistence alone is a weak answer, because:

- Dashboards live only in one pod's disk
- Nobody can review changes
- You cannot recreate them on a new cluster
- Enabling persistence means the Deployment must use `strategy: Recreate` (an RWO volume cannot be attached to two pods), so you get brief downtime on every upgrade

> ⭐ **The right answer is dashboards-as-code.** Define them in ConfigMaps or in the Helm values, stored in git. Then persistence stops mattering, and dashboards get code review like everything else. We do both: persistence for scratch work, provisioning for the real ones.

---

## 📖 Lesson 8.3 — Provisioning

**Provisioning** = Grafana reads config files at startup instead of you clicking around.

### Datasources

kube-prometheus-stack wires Prometheus in automatically. To add more:

```yaml
grafana:
  additionalDataSources:
    - name: Loki
      type: loki
      url: http://loki.logging.svc.cluster.local:3100
      access: proxy
```

> `access: proxy` means the *Grafana server* makes the request. `direct` means the *browser* does — which fails for any in-cluster URL, and leaks internal addresses. Always `proxy`.

### Dashboards by ID

```yaml
grafana:
  dashboards:
    default:
      node-exporter-full:
        gnetId: 1860        # the ID from grafana.com/dashboards
        revision: 37        # PIN IT
        datasource: Prometheus
```

Grafana downloads dashboard 1860 from grafana.com at install time.

> ⚠️ **Always pin `revision`.** Without it you get the latest revision, which can change under you and break panels. Also note this requires **internet access at pod start** — in an air-gapped cluster, use the ConfigMap method instead.

**Dashboards worth having:**

| ID | Name | Shows |
|---|---|---|
| **1860** | Node Exporter Full | Everything about your nodes. The best free dashboard in existence. |
| **315** | Kubernetes Cluster Monitoring | Cluster overview |
| **13332** | kube-state-metrics v2 | Object states |
| **12740** | Kubernetes Monitoring | Deployments, pods, namespaces |
| **17119** | Kubernetes / Views / Global | Modern, clean cluster view |

### Dashboards from git (the production method)

```yaml
grafana:
  sidecar:
    dashboards:
      enabled: true
      label: grafana_dashboard      # sidecar watches for ConfigMaps with this label
      searchNamespace: ALL
```

Then any ConfigMap with that label is picked up automatically:

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: my-app-dashboard
  namespace: monitoring
  labels:
    grafana_dashboard: "1"
data:
  my-app.json: |
    { "title": "My App", "panels": [ ... ] }
```

Now the dashboard JSON lives in git, ships with your app, and Argo CD deploys it. **This is the goal state.**

---

## 📖 Lesson 8.4 — Exposing Grafana safely

Four options, worst to best.

### 1. `kubectl port-forward` — the lab answer

```bash
kubectl -n monitoring port-forward svc/kube-prom-stack-grafana 3000:80
```

Free, secure, needs no infrastructure. Only you can see it. **Use this for the whole course.**

### 2. `Service type: LoadBalancer` — ⚠️ do not

```yaml
grafana:
  service:
    type: LoadBalancer     # ⚠️
```

Creates a public NLB. Your Grafana is now on the internet with only a password in front of it. **Do not do this**, and especially never for Prometheus, which has no password at all.

### 3. Ingress with the AWS Load Balancer Controller

The proper way. First install the controller:

```bash
helm repo add eks https://aws.github.io/eks-charts
helm install aws-load-balancer-controller eks/aws-load-balancer-controller \
  -n kube-system \
  --set clusterName=learn-eks-dev \
  --set serviceAccount.create=true
# (plus an IAM role - see the AWS docs for the policy JSON)
```

Then:

```yaml
grafana:
  ingress:
    enabled: true
    ingressClassName: alb
    annotations:
      alb.ingress.kubernetes.io/scheme: internet-facing
      alb.ingress.kubernetes.io/target-type: ip
      alb.ingress.kubernetes.io/listen-ports: '[{"HTTPS":443}]'
      alb.ingress.kubernetes.io/certificate-arn: arn:aws:acm:us-east-1:111122223333:certificate/abc
      alb.ingress.kubernetes.io/ssl-redirect: '443'
      alb.ingress.kubernetes.io/inbound-cidrs: 203.0.113.0/24   # ⭐ lock it down
    hosts: ["grafana.example.com"]
```

| Annotation | Meaning |
|---|---|
| `scheme: internet-facing` | Public ALB. Use `internal` if you have a VPN. |
| `target-type: ip` | Route straight to pod IPs. Faster and required for Fargate. `instance` mode routes to NodePorts. |
| `certificate-arn` | Your ACM certificate. Free from AWS. |
| `ssl-redirect: '443'` | Force HTTPS. |
| `inbound-cidrs` | **Restrict who can connect.** Do not skip this. |

> ⚠️ **This is where Phase 2's subnet tags pay off.** No `kubernetes.io/role/elb` tag → no ALB → an Ingress with no address and a cryptic controller log message.

> ⚠️ **Each Ingress creates its own ALB (~$16/month).** Ten Ingresses is $160/month of load balancers. Use `alb.ingress.kubernetes.io/group.name` to share one ALB across many Ingresses.

### 4. Ingress + SSO — the production answer

```yaml
grafana:
  grafana.ini:
    auth.generic_oauth:
      enabled: true
      name: Okta
      client_id: $__file{/etc/secrets/oauth/client_id}
      client_secret: $__file{/etc/secrets/oauth/client_secret}
      scopes: "openid profile email groups"
      auth_url: https://your-org.okta.com/oauth2/v1/authorize
      token_url: https://your-org.okta.com/oauth2/v1/token
      api_url: https://your-org.okta.com/oauth2/v1/userinfo
      role_attribute_path: "contains(groups[*], 'platform') && 'Admin' || 'Viewer'"
    auth:
      disable_login_form: true    # SSO only, no local passwords
```

`$__file{...}` reads a value from a mounted file, so the secret never appears in the values file.

`role_attribute_path` is a **JMESPath** expression evaluated against the identity provider's claims — here, "if the user is in the `platform` group make them Admin, otherwise Viewer." Group-based access with no manual user management.

---

## 📖 Lesson 8.5 — Passwords done properly

**Wrong:**
```yaml
grafana:
  adminPassword: hunter2      # ❌ this file is in git
```

**Right:**
```bash
kubectl -n monitoring create secret generic grafana-admin \
  --from-literal=admin-user=admin \
  --from-literal=admin-password="$(openssl rand -base64 24 | tr -d '/+=' | head -c 20)"
```

```yaml
grafana:
  admin:
    existingSecret: grafana-admin
    userKey: admin-user
    passwordKey: admin-password
```

Retrieve it:
```bash
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

> ⭐ **In production, use External Secrets Operator or the Secrets Store CSI Driver** so the value lives in AWS Secrets Manager and gets synced in. Then even the cluster does not permanently hold the source of truth, and rotation is automatic.

> ⚠️ **`auth.anonymous.enabled: true` is a trap.** It seems convenient for a read-only wall display. But anonymous users can hit the Grafana **datasource proxy**, which means anyone reaching the URL can run arbitrary PromQL against your Prometheus. Leave it off.

---

## 📖 Lesson 8.6 — Building a panel

Grafana alone will not teach you what to watch. Start with the **RED** method for services and **USE** for resources.

**RED** (per service): **R**ate, **E**rrors, **D**uration.

```promql
# Rate - requests per second
sum(rate(http_requests_total{job="my-app"}[5m]))

# Errors - percentage of 5xx
100 * sum(rate(http_requests_total{job="my-app",status=~"5.."}[5m]))
      / sum(rate(http_requests_total{job="my-app"}[5m]))

# Duration - p95
histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{job="my-app"}[5m])))
```

**USE** (per resource): **U**tilisation, **S**aturation, **E**rrors.

```promql
# Node CPU utilisation %
100 * (1 - avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m])))

# Saturation - CPU run queue waiting
node_load5 / on(instance) count by (instance) (node_cpu_seconds_total{mode="idle"})

# Errors - network drops
rate(node_network_receive_drop_total[5m])
```

### Panel tips that make dashboards usable

1. **Set units.** A panel showing `3221225472` is useless; set unit to `bytes(IEC)` and it reads `3 GiB`.
2. **Use `$__rate_interval`, not a hard-coded `[5m]`.** Grafana computes a window appropriate to the current zoom level, so graphs stay correct when you zoom out to 30 days.
3. **Add variables.** A `namespace` dropdown (`label_values(kube_pod_info, namespace)`) turns one dashboard into fifty.
4. **Set thresholds** so red means red.
5. **Legend format**: `{{pod}}` instead of the full label soup.

---

## ✅ Verify

```bash
# 1. Grafana is running and its PVC is bound
kubectl -n monitoring get pods -l app.kubernetes.io/name=grafana
kubectl -n monitoring get pvc -l app.kubernetes.io/name=grafana

# 2. Get the password
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo

# 3. Port-forward
kubectl -n monitoring port-forward svc/kube-prom-stack-grafana 3000:80
```

Then in a second terminal (or your browser at <http://localhost:3000>):

```bash
PASS=$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)

# 4. Health endpoint
curl -s localhost:3000/api/health | jq

# 5. Is the datasource configured AND working?
curl -s -u "admin:$PASS" localhost:3000/api/datasources | jq -r '.[] | "\(.name)\t\(.type)\t\(.url)"'

DSUID=$(curl -s -u "admin:$PASS" localhost:3000/api/datasources | jq -r '.[0].uid')
curl -s -u "admin:$PASS" "localhost:3000/api/datasources/uid/$DSUID/health" | jq
# Expect: "status": "OK"

# 6. Which dashboards loaded?
curl -s -u "admin:$PASS" 'localhost:3000/api/search?type=dash-db' | jq -r '.[] | .title'

# 7. Run a query THROUGH Grafana - proves the whole chain
curl -s -u "admin:$PASS" -X POST localhost:3000/api/ds/query \
  -H 'Content-Type: application/json' \
  -d "{\"queries\":[{\"refId\":\"A\",\"datasource\":{\"uid\":\"$DSUID\"},\"expr\":\"up\",\"instant\":true}],\"from\":\"now-5m\",\"to\":\"now\"}" \
  | jq '.results.A.frames | length'
# Non-zero = the full path Browser → Grafana → Prometheus works.
```

**Then check by eye:**
1. Log in at <http://localhost:3000> as `admin`
2. Dashboards → **Node Exporter / Full** → pick a node → you should see live CPU, memory, disk, network
3. Dashboards → **Kubernetes / Compute Resources / Namespace (Pods)** → choose `monitoring` → see Prometheus's own usage
4. Explore → paste `sum by (pod) (rate(container_cpu_usage_seconds_total[5m]))` → Run

**Pass criteria:** datasource health `OK`; ≥3 dashboards listed; Node Exporter Full shows real numbers; Explore returns data.

---

## ⚠️ Gotchas

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | All dashboards gone after restart | No persistence | `persistence.enabled: true`, and provision from git |
| 2 | "No data" on every panel | Prometheus problem, not Grafana | Check `/targets` first |
| 3 | "No data" on *some* panels | Dashboard written for a different metric-name convention | Check the exact metric name in Explore |
| 4 | Datasource test fails | Wrong in-cluster URL or `access: direct` | Use `proxy` and the full `svc.cluster.local` name |
| 5 | Dashboard import fails at startup | No internet from the pod | Use ConfigMap dashboards instead of `gnetId` |
| 6 | Panels broke after an upgrade | Unpinned `revision` | Pin it |
| 7 | Ingress has no address | Missing subnet tags, or controller not installed | Phase 2 tags; install the ALB controller |
| 8 | Grafana redirect loop behind an ALB | Grafana serving HTTPS behind a TLS-terminating LB | Serve HTTP internally; terminate at the ALB |
| 9 | Login form rejects the right password | `existingSecret` keys mismatched | Key names must match `userKey`/`passwordKey` exactly |
| 10 | Anyone on the internet can query your metrics | `auth.anonymous` on, or a LoadBalancer Service | Turn both off |
| 11 | ALB bill is huge | One ALB per Ingress | Share with `group.name` |
| 12 | Downtime on every Grafana upgrade | RWO volume forces `Recreate` strategy | Expected; or drop persistence once dashboards are in git |

---

## ⭐ Best practices

| Practice | Lab | Production |
|---|---|---|
| Access | port-forward | Ingress + SSO + `inbound-cidrs` |
| Auth | admin password | **SSO**, `disable_login_form: true` |
| Dashboards | UI clicking | **git → ConfigMap → sidecar** |
| Datasource | auto | auto + a **read-only** service account |
| Persistence | on | on, but dashboards are in git anyway |
| Secrets | k8s Secret | **AWS Secrets Manager** via External Secrets |
| HA | 1 replica | 2+ replicas with an **external database** (RDS Postgres) |
| Alerting | Alertmanager | Alertmanager (keep alerting in Prometheus, not Grafana, so it survives Grafana being down) |

> ⭐ **Keep alerting in Prometheus/Alertmanager, not in Grafana.** Grafana has its own alerting engine now, and it is fine, but rules that live with Prometheus keep working if Grafana is down or being upgraded — and Grafana is the component you restart most.

### Amazon Managed Grafana?

| | Self-hosted | Amazon Managed Grafana |
|---|---|---|
| Cost | node capacity + 10 GB EBS | **$9/editor/mo, $5/viewer/mo** |
| Upgrades | you | AWS |
| SSO | you wire it | IAM Identity Center built in |
| Plugins | any | curated list |

For a 50-person org that is $250+/month versus roughly $10 of EBS. Self-hosting Grafana is genuinely cheap and not hard. AMG makes most sense when you want the SSO and audit story handed to you.

---

## 📝 Quiz — Phase 8

1. Grafana shows "No data" on every panel. Where do you look first, and why?
2. What does Grafana actually store, given it stores no metrics?
3. Why should dashboards live in git rather than only on a persistent volume? Give three reasons.
4. Why must a datasource use `access: proxy` for an in-cluster URL?
5. Why pin `revision` when importing a dashboard by `gnetId`?
6. Explain the risk of `auth.anonymous.enabled: true`, beyond "people can see dashboards."
7. Your Ingress has had no address for 20 minutes. Name two likely causes.
8. What is `$__rate_interval` and why is it better than `[5m]`?
9. Write the three RED queries for a service called `checkout`.
10. Why keep alerting in Alertmanager rather than Grafana?
11. Ten Ingresses just cost you $160/month. What annotation fixes that?
12. Why does enabling Grafana persistence cause downtime on every upgrade?

**Answers:** `11-quiz-answers.md`

---

**Next:** [`09-argocd-gitops.md`](09-argocd-gitops.md) — GitOps.
