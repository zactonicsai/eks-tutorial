# Phase 1 — What Are We Even Building?

> Zero commands in this phase. Just ideas. Read it once; it makes everything after it easy.

---

## 📖 Lesson 1.1 — Containers, in one minute

Imagine you write a program. It works on your laptop. You send it to a friend and it crashes because their computer has a different version of Python.

A **container** fixes this. It is a box that holds your program *and* everything it needs — the right Python, the right libraries, the right files. Ship the box, and it runs the same everywhere.

**Docker** is the most famous tool for making these boxes. A saved, frozen box is an **image**. A running box is a **container**.

---

## 📖 Lesson 1.2 — Why Kubernetes exists

One container is easy: `docker run`. Now imagine 300 containers across 12 machines, and:

- One machine catches fire. Where do its containers go?
- Traffic triples at lunchtime. Who starts more copies?
- You ship a new version. How do you swap them out without downtime?
- Container A needs to find container B. How, when B's IP changes every restart?

Doing that by hand is impossible. **Kubernetes** (often written **K8s** — K, then 8 letters, then s) is a robot manager that does it for you.

You tell Kubernetes **what you want**, not how to do it:

> "I want 3 copies of my web app running at all times."

Kubernetes then works forever to make reality match that sentence. If a copy dies, it starts another. This is called **desired state** and it is the single most important idea in the whole system.

### The words you must know

| Word | Plain meaning | School analogy |
|---|---|---|
| **Pod** | The smallest unit. Usually one container. | One student |
| **Node** | A machine that runs pods. On AWS, an EC2 instance. | One classroom |
| **Cluster** | All the nodes plus the brain that manages them. | The whole school |
| **Deployment** | "Keep N copies of this pod alive." | "Every class needs 25 students" |
| **Service** | A stable name/IP for a group of pods. | The classroom's room number |
| **Namespace** | A folder to keep things separate. | A grade level |
| **ConfigMap** | Plain settings. | Class rules on the wall |
| **Secret** | Sensitive settings (passwords). | The sealed envelope in the office |
| **DaemonSet** | "Run exactly one of this pod on every node." | One fire extinguisher per classroom |
| **StatefulSet** | Pods with stable names and their own disk. | Assigned lockers |

---

## 📖 Lesson 1.3 — The control plane vs. the data plane

A Kubernetes cluster has two halves.

```
┌──────────────── CONTROL PLANE (the brain) ────────────────┐
│  api-server        the front desk — everything goes here  │
│  etcd              the filing cabinet — stores all state  │
│  scheduler         decides which node each pod goes to    │
│  controller-mgr    the loop that fixes reality            │
└───────────────────────────────────────────────────────────┘
                            ▲  ▼
┌──────────────── DATA PLANE (the muscle) ──────────────────┐
│  Node 1: kubelet + container runtime + your pods          │
│  Node 2: kubelet + container runtime + your pods          │
└───────────────────────────────────────────────────────────┘
```

- **api-server** — every single command, from `kubectl` or from another component, goes through here. It is the only thing that talks to etcd.
- **etcd** — a small database holding the entire truth of the cluster. If you lose etcd, you lose the cluster.
- **scheduler** — a new pod appears with no home. The scheduler looks at every node's free CPU and memory and picks one.
- **controller-manager** — runs the endless loop: *"I want 3 pods. I see 2. Start 1."*
- **kubelet** — the agent on each node. It takes orders and actually starts containers.

---

## 📖 Lesson 1.4 — What EKS is

You *could* run all six of those components yourself on EC2. People do. It is a lot of work: certificates, etcd backups, version upgrades, high availability across three availability zones.

**Amazon EKS (Elastic Kubernetes Service)** runs the control plane for you.

| | You manage | AWS manages |
|---|---|---|
| **DIY on EC2** | everything | nothing |
| **EKS** | worker nodes, your apps | control plane, etcd, upgrades, HA |
| **EKS Auto Mode** | your apps only | control plane *and* nodes |
| **Fargate** | your apps only | everything, per-pod |

You pay **$0.10 per hour ($73/month) per cluster** for the control plane, plus whatever your worker nodes cost.

### What EKS gives you that plain Kubernetes does not

1. A control plane spread across 3 Availability Zones automatically.
2. An HTTPS endpoint you point `kubectl` at.
3. **IAM integration** — you log in with your AWS credentials, not a separate password.
4. **Managed add-ons** — AWS patches the networking and DNS plugins.
5. **Managed node groups** — AWS handles node OS upgrades with graceful draining.

### What EKS does NOT give you

This is where people get surprised.

- ❌ **No access to etcd, scheduler, or controller-manager.** They run in an AWS account you cannot see. *(This causes the single biggest Prometheus gotcha — see Phase 7.)*
- ❌ **No ingress controller.** You install one.
- ❌ **No monitoring.** That is this whole course.
- ❌ **No storage class that works out of the box for real use.** You install the EBS CSI driver.

---

## 📖 Lesson 1.5 — Three ways to run nodes

| Option | How it works | Pros | Cons | Use when |
|---|---|---|---|---|
| **Managed node groups** | AWS makes an Auto Scaling Group of EC2 for you | Simple, predictable, node upgrades handled | Slower to scale (~2 min), you pick instance types | **Learning, and most production.** What we use. |
| **Karpenter** | An open-source controller that launches exactly the right EC2 for pending pods, in ~45 seconds | Fast, big cost savings, no ASG juggling | One more component to run and understand | Big, bursty, cost-sensitive clusters |
| **Fargate** | No nodes at all; each pod gets its own tiny VM | Zero node management | No DaemonSets, no GPUs, no persistent local disk, pricier per vCPU | Small stateless workloads, strict isolation |
| **EKS Auto Mode** | AWS runs Karpenter + core add-ons for you | Least work of all | Less control, extra per-vCPU fee | Teams with no platform engineer |

> **Why DaemonSets matter here:** Prometheus's node-exporter is a DaemonSet. On Fargate you cannot run it, so you lose per-node CPU/memory/disk metrics. That alone rules Fargate out for this course.

---

## 📖 Lesson 1.6 — Why monitoring, and why *this* stack

If you cannot see your cluster you are flying blind. When a customer says "the site is slow," you need to answer three questions in under a minute:

1. **Is it slow?** (metrics)
2. **Which part is slow?** (metrics with labels)
3. **Why?** (logs and traces)

**Prometheus** answers 1 and 2. It is a database built for one job: storing numbers that change over time, each tagged with labels.

The word to learn is **pull**. Most old monitoring tools had agents that *pushed* data to a server. Prometheus does the opposite: it walks around every 30 seconds and **scrapes** an HTTP endpoint called `/metrics` on each thing it watches.

```
Prometheus ──GET /metrics──▶ your app     ◀── every 30 seconds
           ◀── "http_requests_total{path=\"/login\",status=\"200\"} 4821"
```

Why pulling is better: Prometheus always knows whether a target is alive (if the scrape fails, it is down — a free health check), and nothing can flood your monitoring by pushing too hard.

**Grafana** draws pictures of that data. It does not store anything itself; it asks Prometheus.

**Alertmanager** takes "this alert is firing" and decides who to wake up, grouping related alerts so you get one page instead of forty.

### The four pieces you will install

| Piece | Job |
|---|---|
| **Prometheus** | Stores the numbers, evaluates alert rules |
| **Prometheus Operator** | Lets you configure Prometheus with normal Kubernetes YAML instead of a config file |
| **node-exporter** | A DaemonSet exposing CPU/RAM/disk/network of each **node** |
| **kube-state-metrics** | Exposes the *state of Kubernetes objects* — how many pods are Pending, is a Deployment fully rolled out |

> **node-exporter vs. kube-state-metrics** confuses everyone. node-exporter tells you *"this machine is at 90% memory."* kube-state-metrics tells you *"this Deployment wants 3 pods and only has 1."* You need both.

---

## 📖 Lesson 1.7 — Why GitOps and Argo CD

Right now the plan is: you type `helm install`, things appear. That is fine for one person on one cluster. It falls apart fast:

- Six months later, nobody knows what version of anything is running or why.
- Somebody ran `kubectl edit` at 3am to stop an outage and never wrote it down.
- Your staging and production clusters have quietly drifted apart.

**GitOps** fixes it with one rule:

> **Git is the only source of truth. A robot makes the cluster match git.**

You never run `kubectl apply` in production. You open a pull request. Someone reviews it. It merges. **Argo CD** notices within three minutes and applies it.

You get, for free:

- **Full history** — `git log` is your change log
- **Code review** on infrastructure
- **Instant rollback** — `git revert`, and the cluster follows
- **Drift correction** — someone hand-edits the cluster, Argo puts it back
- **Disaster recovery** — a brand new cluster + one `kubectl apply` rebuilds everything

**Argo CD vs. Flux:** both are excellent CNCF graduated projects. Argo CD has a great web UI and an explicit `Application` object, which is much easier to learn. Flux is lighter and more composable. This course uses Argo CD because you can *see* what is happening.

---

## ⭐ Best practices from day one

1. **Least privilege everywhere.** Nodes get the smallest IAM role possible. Pods get their own roles via Pod Identity — never the node's role.
2. **Everything in code.** If you clicked it in the console, it does not exist. Nobody can reproduce it.
3. **Nodes in private subnets.** A worker node never needs a public IP.
4. **Pin versions.** `targetRevision: 65.5.0`, not `latest`. Reproducibility beats freshness.
5. **Tag everything.** Six months from now, "what is this $400 line on the bill?" needs an answer.
6. **Set requests on every container.** Without them the scheduler assumes zero and stuffs nodes until they die.
7. **Plan the teardown before the build.** Know how you will delete it.

---

## 📝 Quiz — Phase 1

1. In one sentence, what is the difference between a **pod** and a **node**?
2. Which control-plane component decides *which node* a new pod runs on?
3. Name **three** control-plane components you cannot reach on EKS, and say why that matters for monitoring.
4. Prometheus **pulls** rather than pushes. Give two concrete advantages.
5. You need per-node disk-usage metrics. Which component provides them — node-exporter or kube-state-metrics?
6. Your cluster costs $73/month before you run a single pod. What is that fee for?
7. Someone runs `kubectl scale deploy/api --replicas=10` by hand on a GitOps-managed cluster. What does Argo CD do, and after roughly how long?
8. Why is Fargate a poor fit for this monitoring stack?

**Answers:** `11-quiz-answers.md`

---

**Next:** [`02-networking.md`](02-networking.md) — build the VPC.
