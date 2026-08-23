# Phase 4 — Worker Nodes (Node Groups)

> **Time:** ~7 minutes.
> **Cost started here:** the biggest line on your bill. 2 × t3.large ≈ $121/month.

---

## 📖 Lesson 4.1 — What a node is

A **node** is a normal EC2 instance running three things:

| Component | Job |
|---|---|
| **kubelet** | Talks to the api-server. Starts and stops containers. Reports health. |
| **containerd** | The container runtime. Actually runs the containers. |
| **kube-proxy** | Programs iptables/IPVS so Service IPs route to real pods. |

Plus, on EKS, the **VPC CNI** as a DaemonSet, giving each pod a real VPC IP.

### How a node joins the cluster

1. EC2 boots from an EKS-optimized AMI
2. A bootstrap script reads the cluster name from instance metadata
3. kubelet starts and calls the api-server, authenticating with the **node's IAM role**
4. EKS checks the role has an Access Entry of type `EC2_LINUX` (managed node groups create this for you)
5. Node appears as `Ready`

> ⚠️ If a node never becomes `Ready`, it is nearly always one of: (a) no route to the internet or to ECR, so it cannot pull images; (b) the node role is missing a policy; (c) the security group blocks port 443 to the control plane.

---

## 📖 Lesson 4.2 — Managed node groups vs. self-managed

A **managed node group** is an Auto Scaling Group that EKS creates and babysits.

What "managed" buys you:
- ✅ Node OS upgrades with **automatic cordon + drain**, respecting PodDisruptionBudgets
- ✅ The `EC2_LINUX` access entry created automatically
- ✅ Health checks that replace unhealthy nodes
- ✅ Rolling AMI updates, one node at a time

Self-managed means you build the ASG and write the drain logic yourself. There is almost no reason to do this anymore.

---

## 📖 Lesson 4.3 — Choosing an AMI

| `ami_type` | OS | Notes |
|---|---|---|
| `AL2023_x86_64_STANDARD` | Amazon Linux 2023 | **The current default.** Use this. |
| `AL2023_ARM_64_STANDARD` | AL2023 on Graviton | ~20% cheaper per vCPU, ~40% better price/perf. Requires ARM images. |
| `BOTTLEROCKET_x86_64` | Bottlerocket | Minimal, immutable, no shell. **Best for production security.** |
| `AL2_x86_64` | Amazon Linux 2 | **End of support.** Do not start new clusters here. |
| `*_NVIDIA` / `*_NEURON` | GPU variants | ML workloads |
| `WINDOWS_*` | Windows | Only if you must |

> ⚠️ **AL2 → AL2023 is not a drop-in swap.** The bootstrap mechanism changed from `/etc/eks/bootstrap.sh` to **nodeadm** with YAML config in MIME multipart user data. If you have custom user data, it needs rewriting.

**Graviton is the easiest cost win available**, if your images are multi-arch. Check with `docker manifest inspect <image> | jq '.manifests[].platform'`. Most popular images (nginx, postgres, and everything in this course) support arm64.

---

## 📖 Lesson 4.4 — Sizing, and the max-pods trap

**Bigger nodes are usually better than more small nodes**, because every node carries fixed overhead: kubelet, kube-proxy, CNI, node-exporter, log agent — roughly 0.5 vCPU and 1 GB before any of your workload runs.

| Node | vCPU | RAM | Overhead cost |
|---|---|---|---|
| 10 × t3.small | 20 | 20 GB | ~10 GB gone to overhead |
| 2 × t3.2xlarge | 16 | 64 GB | ~2 GB gone |

But do not go too big either: a single m5.24xlarge failing takes out an enormous blast radius, and one huge node cannot spread across AZs.

**Sweet spot for most clusters: `m5.large` to `m5.2xlarge` (or `t3.large`–`t3.2xlarge` for bursty dev).**

### The max-pods trap

Without prefix delegation, the number of pods a node can run is limited by **how many IPs its ENIs can hold**:

```
max_pods = (ENIs per instance type × (IPs per ENI − 1)) + 2
```

| Instance | ENIs | IPs/ENI | Max pods |
|---|---|---|---|
| t3.small | 3 | 4 | **11** |
| t3.large | 3 | 12 | **35** |
| m5.large | 3 | 10 | **29** |
| m5.4xlarge | 8 | 30 | **234** |

> ⚠️ **A t3.small can run 11 pods total — and 5–6 are already taken by system DaemonSets.** People pick small nodes to save money, then cannot schedule anything, and the error (`Too many pods`) does not mention IP addresses at all.

**Prefix delegation fixes this** (Phase 6): the node grabs `/28` blocks of 16 IPs at a time instead of single IPs, raising a t3.large from 35 to **110** pods (the Kubernetes default cap).

> ⚠️ **Burstable instances (t3/t4g) earn CPU credits.** Run sustained high CPU and you exhaust credits, then get throttled to a fraction of a vCPU. Symptoms look exactly like a mysterious application slowdown. Use `m`/`c` families for anything with steady load, or set `t3` unlimited mode and accept the surcharge.

---

## 📖 Lesson 4.5 — On-Demand vs. Spot

**Spot instances** are AWS's spare capacity at up to **90% off**. The catch: AWS can take them back with **2 minutes' notice**.

| | On-Demand | Spot |
|---|---|---|
| Price | full | 60–90% off |
| Interruption | never | any time, 2-min warning |
| Good for | databases, Prometheus, controllers | stateless web, batch, CI runners |

**How to use Spot safely:**

1. **Give many instance types.** `["m5.large","m5a.large","m5n.large","m6i.large"]` — the more pools, the lower the chance all are reclaimed at once.
2. **Run two node groups**: a small On-Demand one for critical pods, a Spot one for the rest.
3. **Use taints and tolerations** so only opt-in workloads land on Spot.
4. **Run the AWS Node Termination Handler**, or use Karpenter (which handles interruption natively). It listens for the 2-minute warning and drains gracefully.

> ⚠️ **Never put Prometheus on Spot.** It is a StatefulSet with an EBS volume; every interruption means a restart, a re-attach, and a WAL replay. You will have gaps in your data exactly when you need it.

```hcl
# Example: a Spot node group with a taint
resource "aws_eks_node_group" "spot" {
  capacity_type  = "SPOT"
  instance_types = ["m5.large", "m5a.large", "m5n.large", "m6i.large"]

  taint {
    key    = "spot"
    value  = "true"
    effect = "NO_SCHEDULE"   # nothing lands here unless it tolerates the taint
  }
}
```

---

## 🔧 Build it — Terraform, line by line

File: `terraform/05-nodegroup.tf`

### The launch template

You do not strictly need one. But without it you cannot set disk encryption, IMDSv2, or volume tags.

```hcl
resource "aws_launch_template" "node" {
  name_prefix = "${local.cluster_name}-node-"

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = var.node_disk_size_gb
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }
```

| Line | Why |
|---|---|
| `name_prefix` not `name` | Launch templates are immutable-ish; a prefix lets Terraform create the new one before destroying the old |
| `/dev/xvda` | The root device name on AL2023. Bottlerocket uses `/dev/xvdb` for data — **getting this wrong silently creates a second unused disk** |
| `gp3` | Faster **and** ~20% cheaper than gp2. 3000 IOPS baseline included, independent of size. There is no reason to use gp2 anymore. |
| `encrypted = true` | Encryption at rest. Free. Always on. |

> ⚠️ **50 GB, not the 20 GB default.** Container images, logs, and the containerd content store fill 20 GB fast. When the disk hits 85% the kubelet sets `DiskPressure`, evicts pods, and garbage-collects images — which then have to be re-pulled, using more disk. It spirals. 50 GB is the cheap fix.

```hcl
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
```

This is a real security control, so it is worth understanding.

**IMDS** is a magic address, `169.254.169.254`, that any process on an EC2 instance can query to get **the node's IAM credentials**.

- `http_tokens = "required"` forces **IMDSv2**, which needs a PUT to get a session token first. This blocks the classic attack where a server-side-request-forgery bug in your app is tricked into fetching that URL and leaking credentials.
- `http_put_response_hop_limit = 1` means the packet may cross **one** network hop. A process on the host is 1 hop. A process **inside a container** is 2 hops. **So containers cannot reach IMDS at all.**

> ⭐ That last setting is deliberate and correct. It forces your pods to get credentials the right way — through Pod Identity or IRSA — instead of silently inheriting the node's role. If an app breaks after you set this, that app was stealing node credentials, and now you know.

### The node group

```hcl
resource "aws_eks_node_group" "default" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "default"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = [for s in aws_subnet.private : s.id]

  ami_type       = "AL2023_x86_64_STANDARD"
  capacity_type  = var.node_capacity_type
  instance_types = var.node_instance_types

  scaling_config {
    desired_size = var.node_desired_size
    min_size     = var.node_min_size
    max_size     = var.node_max_size
  }

  update_config { max_unavailable = 1 }

  launch_template {
    id      = aws_launch_template.node.id
    version = aws_launch_template.node.latest_version
  }

  lifecycle {
    ignore_changes = [scaling_config[0].desired_size]
  }
}
```

- **`subnet_ids` = private only.** Nodes never need public IPs.
- **`update_config { max_unavailable = 1 }`** — during an AMI or version upgrade, take at most one node down at a time. For a 50-node cluster use `max_unavailable_percentage = 25` instead, or upgrades take all day.
- **`launch_template.version = latest_version`** — pins to the newest revision. Change the template and the node group notices and rolls.

**The `lifecycle` block is important.** If the Cluster Autoscaler or an HPA scales you from 2 nodes to 6, `desired_size` in AWS becomes 6 but your `.tf` still says 2. Without `ignore_changes`, the next `terraform apply` scales you back down — potentially in the middle of your traffic peak. This is a classic production incident.

---

## 🔧 Build it — AWS CLI

```bash
aws eks create-nodegroup \
  --cluster-name "$CLUSTER_NAME" \
  --nodegroup-name default \
  --node-role "$NODE_ROLE_ARN" \
  --subnets "$PRIV_SUBNET_1" "$PRIV_SUBNET_2" \
  --instance-types t3.large \
  --ami-type AL2023_x86_64_STANDARD \
  --capacity-type ON_DEMAND \
  --disk-size 50 \
  --scaling-config minSize=2,maxSize=4,desiredSize=2 \
  --update-config maxUnavailable=1 \
  --labels workload-type=general

aws eks wait nodegroup-active --cluster-name "$CLUSTER_NAME" --nodegroup-name default
```

Note `--subnets` takes **space-separated** values, while `--scaling-config` takes **comma-separated key=value**. The AWS CLI mixes these conventions constantly; when in doubt, `aws eks create-nodegroup help`.

The three node-role policies:

| Policy | Why |
|---|---|
| `AmazonEKSWorkerNodePolicy` | `eks:DescribeCluster` — lets the node find the cluster |
| `AmazonEC2ContainerRegistryPullOnly` | Pull images from ECR |
| `AmazonSSMManagedInstanceCore` | `aws ssm start-session` for debugging, no SSH keys or bastion needed |

> ⭐ **Use `AmazonEC2ContainerRegistryPullOnly`, not `AmazonEC2ContainerRegistryReadOnly`.** Older guides say ReadOnly. PullOnly is a newer, tighter policy that drops the ability to enumerate your registry. Least privilege.

> ⚠️ **`AmazonEKS_CNI_Policy` is deliberately NOT on the node role.** Most tutorials attach it there. That gives every pod on the node the ability to manipulate ENIs and IPs if they can reach IMDS. We attach it to the **VPC CNI add-on's own role** via Pod Identity in Phase 6. That is the current AWS recommendation.

---

## 📖 Lesson 4.6 — Autoscaling: two different things

People confuse these constantly.

| | **HPA** (Horizontal Pod Autoscaler) | **Cluster Autoscaler / Karpenter** |
|---|---|---|
| Scales | **pods** | **nodes** |
| Trigger | CPU/memory/custom metric | pods stuck `Pending` |
| Needs | metrics-server | permissions to change the ASG |

They work together: HPA adds pods → no room → pods go Pending → Cluster Autoscaler adds a node.

**Cluster Autoscaler vs. Karpenter:**

| | Cluster Autoscaler | Karpenter |
|---|---|---|
| How | Changes the ASG desired count | Launches EC2 directly |
| Speed | ~2 min | ~45 sec |
| Instance choice | Whatever the node group says | Picks the cheapest type that fits |
| Bin packing | Poor | Excellent — consolidates nodes automatically |
| Complexity | Low | Medium |

> ⭐ **Recommendation:** start with a managed node group and no autoscaler (this course). Add **Karpenter** when you need cost efficiency at scale. Karpenter's `consolidation` feature alone typically saves 30–50%.

You still want a **small On-Demand managed node group** even with Karpenter, to run Karpenter itself and CoreDNS. Karpenter cannot launch the node it needs to run on.

---

## ✅ Verify

```bash
# 1. Node group is ACTIVE
aws eks describe-nodegroup --cluster-name "$CLUSTER_NAME" --nodegroup-name default \
  --query 'nodegroup.{Status:status,Health:health.issues,Type:amiType,Cap:capacityType,Scale:scalingConfig}' \
  --output json

# 2. Nodes Ready
kubectl wait --for=condition=Ready nodes --all --timeout=300s
kubectl get nodes -o wide

# 3. Are they spread across AZs?
kubectl get nodes -L topology.kubernetes.io/zone,node.kubernetes.io/instance-type

# 4. How many pods can each node actually take?
kubectl get nodes -o json | jq -r '.items[] | "\(.metadata.name)  max-pods=\(.status.allocatable.pods)  cpu=\(.status.allocatable.cpu)  mem=\(.status.allocatable.memory)"'

# 5. Are nodes PRIVATE? (EXTERNAL-IP must be <none>)
kubectl get nodes -o wide | awk '{print $1, $6, $7}'

# 6. Can you actually run something?
kubectl run test --image=public.ecr.aws/docker/library/busybox:1.36 --restart=Never -- echo hello
kubectl wait --for=condition=Ready pod/test --timeout=120s || kubectl describe pod test
kubectl logs test
kubectl delete pod test
```

**Pass criteria:**
- ✅ `status: ACTIVE`, `health.issues: []`
- ✅ 2 nodes `Ready`, in 2 different zones
- ✅ `EXTERNAL-IP` is `<none>` — nodes are private
- ✅ `max-pods` is 110 if prefix delegation is on, ~35 if not
- ✅ The test pod runs and prints `hello`

---

## ⚠️ Gotchas

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | Nodes created but never `Ready` | No route to ECR/internet | Check private route → NAT, or add ECR endpoints |
| 2 | `Too many pods` / pods Pending with plenty of CPU | Hit the max-pods IP limit | Enable prefix delegation, or bigger instances |
| 3 | `NodeCreationFailure: instances failed to join` | Node role missing a policy, or SG blocking 443 | Check the 3 policies; check SG egress |
| 4 | Pods evicted, `DiskPressure` | 20 GB root disk full | 50+ GB |
| 5 | Node group upgrade stuck for hours | A PodDisruptionBudget can never be satisfied | Fix the PDB or scale the deployment up first |
| 6 | Terraform scales you back to 2 nodes | Missing `ignore_changes` on `desired_size` | Add it |
| 7 | App mysteriously slow after a week | t3 CPU credits exhausted | Move to m5/c5, or enable unlimited mode |
| 8 | Spot nodes vanish mid-deploy | Normal Spot behaviour | Multiple instance types + termination handler + On-Demand base |
| 9 | ARM nodes, pods `CrashLoopBackOff` with `exec format error` | Image is amd64-only | Build multi-arch, or use x86 nodes |
| 10 | All nodes in one AZ | Node group given only one subnet | List subnets from every AZ |
| 11 | Cannot SSH to debug | No key pair, no bastion | Use `aws ssm start-session` — that is why we attached the SSM policy |

---

## ⭐ Best practices

| Practice | Lab | Production |
|---|---|---|
| Node groups | 1 | **3+**: system (On-Demand, tainted), general, spot |
| Instance types | 1 | **4–6** per group, so Spot has pools to choose from |
| Disk | 50 GB gp3 | 100 GB gp3, encrypted with a CMK |
| AMI | AL2023 | **Bottlerocket** for security-sensitive workloads |
| IMDS hop limit | 1 | 1 |
| SSH | none | none — SSM only |
| Autoscaling | none | **Karpenter** with consolidation |
| Upgrades | manual | Scheduled monthly, in a maintenance window |
| PDBs | none | On every workload, `minAvailable` ≤ replicas − 1 |

**The "system" node group pattern**, worth adopting early:

```hcl
taint {
  key    = "CriticalAddonsOnly"
  value  = "true"
  effect = "NO_SCHEDULE"
}
```

Then CoreDNS, Karpenter, and controllers tolerate that taint and live on stable On-Demand nodes, while your applications never crowd them out.

---

## 📝 Quiz — Phase 4

1. Name the three processes running on every worker node and what each does.
2. A `t3.small` will not schedule your 8th pod despite low CPU. What is wrong and what is the fix?
3. Why does the launch template set `http_put_response_hop_limit = 1`, and what does it deliberately break?
4. Why do we give the node role `PullOnly` instead of `ReadOnly` for ECR?
5. Why is `AmazonEKS_CNI_Policy` **not** on the node role in this build?
6. What does `ignore_changes = [scaling_config[0].desired_size]` prevent? Describe the incident it stops.
7. Give three rules for using Spot safely, and one workload you should never put on Spot.
8. HPA vs. Cluster Autoscaler — what does each scale, and what triggers each?
9. Your node group upgrade has been stuck for two hours. What is the most likely cause?
10. Why does 50 GB of disk matter when the default is 20 GB? Describe the failure spiral.
11. What is the one thing Karpenter cannot do, that means you still need a managed node group?

**Answers:** `11-quiz-answers.md`

---

**Next:** [`05-access.md`](05-access.md) — who can do what.
