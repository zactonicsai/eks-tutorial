# Package contents

## Read first
- `README.md` — course index and the 35-minute quickstart
- `EKS-Prometheus-Grafana-ArgoCD-Book.docx` — the entire course as a single
  207-page Word book, including every code file as appendices

> **Word tip:** the table of contents is a live field. Word populates it when
> you open the file. If it looks blank (LibreOffice, Google Docs), press
> `Ctrl+A` then `F9`, or use the navigation pane — all headings are outlined.

## Course chapters
```
01-background.md          Kubernetes and EKS concepts
02-networking.md          VPC, subnets, NAT, the tags EKS needs
03-cluster.md             Control plane, IAM, OIDC
04-nodegroups.md          Worker nodes, AMIs, Spot, autoscaling
05-access.md              Access Entries, RBAC, Pod Identity, IRSA
06-addons.md              CNI, CoreDNS, EBS CSI, StorageClasses
06b-hello-world.md        A REAL WEB SERVER on its own dedicated node group
07-prometheus.md          Metrics, scraping, PromQL, alerts
08-grafana.md             Dashboards, datasources, safe exposure
09-argocd-gitops.md       Argo CD, app-of-apps, GitOps
10-verify-troubleshoot.md Verification, debugging, teardown
11-quiz-answers.md        Answers to all 130 quiz questions
12-reference.md           Cheat sheets, costs, gotcha index, checklist
```

## Code
```
terraform/   10 files  — the full build as infrastructure-as-code
scripts/     13 files  — the identical build using only AWS CLI + bash
k8s/          8 files  — the hello-world web app (Deployment, Service, HPA,
                         PDB, ServiceMonitor, Ingress, NetworkPolicy)
helm/         2 files  — tuned values for kube-prometheus-stack and Argo CD
gitops/       8 files  — a fork-ready GitOps repo (app-of-apps, demo app)
```

## Order of operations
```bash
cd scripts && ./01-preflight.sh          # check tools and quotas first

# then EITHER
cd ../terraform && terraform init && terraform plan -out=tfplan && terraform apply tfplan
# OR
./02-network.sh && ./03-cluster.sh && ./04-nodegroup.sh && ./06-addons.sh

./06b-hello-world.sh                     # dedicated web node group + nginx app
./07-observability.sh                    # Prometheus + Grafana
./08-argocd.sh                           # Argo CD
./10-verify.sh                           # prove it all works
./99-teardown.sh                         # DELETE IT WHEN DONE (~$8/day, more with
                                         # the second node group — see Chapter 6B)
```

Everything here was syntax-checked: `bash -n` on all scripts, YAML parsed with
PyYAML, Terraform brace-balanced.
