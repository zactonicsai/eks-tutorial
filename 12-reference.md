# Reference — Cheat Sheets, Gotcha Index, Costs

---

## 🚨 The gotcha index

The 25 things most likely to cost you an afternoon, in build order.

| # | Phase | Gotcha | Fix |
|---|---|---|---|
| 1 | 2 | Missing subnet tags → Ingress never gets an address | `kubernetes.io/role/elb` = 1 (public), `internal-elb` = 1 (private) |
| 2 | 2 | VPC DNS attributes off → all name resolution fails | `enable_dns_support` **and** `enable_dns_hostnames` |
| 3 | 2 | NAT Gateway placed in a private subnet | It must be in a **public** subnet |
| 4 | 2 | Subnets too small → "failed to assign an IP address" | /20 minimum in production |
| 5 | 3 | Built by CI, humans get `Unauthorized` | Add human roles to `admin_principal_arns` |
| 6 | 3 | CloudWatch log group with infinite retention | Create it yourself with `retention_in_days` |
| 7 | 3 | Deleting the KMS key bricks the cluster permanently | Never delete it while the cluster exists |
| 8 | 4 | `Too many pods` on small instances | Prefix delegation, or bigger nodes |
| 9 | 4 | 20 GB root disk → DiskPressure eviction spiral | 50 GB+ |
| 10 | 4 | Terraform scales your cluster back down | `ignore_changes = [scaling_config[0].desired_size]` |
| 11 | 4 | Node group upgrade stuck for hours | A PodDisruptionBudget that can never be satisfied |
| 12 | 4 | t3 CPU credits exhausted → mystery slowdown | Use m5/c5 for steady load |
| 13 | 5 | Access Entry created but no policy associated | Both steps are required |
| 14 | 5 | Pod Identity `AccessDenied` with no detail | Missing `sts:TagSession` in the trust policy |
| 15 | 5 | IRSA trust policy with a wildcard `sub` | `StringEquals`, exact `system:serviceaccount:ns:name`, plus `:aud` |
| 16 | 6 | Prefix delegation enabled but max-pods unchanged | Replace the nodes; it is set at boot |
| 17 | 6 | PVC Pending: `volume node affinity conflict` | `volumeBindingMode: WaitForFirstConsumer` |
| 18 | 6 | Two default StorageClasses | Unset the gp2 default |
| 19 | 6 | kube-proxy metrics `connection refused` | `metricsBindAddress: 0.0.0.0:10249` |
| 19b | 6B | Pods `Pending`: nodeSelector set but no toleration | You need **both** — one attracts, one repels |
| 19c | 6B | `NoExecute` taint evicted live workloads | Use `NoSchedule`; `NoExecute` evicts running pods |
| 19d | 6B | 502s on every deploy | `preStop` sleep + `maxUnavailable: 0` |
| 19e | 6B | Node upgrade hangs: `minAvailable` ≥ replicas | `minAvailable` must be **less than** replicas |
| 19f | 6B | Restart storm during a slow database | Liveness probe must not check dependencies |
| 20 | 7 | **3 permanently-red targets on a fresh install** | Disable `kubeControllerManager`, `kubeScheduler`, `kubeEtcd` |
| 21 | 7 | Your ServiceMonitor silently ignored | `serviceMonitorSelectorNilUsesHelmValues: false` |
| 22 | 7 | All metrics lost on every restart | Add `storageSpec` (default is emptyDir) |
| 23 | 7 | Prometheus OOM-killed | Cardinality explosion — never label with IDs |
| 24 | 9 | `metadata.annotations: Too long: 262144 bytes` | `ServerSideApply=true` |
| 25 | 10 | `terraform destroy` hangs on the VPC | Delete LoadBalancer Services and Ingresses first |

---

## 💰 Cost reference

| Item | Unit price | Lab monthly |
|---|---|---|
| EKS control plane (standard support) | $0.10/hr | **$73** |
| EKS control plane (extended support) | $0.60/hr | $438 ⚠️ |
| t3.large On-Demand ×2 | $0.0832/hr each | **$121** |
| t3.large Spot ×2 | ~$0.025/hr each | ~$36 |
| NAT Gateway | $0.045/hr + $0.045/GB | **~$35** |
| Elastic IP (unattached) | $0.005/hr | $3.60 |
| gp3 EBS | $0.08/GB-month | **~$9** (110 GB) |
| ALB | ~$0.0225/hr + LCU | ~$16 each |
| CloudWatch Logs ingest | ~$0.50/GB | varies |
| VPC S3 Gateway endpoint | **free** | $0 |
| VPC Interface endpoint | $0.01/hr each | $7.30 each |

**Lab total: ~$240/month, ~$8/day.** Delete it when idle.

> ⚠️ **Extended support is 6× the price.** Each Kubernetes minor gets 14 months of standard support; after that you are billed $0.60/hr automatically unless you upgrade. Put the EOL date in a calendar.

---

## 🔧 kubectl cheat sheet

```bash
# ---------- orientation ----------
kubectl get events -A --sort-by=.lastTimestamp | tail -40     # ⭐ start here
kubectl get pods -A --field-selector=status.phase!=Running,status.phase!=Succeeded
kubectl get nodes -o wide -L topology.kubernetes.io/zone
kubectl top nodes; kubectl top pods -A --sort-by=memory | head

# ---------- one object ----------
kubectl describe pod <p> -n <ns>            # Events section is the answer
kubectl logs <p> -n <ns> --previous         # the CRASHED container
kubectl logs <p> -n <ns> -f --tail=100
kubectl logs -n <ns> -l app=foo --all-containers --max-log-requests=10
kubectl get pod <p> -n <ns> -o yaml

# ---------- debugging ----------
kubectl exec -it <p> -n <ns> -- sh
kubectl debug <p> -n <ns> -it --image=nicolaka/netshoot   # ephemeral container
kubectl run tmp --rm -it --restart=Never --image=nicolaka/netshoot -- bash
kubectl port-forward -n <ns> svc/<svc> 8080:80

# ---------- permissions ----------
kubectl auth can-i --list
kubectl auth can-i delete pods -n kube-system
kubectl auth can-i get secrets --as=system:serviceaccount:demo:default -n demo

# ---------- capacity ----------
kubectl describe node <n> | grep -A10 "Allocated resources"
kubectl get nodes -o json | jq -r '.items[]|"\(.metadata.name) pods=\(.status.allocatable.pods)"'

# ---------- scheduling ----------
kubectl get nodes -L workload-type
kubectl get nodes -o json | jq -r '.items[]|select(.spec.taints)|"\(.metadata.name) \(.spec.taints)"'
kubectl -n <ns> get pods -o wide                     # which node did each land on?
kubectl -n <ns> get endpoints <svc>                  # empty = selector matches nothing
kubectl -n <ns> get pdb                              # ALLOWED DISRUPTIONS must be >= 1
kubectl -n <ns> get hpa                              # <unknown> = no metrics or no request

# ---------- careful ----------
kubectl drain <node> --ignore-daemonsets --delete-emptydir-data
kubectl uncordon <node>
kubectl rollout restart deploy/<d> -n <ns>
kubectl rollout undo deploy/<d> -n <ns>
```

---

## 🔧 AWS CLI cheat sheet

```bash
# clusters and versions
aws eks list-clusters
aws eks describe-cluster --name "$C" --query 'cluster.{S:status,V:version,E:endpoint}'
aws eks describe-addon-versions --addon-name vpc-cni \
  --query 'addons[0].addonVersions[0].compatibilities[].clusterVersion' --output text

# node groups
aws eks list-nodegroups --cluster-name "$C"
aws eks describe-nodegroup --cluster-name "$C" --nodegroup-name default \
  --query 'nodegroup.{S:status,H:health.issues}'
aws eks update-nodegroup-config --cluster-name "$C" --nodegroup-name default \
  --scaling-config minSize=2,maxSize=10,desiredSize=4

# access
aws eks list-access-entries --cluster-name "$C"
aws eks list-associated-access-policies --cluster-name "$C" --principal-arn "$ARN"
aws eks list-pod-identity-associations --cluster-name "$C"

# add-ons
aws eks list-addons --cluster-name "$C"
aws eks describe-addon --cluster-name "$C" --addon-name vpc-cni

# cost hunting
aws ec2 describe-volumes --filters Name=status,Values=available --output table
aws ec2 describe-addresses --query 'Addresses[?AssociationId==null]' --output table
aws ec2 describe-nat-gateways --filter Name=state,Values=available --output table
aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName'
```

---

## 🔧 Cost and teardown cheat sheet

```bash
# WHAT IS RUNNING AND WHAT DOES IT COST?
./11-cost-audit.sh                    # this region
./11-cost-audit.sh --all-regions      # ⭐ finds the forgotten NAT in eu-west-1
./11-cost-audit.sh --orphans-only     # just the waste

# SAFE CLEANUP - run monthly on any AWS account
DRY_RUN=1 ./90-destroy-orphans.sh     # preview
./90-destroy-orphans.sh               # delete unattached volumes, idle EIPs,
                                      # target-less LBs, stale ENIs; set log retention

# LAYERED TEARDOWN - always DRY_RUN first
DRY_RUN=1 ./99-teardown.sh            # preview the whole thing
./99-teardown.sh                      # 91 -> 96 in order, then audit
./99-teardown.sh --from 93            # resume after a failure
FORCE=1 ./93-destroy-nodegroups.sh    # no prompt (CI)

# WITH TERRAFORM
./91-destroy-workloads.sh             # STILL required - Terraform cannot see
cd terraform && terraform destroy     # controller-created ALBs

# THE REAL BILL (not an estimate)
aws ce get-cost-and-usage \
  --time-period Start=$(date -u +%Y-%m-01),End=$(date -u +%Y-%m-%d) \
  --granularity MONTHLY --metrics UnblendedCost \
  --group-by Type=DIMENSION,Key=SERVICE
```

**Teardown order, and why:** workloads (their ENIs block the VPC) → Helm (Argo
first, or selfHeal reinstalls) → node groups (before the cluster, or EC2 is
orphaned) → cluster → network → IAM.

---

## 🔧 PromQL cheat sheet

```promql
# health
up
up == 0
count by (job) (up)

# CPU
sum by (pod) (rate(container_cpu_usage_seconds_total{namespace="demo"}[5m]))
100 * (1 - avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m])))

# memory
sum by (pod) (container_memory_working_set_bytes{namespace="demo"})
100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)

# disk
100 * (1 - node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"})
predict_linear(node_filesystem_avail_bytes{mountpoint="/"}[6h], 4*3600) < 0

# kubernetes state
sum by (namespace, phase) (kube_pod_status_phase{phase!="Running"})
increase(kube_pod_container_status_restarts_total[1h]) > 0
kube_deployment_status_replicas_available / kube_deployment_spec_replicas < 1

# RED for a service
sum(rate(http_requests_total{job="X"}[5m]))
100 * sum(rate(http_requests_total{job="X",status=~"5.."}[5m])) / sum(rate(http_requests_total{job="X"}[5m]))
histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{job="X"}[5m])))

# cardinality hunting
prometheus_tsdb_head_series
topk(10, count by (__name__)({__name__=~".+"}))
topk(10, count by (job)({__name__=~".+"}))
```

**Rules:** `rate()` only on counters, window ≥ 4 scrape intervals (`[5m]` is safe at 30s scrapes). `sum by (x)` keeps only label `x`. Use `container_memory_working_set_bytes`, not `usage_bytes`.

---

## 🔧 Argo CD cheat sheet

```bash
argocd login localhost:8080 --username admin --insecure
argocd account update-password

argocd app list
argocd app get <app>
argocd app get <app> --refresh          # force a git poll now
argocd app diff <app>
argocd app sync <app> [--dry-run] [--prune]
argocd app history <app>
argocd app rollback <app> <revision-id>
argocd app resources <app>
argocd app logs <app>

argocd repo list
argocd proj list
argocd proj get platform

kubectl -n argocd get applications -o custom-columns=\
'NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status'
kubectl -n argocd logs deploy/argocd-application-controller --tail=100 | grep -i error
```

---

## 📐 Sizing formulas

```
# Prometheus memory
memory_GB ≈ active_series × 4KB × 2

# Prometheus disk
disk_bytes ≈ series × (retention_seconds / scrape_interval) × 2

# max pods per node (no prefix delegation)
max_pods = (ENIs × (IPs_per_ENI − 1)) + 2

# max pods per node (prefix delegation)
max_pods = min(110, ENIs × IPs_per_ENI × 16)

# CoreDNS replicas
replicas ≈ max(2, nodes / 12)

# usable IPs in a subnet
usable = 2^(32 − prefix) − 5
```

---

## ✅ Production readiness checklist

**Networking**
- [ ] 3 AZs
- [ ] Private subnets /20 or larger
- [ ] NAT per AZ
- [ ] S3 + ECR + Logs + STS VPC endpoints
- [ ] Subnet tags present
- [ ] VPC Flow Logs on
- [ ] CIDRs do not overlap anything else you own

**Cluster**
- [ ] `authentication_mode = "API"`
- [ ] `publicAccessCidrs` restricted (or private-only)
- [ ] Secrets encrypted with a customer-managed KMS key
- [ ] All 5 control-plane log types on, with retention
- [ ] Version within standard support; EOL date on a calendar
- [ ] `prevent_destroy` on the cluster resource

**Nodes**
- [ ] Private subnets only, no public IPs
- [ ] IMDSv2 required, hop limit 1
- [ ] gp3, encrypted, ≥50 GB
- [ ] Separate system / general / spot node groups
- [ ] `ignore_changes` on `desired_size`
- [ ] No SSH keys — SSM only
- [ ] PodDisruptionBudgets that can actually be satisfied

**Access**
- [ ] Nobody is cluster-admin by default
- [ ] Namespace-scoped access entries per team
- [ ] One break-glass role, MFA-gated, alarmed on use
- [ ] Zero long-lived IAM keys in the cluster
- [ ] One IAM role per workload via Pod Identity

**Storage**
- [ ] gp3 default, exactly one default StorageClass
- [ ] `WaitForFirstConsumer`
- [ ] `allowVolumeExpansion: true`
- [ ] `Retain` reclaim policy for data you cannot lose
- [ ] Snapshot schedule for stateful volumes

**Workloads**
- [ ] `resources.requests` on every container
- [ ] Memory limit set; **no CPU limit**
- [ ] All three probes; liveness deliberately loose
- [ ] `preStop` sleep matching the LB deregistration delay
- [ ] `maxUnavailable: 0` for zero-downtime rollouts
- [ ] PDB with `minAvailable` < replicas
- [ ] `topologySpreadConstraints` on zone **and** hostname
- [ ] `runAsNonRoot`, `readOnlyRootFilesystem`, capabilities dropped
- [ ] Namespace enforcing the `restricted` Pod Security profile
- [ ] Immutable image digests, never `:latest`
- [ ] Ports named, and referenced by name everywhere

**Observability**
- [ ] etcd/scheduler/controller-manager ServiceMonitors disabled
- [ ] Prometheus on persistent storage, both `retention` and `retentionSize` set
- [ ] No CPU limit on Prometheus
- [ ] `externalLabels.cluster` set
- [ ] Cardinality limits set, reviewed weekly
- [ ] Alerts have `severity`, `team`, and `runbook_url`
- [ ] Watchdog routed to a real dead-man's-switch
- [ ] Grafana behind SSO, dashboards in git
- [ ] Prometheus **not** exposed publicly

**GitOps**
- [ ] Branch protection + required reviews on the config repo
- [ ] CODEOWNERS on `gitops/apps/`
- [ ] Real AppProjects, not `default`
- [ ] `ServerSideApply=true` on the monitoring app
- [ ] `ignoreDifferences` + `RespectIgnoreDifferences=true`
- [ ] Immutable image tags — never `:latest`
- [ ] Secrets via External Secrets Operator
- [ ] `argocd-initial-admin-secret` deleted
- [ ] Argo SSO with group-based RBAC

**Operations**
- [ ] Billing alarm
- [ ] `11-cost-audit.sh --all-regions` on a monthly schedule
- [ ] `90-destroy-orphans.sh` run monthly
- [ ] Every log group has a retention policy
- [ ] Calendar reminder before the Kubernetes version leaves standard support
- [ ] Documented teardown order
- [ ] Runbooks linked from every alert
- [ ] Upgrade schedule with a maintenance window
- [ ] Disaster recovery tested: can you rebuild from git?

---

## 📚 Where to go next

| Topic | Why |
|---|---|
| **Karpenter** | 30–50% node cost reduction, 45-second scaling |
| **AWS Load Balancer Controller** | Proper Ingress with ALB/NLB |
| **External Secrets Operator** | The missing piece of GitOps |
| **Loki + Promtail** | Logs, using the same Grafana |
| **OpenTelemetry + Tempo** | Distributed tracing — the third pillar |
| **Cert-manager** | Automatic TLS certificates |
| **Kyverno / OPA Gatekeeper** | Policy enforcement (block `:latest`, require resource limits) |
| **Velero** | Cluster backup and restore |
| **Thanos or Amazon Managed Prometheus** | Long-term metric storage and global query |
| **EKS Auto Mode** | If you would rather AWS ran the data plane too |

---

## Official documentation

- EKS Best Practices Guide — `https://aws.github.io/aws-eks-best-practices/`
- EKS User Guide — `https://docs.aws.amazon.com/eks/latest/userguide/`
- Prometheus Operator — `https://prometheus-operator.dev/`
- kube-prometheus-stack chart — `https://github.com/prometheus-community/helm-charts`
- Argo CD — `https://argo-cd.readthedocs.io/`
- Terraform AWS provider — `https://registry.terraform.io/providers/hashicorp/aws/latest/docs`

> Versions and defaults move fast. Before a production build, re-check the EKS Best Practices Guide and the current supported Kubernetes versions.
