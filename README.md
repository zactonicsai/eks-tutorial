# EKS + Prometheus + Grafana + Argo CD — A Complete, Hands-On Course

**Who this is for:** you know a little about servers, you have used a terminal, and you have never built a Kubernetes cluster on AWS. Everything is explained in plain language.

**What you will have built by the end:**

```
                    ┌──────────────────────────────────────────┐
   You ──git push──▶│  GitHub repo (the source of truth)       │
                    └────────────────┬─────────────────────────┘
                                     │ Argo CD pulls every 3 min
                    ┌────────────────▼─────────────────────────┐
                    │              EKS CLUSTER                 │
                    │  ┌────────────┐   ┌──────────────────┐   │
                    │  │  Argo CD   │   │  Prometheus      │   │
                    │  └────────────┘   │  Grafana         │   │
                    │  ┌────────────┐   │  Alertmanager    │   │
                    │  │ your apps  │──▶│  (monitoring ns) │   │
                    │  └────────────┘   └──────────────────┘   │
                    └──────────────────────────────────────────┘
                       running on private subnets inside your own VPC
```

---

## The 13 chapters in this course

| File | Phase | What you learn |
|---|---|---|
| `01-background.md` | 1 | What Kubernetes and EKS actually are |
| `02-networking.md` | 2 | VPC, subnets, NAT, the tags EKS needs |
| `03-cluster.md` | 3 | The control plane, IAM, OIDC |
| `04-nodegroups.md` | 4 | Worker nodes, AMIs, Spot, autoscaling |
| `05-access.md` | 5 | Access Entries, RBAC, Pod Identity, IRSA |
| `06-addons.md` | 6 | CNI, CoreDNS, EBS CSI, StorageClasses |
| `06b-hello-world.md` | 6B | **A real web server**: dedicated node group, Deployment, Service, probes, HPA |
| `07-prometheus.md` | 7 | Metrics, scraping, PromQL, alerts |
| `08-grafana.md` | 8 | Dashboards, datasources, exposing it safely |
| `09-argocd-gitops.md` | 9 | Argo CD, app-of-apps, real GitOps |
| `10-verify-troubleshoot.md` | 10 | Proving it works, debugging, teardown |
| `11-quiz-answers.md` | — | Answers to every quiz |
| `12-reference.md` | — | Cheat sheets, costs, gotcha index |

Plus working code:

```
terraform/    9 .tf files, every line commented
scripts/     12 bash scripts, the same build using only AWS CLI
k8s/          8 manifests for the hello-world web app
helm/         2 tuned values files
gitops/       a ready-to-fork GitOps repo
```

---

## ⚠️ Read this before you spend money

This lab costs roughly **$6–8 per day** if you leave it running:

| Thing | Cost |
|---|---|
| EKS control plane | $0.10/hr = **$73/mo** |
| 2 × t3.large nodes | ~$0.166/hr = **$121/mo** |
| 1 NAT Gateway | $0.045/hr + $0.045/GB = **~$35/mo** |
| ~110 GB of gp3 EBS | **~$9/mo** |
| **Total** | **~$240/mo, or ~$8/day** |

**Run `scripts/99-teardown.sh` (or `terraform destroy`) when you finish for the day**, then `scripts/11-cost-audit.sh` to prove nothing is still billing. Set a billing alarm right now:

```bash
aws budgets create-budget --account-id "$(aws sts get-caller-identity --query Account --output text)" \
  --budget '{"BudgetName":"eks-lab","BudgetLimit":{"Amount":"50","Unit":"USD"},"TimeUnit":"MONTHLY","BudgetType":"COST"}'
```

---

## Quickstart — one full cluster in about 35 minutes

This is the "just show me it working" path. Every step is explained properly in the phase files afterwards.

### Step 0 — Install the tools

```bash
# macOS
brew install awscli kubectl helm jq git

# Linux
curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o awscliv2.zip && unzip -q awscliv2.zip && sudo ./aws/install
curl -LO "https://dl.k8s.io/release/$(curl -Ls https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl" && sudo install kubectl /usr/local/bin/
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

aws configure     # paste your access key, secret, and region
```

### Step 1 — Verify you are ready

```bash
cd scripts
./01-preflight.sh
```

This checks your tools, your identity, and the two service quotas (VPCs and Elastic IPs) that stop people on day one.

### Step 2 — Build the infrastructure

**Option A — Terraform (recommended):**

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars: set your region, and put YOUR ip in public_api_access_cidrs
terraform init
terraform plan -out=tfplan      # ALWAYS read the plan before applying
terraform apply tfplan          # ~18 minutes
aws eks update-kubeconfig --region us-east-1 --name learn-eks-dev
```

**Option B — AWS CLI scripts:**

```bash
cd scripts
./02-network.sh      # ~3 min
./03-cluster.sh      # ~12 min
./04-nodegroup.sh    # ~7 min
./06-addons.sh       # ~4 min
```

### Step 3 — Install monitoring

```bash
cd scripts
./06b-hello-world.sh     # ~8 min  - a real workload to watch
./07-observability.sh    # ~12 min
```

### Step 4 — Install Argo CD

```bash
./08-argocd.sh
```

### Step 5 — Prove it all works

```bash
./10-verify.sh
```

You should see `ALL CHECKS PASSED`.

### Step 6 — Look at it

```bash
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
kubectl -n monitoring port-forward svc/kube-prom-stack-grafana 3000:80
```

Open <http://localhost:3000>, log in as `admin`, and open the dashboard **"Node Exporter / Full"**. You are looking at live CPU and memory from your own EC2 machines.

### Step 7 — Turn it off

```bash
./91-destroy-workloads.sh            # ALWAYS first - releases LBs and volumes
cd ../terraform && terraform destroy  # or: scripts/99-teardown.sh

# then confirm nothing is left billing
cd ../scripts && ./11-cost-audit.sh
```

---

## How to use the rest of the course

Each phase file has the same shape:

1. **📖 Lesson** — the ideas, in plain language, with a picture
2. **🔧 Build it (Terraform)** — the code, explained line by line
3. **🔧 Build it (AWS CLI)** — the same thing with shell
4. **✅ Verify** — commands that prove it worked
5. **⚠️ Gotchas** — the specific ways this phase breaks
6. **⭐ Best practices** — lab vs. production
7. **📝 Quiz** — 6–8 questions

Do not skip the quizzes. If you can answer them you can debug the thing at 2am. Answers are in `11-quiz-answers.md`.
