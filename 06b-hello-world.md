# Phase 6B — Your First Web Server (Node Group, Pod, Service)

> **Time:** ~8 minutes.
> Until now you have built a cluster with nothing in it. This phase puts a real, correctly-configured web server on it — running on its own dedicated node group — and gives Prometheus something worth watching.

---

## 📖 Lesson 6B.1 — The ladder of Kubernetes objects

You almost never create a Pod directly. Each object below wraps the one above it and adds something.

```
Pod          one or more containers that share an IP and lifetime
 └─ ReplicaSet    keeps exactly N identical pods alive
     └─ Deployment    manages ReplicaSets so you can roll out and roll back
         └─ Service       one stable name + IP for whichever pods exist now
             └─ Ingress       HTTP routing from outside the cluster
```

**Why not just create a Pod?** A bare Pod is a pet. If the node dies, the pod dies with it and nothing brings it back. A **Deployment** is a promise: *"three of these, always."* Kill one and a replacement appears in seconds.

**Why a Service?** Pod IPs change constantly. A Service gets a stable virtual IP and a DNS name (`hello-world.web.svc.cluster.local`) that automatically points at whichever pods are currently healthy.

**How a Deployment rolls out a new version:**

```
v1: ReplicaSet-abc  [pod pod pod]      ← 3 running
    ↓ you change the image
v2: ReplicaSet-def  [pod]              ← 1 new pod starts
v1: ReplicaSet-abc  [pod pod pod]      ← old ones still serving
    ↓ new pod passes its readiness probe
v2: ReplicaSet-def  [pod pod]
v1: ReplicaSet-abc  [pod pod]          ← one old pod removed
    ↓ … repeat …
v2: ReplicaSet-def  [pod pod pod]      ← done
```

The old ReplicaSet is kept (scaled to zero) so `kubectl rollout undo` is instant.

---

## 📖 Lesson 6B.2 — Labels, selectors, node selectors, taints

Four related ideas that beginners blend together. They are not the same thing.

| Concept | Lives on | Means |
|---|---|---|
| **Label** | any object | A key=value sticker. `app=hello-world`. |
| **Selector** | Service, Deployment | "Find objects with these labels." |
| **nodeSelector** | Pod | "I will only run on nodes with this label." |
| **Taint** | Node | "Keep out, unless you carry a matching toleration." |
| **Toleration** | Pod | "I am allowed past that taint." |

**The crucial pairing:** `nodeSelector` and taints work in *opposite directions* and you usually need **both**.

- A `nodeSelector` **attracts** — it narrows where a pod may go.
- A taint **repels** — it stops other pods coming in.

Use only a `nodeSelector` and your web pods land on the web nodes, but so does everything else — you have not isolated anything. Use only a taint and your web pods are repelled along with everyone else, unless you also add a toleration.

```
Web node:  label workload-type=web     taint dedicated=web:NoSchedule
                    ▲                             ▲
                    │ pod's nodeSelector          │ pod's toleration
                    │ matches → allowed here      │ lets it past the taint
                Both are required.
```

**The three taint effects:**

| Effect | Meaning |
|---|---|
| `NoSchedule` | New pods without a toleration are rejected. Already-running pods stay. |
| `NoExecute` | Same, **plus it evicts** pods already running that lack the toleration. |
| `PreferNoSchedule` | A soft hint. The scheduler avoids the node if it can, but will use it. |

> ⚠️ **`NoExecute` on a live node group evicts everything immediately.** People add it thinking it is "stronger `NoSchedule`" and take down workloads they forgot were there. Start with `NoSchedule`.

---

## 📖 Lesson 6B.3 — Why a *dedicated* node group?

You already have a `default` node group. Why build a second one just for web servers?

1. **Blast radius.** A memory-leaking web pod on a shared node can trigger node-level memory pressure and get CoreDNS or Prometheus evicted alongside it. Separate node groups mean a bad web deploy cannot blind your monitoring.
2. **Right-sizing.** Web servers want many small, cheap nodes. Databases and Prometheus want fewer large ones. One node group cannot be both.
3. **Cost.** A stateless web tier is a perfect Spot candidate. Your system tier is not. Separate groups let you mix.
4. **Independent upgrades.** You can roll the web nodes on a Tuesday and the system nodes on a Thursday.

**The common production pattern is three groups:**

| Group | Capacity | Taint | Runs |
|---|---|---|---|
| `system` | On-Demand, small | `CriticalAddonsOnly` | CoreDNS, controllers, Karpenter |
| `general` | On-Demand | none | Prometheus, stateful things |
| `web` | **Spot** | `dedicated=web` | Stateless HTTP workloads |

> ⭐ **The cost trade-off is real but bounded.** A dedicated node group has a floor: `min_size` nodes are running and billed even at 3am with zero traffic. Two `t3.medium` on-demand is about $60/month. That is the price of isolation. If you cannot justify it, use `PreferNoSchedule` instead of `NoSchedule` and let the nodes be shared under pressure — or move to Karpenter, which provisions per-pod and has no idle floor.

---

## 📖 Lesson 6B.4 — The three probes

This is the part most people get wrong, and it causes outages.

| Probe | Question | On failure |
|---|---|---|
| **startupProbe** | "Has it finished booting?" | Keeps retrying; **disables the other two** until it passes |
| **readinessProbe** | "Should traffic go here *right now*?" | Pod is **removed from the Service**. Not restarted. |
| **livenessProbe** | "Is it permanently wedged?" | Container is **restarted**. |

```yaml
startupProbe:
  httpGet: { path: /healthz, port: http }
  periodSeconds: 2
  failureThreshold: 15        # 2 × 15 = up to 30 seconds to boot

readinessProbe:
  httpGet: { path: /healthz, port: http }
  periodSeconds: 5
  failureThreshold: 3

livenessProbe:
  httpGet: { path: /healthz, port: http }
  periodSeconds: 10
  failureThreshold: 6         # deliberately loose
```

> ⚠️ **The classic outage: an aggressive liveness probe.** Your app calls a database. The database gets slow. The liveness probe times out. Kubernetes restarts the container. The restarted container reconnects, hammering the already-struggling database. Every replica does this simultaneously. A slow dependency becomes a total outage, and the restart storm hides the real cause.
>
> **Rules:** the liveness probe should test *only* whether the process is wedged — never a dependency. Keep it loose (high `failureThreshold`). If in doubt, **omit the liveness probe entirely.** A readiness probe alone is safe: it removes bad pods from traffic without the restart feedback loop.

> ⚠️ **The other classic: no startup probe on a slow app.** A Java app takes 45 seconds to boot. The liveness probe starts checking at 10 seconds, fails, restarts the container — forever. `CrashLoopBackOff` with perfectly healthy code. A `startupProbe` fixes this cleanly.

### `preStop` and the 502 problem

```yaml
lifecycle:
  preStop:
    exec:
      command: ["/bin/sh", "-c", "sleep 10"]
```

When a pod is deleted, two things happen **in parallel**, not in order:

1. The endpoint is removed from the Service (and from the ALB's target list)
2. `SIGTERM` is sent to the container

Step 2 often wins. The container stops accepting connections while the load balancer is still sending traffic → **502s on every deploy**. A `preStop` sleep holds the container open long enough for the deregistration to propagate. Ten seconds covers most cases; ALB deregistration delay may need 30.

---

## 📖 Lesson 6B.5 — Requests, limits, and the CPU-limit trap

```yaml
resources:
  requests:
    cpu: 50m           # 50 millicores = 0.05 of one core
    memory: 64Mi
  limits:
    memory: 128Mi
```

- **requests** = what the scheduler *reserves*. It is how Kubernetes decides whether a pod fits on a node.
- **limits** = the hard ceiling.

> ⚠️ **Omitting requests is the single most common production mistake.** With no request, the scheduler assumes the pod needs nothing and packs nodes until they collapse. It also puts your pod in the `BestEffort` QoS class — first to be evicted under memory pressure.

**Notice there is no CPU limit.** This is deliberate, and it is the same reasoning as Prometheus in Phase 7:

- **CPU is compressible.** Hitting a CPU limit causes *throttling* — your app just goes slow, adding latency at exactly the worst moment.
- **Memory is not compressible.** Hitting a memory limit means the OOM killer terminates the container.

So: **set a memory limit** (a genuine safety net for the node) and **set a CPU request but no CPU limit** (guaranteed share, free to burst into idle capacity).

### QoS classes, briefly

| Class | Condition | Eviction order |
|---|---|---|
| `Guaranteed` | limits == requests, both set | Last |
| `Burstable` | requests set, limits differ or missing | Middle ← **we are here** |
| `BestEffort` | nothing set | **First** |

---

## 📖 Lesson 6B.6 — Spreading pods so a failure is survivable

```yaml
topologySpreadConstraints:
  - maxSkew: 1
    topologyKey: topology.kubernetes.io/zone
    whenUnsatisfiable: ScheduleAnyway
    labelSelector:
      matchLabels:
        app.kubernetes.io/name: hello-world
```

Without this, all three replicas can land on **one node** — and one node failure is a full outage, despite "three replicas" looking safe.

| Field | Meaning |
|---|---|
| `topologyKey` | The label defining a "zone" of failure — an AZ, or a hostname |
| `maxSkew: 1` | The busiest and emptiest zone may differ by at most 1 pod |
| `whenUnsatisfiable` | `DoNotSchedule` = a hard rule; `ScheduleAnyway` = a preference |

> ⭐ **Use `ScheduleAnyway` unless you truly mean it.** `DoNotSchedule` leaves pods `Pending` forever rather than placing them imperfectly — which turns a minor imbalance into an outage. Spread across **both** zone and hostname, as our manifest does.

---

## 🔧 Build it — Terraform

File: `terraform/09-webserver-nodegroup.tf`

```hcl
resource "aws_eks_node_group" "web" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "web"
  node_role_arn   = aws_iam_role.node.arn     # reuse - web nodes need nothing extra
  subnet_ids      = [for s in aws_subnet.private : s.id]

  ami_type       = "AL2023_x86_64_STANDARD"
  capacity_type  = var.web_node_capacity_type
  instance_types = var.web_node_instance_types   # a LIST, so Spot has options

  scaling_config {
    desired_size = var.web_node_desired_size
    min_size     = var.web_node_min_size
    max_size     = var.web_node_max_size
  }

  labels = {
    "workload-type" = "web"
  }

  dynamic "taint" {
    for_each = var.web_node_taint_enabled ? [1] : []
    content {
      key    = "dedicated"
      value  = "web"
      effect = "NO_SCHEDULE"
    }
  }

  lifecycle {
    ignore_changes = [scaling_config[0].desired_size]
  }
}
```

**`dynamic "taint"` explained.** A `dynamic` block generates zero or more copies of a nested block at plan time. `for_each = var.x ? [1] : []` is the standard idiom for **"include this block only if the flag is true."** With the flag false the list is empty, so no `taint` block is generated at all — which is different from generating an empty one.

**`node_role_arn` is reused** from the default node group on purpose. These nodes need exactly the same AWS permissions — join the cluster, pull images, SSM. Creating a second identical role would be noise. Create a separate role only when the tiers genuinely need different permissions.

> ⚠️ **Terraform writes taint effects in `SCREAMING_CASE` (`NO_SCHEDULE`); Kubernetes YAML uses `CamelCase` (`NoSchedule`).** They are the same thing. Using the wrong one in the wrong place gives a validation error that reads like a typo.

Apply just this piece:

```bash
cd terraform
terraform plan  -target=aws_eks_node_group.web -out=web.plan
terraform apply web.plan
```

> `-target` is fine for a lab or a surgical fix, but it skips dependency resolution. **Do not make it a habit** — always finish with a full, untargeted `terraform apply` to confirm nothing drifted.

---

## 🔧 Build it — AWS CLI

```bash
aws eks create-nodegroup \
  --cluster-name "$CLUSTER_NAME" \
  --nodegroup-name web \
  --node-role "$NODE_ROLE_ARN" \
  --subnets "$PRIV_SUBNET_1" "$PRIV_SUBNET_2" \
  --instance-types t3.medium \
  --ami-type AL2023_x86_64_STANDARD \
  --scaling-config minSize=2,maxSize=6,desiredSize=2 \
  --labels "workload-type=web" \
  --taints "key=dedicated,value=web,effect=NO_SCHEDULE"

aws eks wait nodegroup-active --cluster-name "$CLUSTER_NAME" --nodegroup-name web
```

Then the workload:

```bash
kubectl apply -f k8s/hello-world/01-namespace.yaml
kubectl apply -f k8s/hello-world/02-configmap.yaml
kubectl apply -f k8s/hello-world/03-deployment.yaml
kubectl apply -f k8s/hello-world/04-service.yaml
kubectl apply -f k8s/hello-world/05-pdb-hpa.yaml
kubectl apply -f k8s/hello-world/06-servicemonitor.yaml   # needs Phase 7 CRDs
kubectl -n web rollout status deploy/hello-world
```

Or just run `scripts/06b-hello-world.sh`, which does all of it and verifies as it goes.

---

## 📖 Lesson 6B.7 — Reading the manifests

### The port name chain

This is worth tracing end to end, because a mismatch anywhere breaks it silently.

```
Deployment:  ports: [{ name: http, containerPort: 8080 }]
                          ▲
Service:     ports: [{ name: http, port: 80, targetPort: http }]
                                                        ▲ refers to the container port NAME
Ingress:     backend.service.port.name: http
                                        ▲ refers to the SERVICE port name
```

> ⭐ **Always name your ports and refer to them by name, never by number.** Change the container port from 8080 to 9090 and, with names, nothing else needs editing. With numbers you must find and update three files, and forgetting one gives you a Service that resolves but never answers.

### Why port 8080 and not 80

```yaml
securityContext:
  runAsNonRoot: true
  runAsUser: 101
```

Ports below 1024 are privileged on Linux — binding to port 80 requires root or the `NET_BIND_SERVICE` capability. Since we run as a non-root user (required by the `restricted` Pod Security profile), nginx listens on **8080**. The Service maps port 80 → 8080, so callers still use the normal port. **Nobody outside the pod notices, and you never run a web server as root.**

### `readOnlyRootFilesystem` and the emptyDir dance

```yaml
securityContext:
  readOnlyRootFilesystem: true
volumeMounts:
  - { name: cache, mountPath: /var/cache/nginx }
  - { name: run,   mountPath: /var/run }
  - { name: tmp,   mountPath: /tmp }
```

A read-only root filesystem means an attacker who gets code execution cannot drop a binary. But nginx genuinely needs to write temp files. The pattern is: **lock the root filesystem, then mount a small `emptyDir` at each path the app must write to.**

> ⚠️ **This is where `readOnlyRootFilesystem: true` usually fails.** You set it, the container crashes with a permission error on some path you did not anticipate, and you give up. Do not — read the error, add an `emptyDir` for that path, repeat. It usually takes two or three iterations, and the result is genuinely more secure.

### The sidecar

```yaml
- name: metrics
  image: public.ecr.aws/bitnami/nginx-exporter:1.3.0
  args: ["--nginx.scrape-uri=http://127.0.0.1:8080/stub_status"]
```

A second container in the **same pod**. Containers in a pod share a network namespace, so the exporter reaches nginx on `127.0.0.1` — no Service, no DNS, no network hop. It translates nginx's native status page into Prometheus format on port 9113.

This is the **sidecar pattern**, and it is how you instrument software you cannot modify.

### The Downward API

```yaml
env:
  - name: POD_NAME
    valueFrom:
      fieldRef:
        fieldPath: metadata.name
```

The **Downward API** injects facts about the pod into the pod itself. Our page uses it to display which replica served you — refresh the browser and watch the name change as the Service load-balances.

---

## ✅ Verify

```bash
# 1. The node group exists, with the right label and taint
aws eks describe-nodegroup --cluster-name "$CLUSTER_NAME" --nodegroup-name web \
  --query 'nodegroup.{Status:status,Labels:labels,Taints:taints,Types:instanceTypes}'

kubectl get nodes -L workload-type
kubectl get nodes -o json | jq -r '.items[] | select(.spec.taints)
  | "\(.metadata.name)  \(.spec.taints[].key)=\(.spec.taints[].value):\(.spec.taints[].effect)"'

# 2. Rollout succeeded
kubectl -n web rollout status deploy/hello-world
kubectl -n web get deploy,rs,pods

# 3. ⭐ THE ISOLATION TEST — did pods actually honour the nodeSelector?
for N in $(kubectl -n web get pods -o jsonpath='{.items[*].spec.nodeName}'); do
  echo "$N -> $(kubectl get node "$N" -o jsonpath='{.metadata.labels.workload-type}')"
done
# Every line must say "web". Anything else means isolation failed.

# 4. And did the taint keep OTHERS out? Nothing from kube-system or monitoring
#    should be on a web node (except DaemonSets, which tolerate everything).
kubectl get pods -A -o wide --field-selector spec.nodeName="$(kubectl get nodes -l workload-type=web -o jsonpath='{.items[0].metadata.name}')"

# 5. Spread across AZs?
kubectl -n web get pods -o json | jq -r '.items[].spec.nodeName' | sort | uniq -c

# 6. Endpoints exist — EMPTY means the Service selector matches no pods
kubectl -n web get endpoints hello-world
kubectl -n web describe svc hello-world | grep -A2 Endpoints

# 7. It actually serves
kubectl -n web port-forward svc/hello-world 8080:80 &
sleep 3
curl -s localhost:8080/healthz          # -> ok
curl -s localhost:8080/whoami           # -> a pod name
curl -s localhost:8080/ | head -5

# 8. Metrics sidecar is exporting
curl -s localhost:9113/metrics 2>/dev/null | grep '^nginx_' | head
kubectl -n web port-forward svc/hello-world 9113:9113 &
sleep 3 && curl -s localhost:9113/metrics | grep -c '^nginx_'

# 9. HPA has a reading (<unknown> = metrics-server not ready yet)
kubectl -n web get hpa hello-world

# 10. PDB is satisfiable — ALLOWED DISRUPTIONS must be ≥ 1
kubectl -n web get pdb hello-world

# 11. ⭐ SELF-HEALING — delete every pod and watch them come back
kubectl -n web delete pod -l app.kubernetes.io/name=hello-world
kubectl -n web get pods -w        # Ctrl-C when all are Running again

# 12. ⭐ ZERO-DOWNTIME ROLLOUT — hammer it while it redeploys
kubectl -n web port-forward svc/hello-world 8080:80 &
while true; do curl -s -o /dev/null -w "%{http_code} " localhost:8080/healthz; sleep 0.2; done &
kubectl -n web set image deploy/hello-world nginx=public.ecr.aws/nginx/nginx:1.27
kubectl -n web rollout status deploy/hello-world
# All 200s = maxUnavailable:0 + readiness probe + preStop are doing their job.
kill %2 %1

# 13. Rollback
kubectl -n web rollout history deploy/hello-world
kubectl -n web rollout undo deploy/hello-world

# 14. Prometheus picked it up (after Phase 7)
kubectl -n monitoring port-forward svc/kube-prom-stack-kube-prome-prometheus 9090:9090 &
sleep 5
curl -s --data-urlencode 'query=up{job="hello-world"}' localhost:9090/api/v1/query \
  | jq -r '.data.result[] | "\(.metric.pod)  up=\(.value[1])"'
```

**Pass criteria:**
- ✅ Node group `ACTIVE`, nodes labelled `workload-type=web` and tainted `dedicated=web:NoSchedule`
- ✅ 3 pods `Running`, **every one on a web node**
- ✅ `kubectl get endpoints` lists 3 addresses
- ✅ `/healthz` returns `ok`, `/whoami` returns a pod name
- ✅ HPA shows a percentage, not `<unknown>`
- ✅ PDB shows `ALLOWED DISRUPTIONS: 1`
- ✅ The rollout test returns **only** `200`s
- ✅ Prometheus reports `up=1` for three `hello-world` targets

---

## ⚠️ Gotchas

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | Pods `Pending`, `had untolerated taint` | `nodeSelector` set but no toleration | Add **both** |
| 2 | Pods `Pending`, `didn't match node selector` | Node group label typo, or nodes not up yet | `kubectl get nodes -L workload-type` |
| 3 | Web pods landed on the *default* nodes | `nodeSelector` missing entirely | Add it — the taint alone does not attract |
| 4 | Other workloads landed on web nodes | Taint missing, or set to `PreferNoSchedule` | Use `NoSchedule` |
| 5 | Adding `NoExecute` evicted half the cluster | `NoExecute` evicts *running* pods too | Use `NoSchedule` |
| 6 | `kubectl get endpoints` is empty | Service `selector` does not match pod labels | Compare them character by character |
| 7 | Service resolves but connections refuse | `targetPort` points at a port the container is not listening on | Use the port **name** |
| 8 | `CrashLoopBackOff`, permission denied binding :80 | Non-root cannot bind ports <1024 | Listen on 8080, map 80→8080 in the Service |
| 9 | `CrashLoopBackOff` on a slow-starting app | No `startupProbe`; liveness kills it mid-boot | Add a `startupProbe` |
| 10 | Restart storm during a database slowdown | Liveness probe checks a dependency | Liveness must test only the process; or drop it |
| 11 | 502s on every deploy | Pod stops before the LB deregisters it | `preStop` sleep + `maxUnavailable: 0` |
| 12 | Container crashes with read-only filesystem errors | `readOnlyRootFilesystem` with no writable mounts | `emptyDir` at each path the app writes |
| 13 | Node upgrade hangs forever | `minAvailable` ≥ `replicas` in the PDB | `minAvailable` must be **less than** replicas |
| 14 | HPA shows `<unknown>` | metrics-server missing, or no CPU **request** | Install metrics-server; always set requests |
| 15 | HPA flaps up and down | Scale-down too aggressive | Long `scaleDown.stabilizationWindowSeconds` |
| 16 | ConfigMap edited, nothing changed | ConfigMaps do not restart pods | Bump the pod annotation, or `kubectl rollout restart` |
| 17 | ServiceMonitor exists, no target | `port:` is a number, not the Service port name | Use the name |
| 18 | Pods rejected by the namespace | `restricted` PSA and a non-compliant securityContext | Set `runAsNonRoot`, drop `ALL` caps, `seccompProfile` |
| 19 | All 3 replicas on one node | No `topologySpreadConstraints` | Add them, on zone **and** hostname |
| 20 | Idle web nodes billing at 3am | `min_size` is a floor | Lower `min_size`, or use Karpenter |

---

## ⭐ Best practices

| Practice | Lab | Production |
|---|---|---|
| Node groups | default + web | system (tainted) / general / web (Spot) |
| Web capacity | On-Demand | **Spot**, 4–6 instance types, + termination handler |
| Replicas | 3 | ≥3, spread across 3 AZs |
| CPU limit | **none** | none |
| Memory limit | set | set |
| Probes | all three | all three, liveness deliberately loose |
| `preStop` | 10s | Match the ALB deregistration delay (often 30s) |
| PDB | `minAvailable: 2` | `minAvailable` = replicas − 1, or a percentage |
| Image tag | pinned version | **immutable digest** (`nginx@sha256:…`) |
| Root filesystem | read-only | read-only |
| NetworkPolicy | provided, optional | **default-deny**, then allow explicitly |
| Namespace | `restricted` PSA | `restricted` PSA + ResourceQuota + LimitRange |
| Deployment | `kubectl apply` | **Argo CD** — move these files into `gitops/` (Phase 9) |

### Moving this into GitOps

The point of building it by hand first is to understand it. Now put it under Argo CD:

```bash
mkdir -p gitops/manifests/hello-world
cp k8s/hello-world/*.yaml gitops/manifests/hello-world/
```

```yaml
# gitops/apps/03-hello-world.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: hello-world
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "1"      # after monitoring (wave -1)
spec:
  project: platform
  source:
    repoURL: https://github.com/YOUR-ORG/eks-gitops.git
    targetRevision: main
    path: gitops/manifests/hello-world
  destination:
    server: https://kubernetes.default.svc
    namespace: web
  syncPolicy:
    automated: { prune: true, selfHeal: true }
    syncOptions: ["CreateNamespace=true"]
```

Commit, push, and the cluster follows. Remember to add `web` to the AppProject's allowed destinations.

---

## 📝 Quiz — Phase 6B

1. Why create a Deployment rather than a bare Pod? What specifically do you lose with a Pod?
2. Explain the difference between a `nodeSelector` and a taint, and why a dedicated node group normally needs both.
3. What is the difference between `NoSchedule` and `NoExecute`, and which one has caused an unplanned outage for someone adding it to a live node group?
4. Name the three probes and say exactly what happens when each one fails.
5. Describe the restart-storm outage caused by a liveness probe that checks a database.
6. Why does the manifest set a memory limit but deliberately no CPU limit?
7. What happens to scheduling if you omit `resources.requests` entirely? Name the QoS class you land in.
8. Why does nginx listen on 8080 instead of 80 here?
9. Trace the port-name chain from container to Ingress. Why use names rather than numbers?
10. `kubectl get endpoints hello-world` returns nothing. Where is the bug — the Deployment, the Service, or the Ingress?
11. Your PDB says `minAvailable: 3` and the Deployment has 3 replicas. What breaks, and when?
12. You edited the ConfigMap and the page did not change. Why, and what are two fixes?
13. What is the sidecar pattern, and how does the exporter reach nginx without a Service?
14. Why `whenUnsatisfiable: ScheduleAnyway` rather than `DoNotSchedule`?
15. Give two reasons a `preStop` sleep prevents 502s during a deploy.

**Answers: see Chapter 11.**
