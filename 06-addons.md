# Phase 6 — Add-ons, Networking, and Storage

> **Time:** ~5 minutes.
> This phase is where Prometheus's disks, DNS, and pod density all get set up. Skip it and Phase 7 fails.

---

## 📖 Lesson 6.1 — What an EKS add-on is

An **add-on** is a piece of software EKS installs and patches for you. Instead of `helm install aws-vpc-cni` and remembering to upgrade it, you say `aws eks create-addon --addon-name vpc-cni` and AWS handles version compatibility.

| Add-on | Job | Required? |
|---|---|---|
| `vpc-cni` | Gives every pod a VPC IP | ✅ Yes |
| `coredns` | Cluster DNS | ✅ Yes |
| `kube-proxy` | Service routing | ✅ Yes |
| `eks-pod-identity-agent` | Hands AWS creds to pods | Strongly recommended |
| `aws-ebs-csi-driver` | Persistent disks | ✅ For Prometheus |
| `metrics-server` | `kubectl top`, HPA | Strongly recommended |
| `aws-efs-csi-driver` | Shared NFS storage | If you need RWX |
| `amazon-cloudwatch-observability` | CloudWatch metrics + logs | Alternative to this stack |

> ⚠️ **The first three are installed automatically as "self-managed" versions when you create a cluster.** Running `create-addon` for them converts them to EKS-managed. That is what you want — otherwise nothing ever patches them. Use `--resolve-conflicts OVERWRITE` on first install to take ownership.

**Ordering matters.** Our Terraform encodes it:

```
node group ready
   └─▶ eks-pod-identity-agent        (nothing else can use Pod Identity until this runs)
         ├─▶ vpc-cni                 (needs its Pod Identity role)
         └─▶ aws-ebs-csi-driver      (needs its Pod Identity role)
   └─▶ coredns, kube-proxy, metrics-server
```

> ⚠️ **CoreDNS must depend on the node group.** CoreDNS is a Deployment; with zero nodes its pods stay `Pending` and the add-on never reaches `ACTIVE`. `terraform apply` then fails with a timeout that looks like a bug in the add-on. It is not — there was nowhere to run.

---

## 📖 Lesson 6.2 — The VPC CNI, and prefix delegation

**CNI** = Container Network Interface, the plugin that gives a pod its network.

Most Kubernetes distributions use an **overlay network**: pods get fake IPs (`10.244.x.x`) and traffic is wrapped in an extra tunnel. Simple, but adds latency and makes debugging harder.

The **AWS VPC CNI** does something different: **each pod gets a real IP from your subnet.** Benefits:

- ✅ No encapsulation overhead — full network performance
- ✅ Security Groups and VPC Flow Logs work on pods directly
- ✅ Anything in the VPC can reach a pod IP directly

The cost: **you can run out of IPs**, as covered in Phase 4.

### How the CNI allocates IPs

An EC2 instance can attach a limited number of ENIs, each holding a limited number of secondary IPs. The CNI keeps a warm pool ready so pods start instantly.

**Without prefix delegation:** IPs are grabbed one at a time. `max_pods = (ENIs × (IPs_per_ENI − 1)) + 2`.

**With prefix delegation:** the CNI assigns a `/28` **prefix** (16 addresses) to an ENI in one operation.

```
t3.large:  3 ENIs × 12 IPs
  without prefixes:  (3 × 11) + 2  =  35 pods
  with prefixes:     3 × 12 × 16   =  576 → capped at 110 by kubelet default
```

Turning it on:

```hcl
configuration_values = jsonencode({
  env = {
    ENABLE_PREFIX_DELEGATION = "true"
    WARM_PREFIX_TARGET       = "1"
  }
})
```

- `ENABLE_PREFIX_DELEGATION` — the switch.
- `WARM_PREFIX_TARGET = "1"` — keep one spare prefix ready. Higher numbers mean faster pod starts but more IPs held.

> ⚠️ **Two caveats.** (1) Prefix delegation needs **Nitro-based** instances — that is anything from m5/c5/t3 onward, so effectively everything modern, but not m4/c4/t2. (2) A `/28` must be **contiguous** free space in your subnet. In a long-lived, fragmented subnet the CNI may fail to find one. Start with clean, generously-sized subnets.

> ⚠️ **Changing this setting does not affect existing nodes.** `max-pods` is baked in at node boot. You must replace the nodes for it to take effect. Set it before or alongside node group creation.

### Other CNI settings worth knowing

| Variable | Effect |
|---|---|
| `WARM_IP_TARGET` | Spare IPs to keep. Low = fewer IPs used, slower pod starts |
| `MINIMUM_IP_TARGET` | Floor for the warm pool |
| `AWS_VPC_K8S_CNI_EXTERNALSNAT` | `true` if pods must keep their real IP when leaving the VPC (e.g. through a Transit Gateway) |
| `ENABLE_POD_ENI` | Security groups per pod |
| `enableNetworkPolicy` | Enables Kubernetes NetworkPolicy enforcement (we turn this on) |

---

## 📖 Lesson 6.3 — CoreDNS

CoreDNS answers name lookups inside the cluster. `http://my-service` resolves to a Service IP because of it.

A Service gets an automatic name in this shape:

```
<service>.<namespace>.svc.cluster.local
```

So `prometheus.monitoring.svc.cluster.local`. Within the same namespace, just `prometheus` works.

> ⚠️ **The default 2 replicas is a fixed number, not a ratio.** As your cluster grows, DNS becomes the bottleneck, and the symptom is bizarre: intermittent, random timeouts in unrelated services. Rule of thumb: **1 CoreDNS replica per 8–16 nodes**, minimum 2. Consider the `cluster-proportional-autoscaler` for clusters that change size.

> ⚠️ **`ndots:5` — the classic Kubernetes DNS performance trap.** Kubernetes sets `ndots:5` in every pod's `/etc/resolv.conf`. Any name with fewer than 5 dots gets tried against every search domain first. Looking up `api.github.com` (2 dots) generates **five** failed queries before the correct one. On a busy cluster this quadruples DNS load. Two fixes: use fully-qualified names with a trailing dot (`api.github.com.`), or set `dnsConfig.options` per pod to lower `ndots`.

---

## 📖 Lesson 6.4 — Storage, and the AZ trap

### Volumes, PVs, PVCs, StorageClasses

| Object | Meaning |
|---|---|
| **PersistentVolume (PV)** | An actual disk that exists |
| **PersistentVolumeClaim (PVC)** | "I want a 50 GB disk" — a request |
| **StorageClass** | A recipe for making PVs on demand |
| **CSI driver** | The plugin that talks to AWS to create real EBS volumes |

Flow: pod → PVC → StorageClass → CSI driver → real EBS volume → PV → bound to the PVC.

### gp2 vs. gp3

EKS ships a default `gp2` StorageClass. **Always replace it with gp3.**

| | gp2 | gp3 |
|---|---|---|
| IOPS | 3 per GB (so 50 GB = 150 IOPS 😬) | **3,000 baseline regardless of size** |
| Throughput | scales with size | 125 MB/s baseline |
| Price | baseline | **~20% cheaper** |
| Tunable IOPS | ❌ | ✅ up to 16,000 |

gp3 is cheaper *and* faster. There is no scenario where gp2 wins.

### The StorageClass

```yaml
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
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
reclaimPolicy: Delete
```

**`volumeBindingMode: WaitForFirstConsumer` is the most important line here.**

> ⚠️ **An EBS volume lives in exactly one Availability Zone. A pod in a different AZ cannot mount it. Ever.**
>
> With the default `Immediate` binding, the volume is created the moment the PVC appears — in a random AZ, before the scheduler has picked a node. If the pod is then scheduled elsewhere, it is stuck `Pending` **forever**, with the message `volume node affinity conflict`.
>
> `WaitForFirstConsumer` reverses the order: the scheduler picks a node first, *then* the volume is created in that node's AZ. This turns a permanent failure into a non-issue. **Every EBS StorageClass should have it.**

**`allowVolumeExpansion: true`** lets you grow a PVC later by editing it. Without it, filling a disk means a full backup-and-restore migration. There is no downside; always set it.

> ⚠️ **You cannot shrink an EBS volume, and you can only expand one every 6 hours.** Growing Prometheus from 50 GB to 200 GB is one-way. Size deliberately.

**`reclaimPolicy: Delete`** deletes the EBS volume when the PVC is deleted. For a lab that is what you want (no orphaned volumes on your bill). **For production data, use `Retain`** so a `kubectl delete pvc` accident does not destroy your data.

> ⚠️ **Deleting a StatefulSet does NOT delete its PVCs, by design.** So after `helm uninstall kube-prom-stack`, the EBS volumes are still there, still billing. Check with `kubectl get pvc -A` and clean up explicitly.

### Removing the old default

```bash
kubectl patch storageclass gp2 \
  -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"false"}}}'
```

> ⚠️ **Two default StorageClasses is undefined behaviour.** Kubernetes picks one arbitrarily and your PVCs land somewhere unexpected. Verify with `kubectl get sc` — exactly one line should say `(default)`.

### EBS vs. EFS

| | EBS | EFS |
|---|---|---|
| Access mode | `ReadWriteOnce` — one node at a time | `ReadWriteMany` — many pods, many AZs |
| AZ-bound | ✅ Yes | ❌ No |
| Performance | Very fast, low latency | Slower, NFS latency |
| Cost | ~$0.08/GB-mo | ~$0.30/GB-mo |
| Use for | **Prometheus, Grafana, databases** | Shared uploads, WordPress-style content |

> ⚠️ **Never put Prometheus on EFS.** Its TSDB does heavy small random writes and memory-mapping; NFS latency makes it slow and it can corrupt on network hiccups. Prometheus wants a local block device. EBS gp3 is correct.

---

## 🔧 Build it — Terraform

The clever bit is looking up versions instead of hard-coding them:

```hcl
data "aws_eks_addon_version" "this" {
  for_each           = toset(["vpc-cni", "coredns", ...])
  addon_name         = each.key
  kubernetes_version = aws_eks_cluster.this.version
  most_recent        = true
}
```

This asks AWS "what is the newest version of this add-on that works with my Kubernetes version?" — so bumping `kubernetes_version` automatically pulls compatible add-ons.

```hcl
resolve_conflicts_on_create = "OVERWRITE"
resolve_conflicts_on_update = "PRESERVE"
```

| Value | Meaning |
|---|---|
| `NONE` | Fail if anything differs |
| `OVERWRITE` | AWS's config wins |
| `PRESERVE` | Keep your manual changes |

**OVERWRITE on create** takes clean ownership of the self-managed version EKS pre-installed. **PRESERVE on update** means a version bump does not wipe customisations you made. This pairing is the sane default.

```hcl
pod_identity_association {
  role_arn        = aws_iam_role.ebs_csi.arn
  service_account = "ebs-csi-controller-sa"
}
```

Wires the add-on's ServiceAccount to an IAM role in one block — no OIDC, no annotations.

---

## 🔧 The kube-proxy fix (do not skip)

```bash
aws eks update-addon --cluster-name "$CLUSTER_NAME" \
  --addon-name kube-proxy --resolve-conflicts OVERWRITE \
  --configuration-values '{"metricsBindAddress":"0.0.0.0:10249"}'
```

> ⚠️ **By default kube-proxy binds `/metrics` to `127.0.0.1:10249`.** Prometheus runs in a different pod, so it gets `connection refused`, and you get a permanently-red target in the UI on day one. This one-liner fixes it. If you cannot change it, set `kubeProxy.enabled: false` in the Prometheus values instead — a disabled target beats a permanently broken one.

---

## ✅ Verify

```bash
# 1. All add-ons ACTIVE (not DEGRADED)
aws eks list-addons --cluster-name "$CLUSTER_NAME" --output table
for A in vpc-cni coredns kube-proxy aws-ebs-csi-driver eks-pod-identity-agent metrics-server; do
  echo -n "$A: "
  aws eks describe-addon --cluster-name "$CLUSTER_NAME" --addon-name "$A" \
    --query 'addon.{S:status,V:addonVersion}' --output text 2>/dev/null || echo "not installed"
done

# 2. System pods healthy
kubectl get pods -n kube-system

# 3. Prefix delegation actually on?
kubectl -n kube-system get ds aws-node -o jsonpath='{.spec.template.spec.containers[0].env}' | jq '.[]|select(.name=="ENABLE_PREFIX_DELEGATION")'
# and the result of it:
kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.allocatable.pods}{"\n"}{end}'
#   110 = working.  ~35 = not applied (did you replace the nodes?)

# 4. Exactly ONE default StorageClass
kubectl get storageclass
kubectl get sc -o json | jq '[.items[]|select(.metadata.annotations."storageclass.kubernetes.io/is-default-class"=="true")]|length'

# 5. DNS actually resolves
kubectl run dnstest --rm -it --restart=Never --image=busybox:1.36 \
  -- nslookup kubernetes.default.svc.cluster.local

# 6. Can we really create an EBS volume? (the real end-to-end test)
cat <<'YAML' | kubectl apply -f -
apiVersion: v1
kind: PersistentVolumeClaim
metadata: { name: test-pvc }
spec:
  accessModes: ["ReadWriteOnce"]
  resources: { requests: { storage: 1Gi } }
YAML

# WaitForFirstConsumer means it stays Pending until a pod uses it. That is CORRECT.
kubectl get pvc test-pvc
kubectl run pvc-test --image=public.ecr.aws/docker/library/busybox:1.36 --restart=Never \
  --overrides='{"spec":{"containers":[{"name":"pvc-test","image":"public.ecr.aws/docker/library/busybox:1.36","command":["sleep","60"],"volumeMounts":[{"name":"d","mountPath":"/data"}]}],"volumes":[{"name":"d","persistentVolumeClaim":{"claimName":"test-pvc"}}]}}'
kubectl wait --for=condition=Ready pod/pvc-test --timeout=120s
kubectl get pvc test-pvc     # should now be Bound
kubectl delete pod pvc-test; kubectl delete pvc test-pvc

# 7. metrics-server works
kubectl top nodes
kubectl top pods -A --sort-by=memory | head

# 8. kube-proxy metrics reachable (the Phase 7 prerequisite)
NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
kubectl run curltest --rm -it --restart=Never --image=curlimages/curl:8.10.1 \
  -- curl -s -m 5 "http://${NODE_IP}:10249/metrics" | head -3
```

**Pass criteria:** all add-ons `ACTIVE`; `allocatable.pods` = 110; exactly 1 default StorageClass; DNS resolves; the PVC reaches `Bound`; `kubectl top nodes` returns numbers; kube-proxy metrics return text.

---

## ⚠️ Gotchas

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | Add-on stuck `CREATING`/`DEGRADED` | No nodes to run on | Create the node group first |
| 2 | `max-pods` still 35 after enabling prefixes | Existing nodes keep boot-time config | Replace the nodes |
| 3 | CNI cannot find a `/28` | Subnet fragmented | Bigger/cleaner subnets |
| 4 | PVC `Pending` forever, `volume node affinity conflict` | `Immediate` binding put the volume in the wrong AZ | `WaitForFirstConsumer` |
| 5 | PVC `Pending`, `failed to provision` | EBS CSI has no IAM permissions | Check the Pod Identity association |
| 6 | PVCs land on gp2 unexpectedly | Two default StorageClasses | Unset the gp2 default |
| 7 | Random intermittent DNS timeouts | CoreDNS under-replicated | Scale to 1 per 8–16 nodes |
| 8 | DNS load 5× higher than expected | `ndots:5` search-domain expansion | FQDN with trailing dot, or tune `dnsConfig` |
| 9 | `kubectl top` says `metrics not available` | metrics-server not installed, or <30s since start | Install; wait |
| 10 | kube-proxy target red in Prometheus | `metricsBindAddress` is 127.0.0.1 | The update-addon command above |
| 11 | EBS volumes still billing after uninstall | StatefulSet PVCs are never auto-deleted | `kubectl delete pvc -n monitoring --all` |
| 12 | Cannot expand a PVC | `allowVolumeExpansion` false, or <6h since last resize | Set it; wait |

---

## ⭐ Best practices

| Practice | Lab | Production |
|---|---|---|
| Add-on versions | `most_recent` | **Pinned**, upgraded deliberately after testing |
| Add-on IAM | Pod Identity | Pod Identity |
| CoreDNS replicas | 2 | 1 per 8–16 nodes, with a PDB and anti-affinity |
| StorageClass | gp3 default | gp3 default + a `gp3-retain` class for data you cannot lose |
| `reclaimPolicy` | `Delete` | **`Retain`** for stateful data |
| Encryption | default AWS key | **Customer-managed KMS key** |
| Volume expansion | on | on, with alerts at 75% full |
| NetworkPolicy | enabled, unused | **Default-deny per namespace**, then allow explicitly |

A default-deny NetworkPolicy is a five-line file with a huge security payoff:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: default-deny-ingress, namespace: demo }
spec:
  podSelector: {}        # {} means EVERY pod in this namespace
  policyTypes: ["Ingress"]
  # no ingress rules listed = deny all inbound
```

---

## 📝 Quiz — Phase 6

1. Why must the CoreDNS add-on depend on the node group in Terraform?
2. What does the AWS VPC CNI do differently from an overlay CNI, and what is the price of that choice?
3. Prefix delegation takes a t3.large from 35 to 110 pods. Why does enabling it on a running cluster change nothing until you act further?
4. Explain `volumeBindingMode: WaitForFirstConsumer` and the exact failure it prevents.
5. Name two reasons gp3 beats gp2 on every axis.
6. You have two default StorageClasses. What happens?
7. Why should Prometheus never use EFS?
8. What is `ndots:5` and what performance problem does it cause?
9. You ran `helm uninstall` on the monitoring stack but EBS charges continue. Why?
10. What is the difference between `resolve_conflicts_on_create = OVERWRITE` and `on_update = PRESERVE`, and why that pairing?
11. Why is kube-proxy's `metricsBindAddress` a problem, and what are the two acceptable fixes?

**Answers:** `11-quiz-answers.md`

---

**Next:** [`07-prometheus.md`](07-prometheus.md) — monitoring.
