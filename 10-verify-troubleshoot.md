# Phase 10 — Verify, Troubleshoot, Tear Down

---

## ✅ The full acceptance test

Run `scripts/10-verify.sh`, or work through it by hand.

### Layer 1 — Cluster

```bash
aws eks describe-cluster --name "$CLUSTER_NAME" \
  --query 'cluster.{Status:status,Version:version,Auth:accessConfig.authenticationMode}' --output table
kubectl cluster-info
kubectl get --raw='/readyz?verbose' | tail -20     # every check should say ok
kubectl get nodes -o wide
kubectl get nodes -L topology.kubernetes.io/zone
```

✅ `ACTIVE`; all `readyz` checks ok; nodes `Ready` across ≥2 zones; `EXTERNAL-IP` is `<none>`.

### Layer 2 — Networking

```bash
kubectl run netcheck --rm -it --restart=Never --image=nicolaka/netshoot:latest -- bash -c '
  echo "--- internal DNS ---";  nslookup kubernetes.default.svc.cluster.local
  echo "--- external DNS ---";  nslookup amazon.com
  echo "--- egress ---";        curl -s -o /dev/null -w "%{http_code}\n" -m 10 https://checkip.amazonaws.com
  echo "--- pod IP ---";        ip -4 addr show eth0 | grep inet
'
```

✅ Both lookups resolve; egress returns `200`; the pod IP is inside your VPC CIDR (proof the VPC CNI is working, not an overlay).

### Layer 3 — Storage

```bash
kubectl get sc
kubectl get pvc -A
kubectl get pv -o custom-columns=NAME:.metadata.name,SIZE:.spec.capacity.storage,SC:.spec.storageClassName,ZONE:.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0]
```

✅ Exactly one `(default)`; every PVC `Bound`; PV zones match their pods' node zones.

### Layer 4 — Access

```bash
kubectl auth can-i --list | head
aws eks list-access-entries --cluster-name "$CLUSTER_NAME" --output table
aws eks list-pod-identity-associations --cluster-name "$CLUSTER_NAME" --output table
```

### Layer 5 — Observability

```bash
kubectl -n monitoring get pods,pvc,statefulsets
kubectl -n monitoring port-forward svc/kube-prom-stack-kube-prome-prometheus 9090:9090 &
sleep 5

echo "--- unhealthy targets (want EMPTY) ---"
curl -s localhost:9090/api/v1/targets | jq -r '.data.activeTargets[]|select(.health!="up")|"\(.labels.job)  \(.lastError)"'

echo "--- firing alerts (want ONLY Watchdog) ---"
curl -s localhost:9090/api/v1/alerts | jq -r '.data.alerts[]|select(.state=="firing")|.labels.alertname' | sort -u

echo "--- series count ---"
curl -s --data-urlencode 'query=prometheus_tsdb_head_series' localhost:9090/api/v1/query | jq -r '.data.result[0].value[1]'

echo "--- top 10 metrics by cardinality ---"
curl -s --data-urlencode 'query=topk(10, count by (__name__)({__name__=~".+"}))' localhost:9090/api/v1/query \
  | jq -r '.data.result[]|"\(.value[1])\t\(.metric.__name__)"'
```

### Layer 6 — GitOps

```bash
kubectl -n argocd get applications -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status

# The proof: drift correction
kubectl -n demo scale deploy/demo-app --replicas=9
sleep 200
kubectl -n demo get deploy demo-app -o jsonpath='{.spec.replicas}{"\n"}'   # back to 2
```

### Layer 7 — End to end

The real test: **change one line in git and watch it appear in Grafana.**

1. Edit `gitops/manifests/demo-app/deployment.yaml`, change `replicas: 2` to `3`
2. Commit and push
3. `kubectl -n argocd get app demo-app -w` → goes `OutOfSync` → `Synced`
4. `kubectl -n demo get pods` → 3 pods
5. In Grafana → Explore → `count(up{job="demo-app"})` → returns 3

If that works, every layer is connected.

---

## 🔍 Troubleshooting: a decision tree

### Pod is `Pending`

```bash
kubectl describe pod <pod> | tail -20     # the Events section is the answer
```

| Event message | Cause | Fix |
|---|---|---|
| `Insufficient cpu`/`memory` | No node has room | Scale up, or lower requests |
| `Too many pods` | Max-pods IP limit | Prefix delegation, bigger nodes |
| `node(s) had untolerated taint` | Taint with no toleration | Add a toleration |
| `volume node affinity conflict` | EBS in the wrong AZ | `WaitForFirstConsumer` |
| `waiting for first consumer` | Normal! Not an error | Wait |
| `didn't match Pod's node affinity` | Selector matches nothing | Check labels |

### Pod is `ImagePullBackOff`

```bash
kubectl describe pod <pod> | grep -A5 Events
```

| Cause | Check |
|---|---|
| Wrong image name/tag | `docker manifest inspect <image>` |
| No ECR permission | Node role has `AmazonEC2ContainerRegistryPullOnly` |
| No network route | Private route table → NAT; NAT `available` |
| Docker Hub rate limit | Use ECR Public (`public.ecr.aws/...`) or an ECR pull-through cache |
| Wrong architecture | ARM node, amd64 image |

### Pod is `CrashLoopBackOff`

```bash
kubectl logs <pod> --previous       # ⭐ --previous shows the CRASHED container
kubectl describe pod <pod> | grep -A3 "Last State"
```

`Exit Code 137` = OOM-killed. Raise the memory limit or fix the leak. `Exit Code 1` = the app itself failed; read the logs.

### Node is `NotReady`

```bash
kubectl describe node <node> | grep -A15 Conditions
aws ssm start-session --target <instance-id>     # no SSH needed
sudo journalctl -u kubelet -n 100
```

| Condition | Meaning |
|---|---|
| `MemoryPressure` | Node out of RAM; pods will be evicted |
| `DiskPressure` | Disk >85%; images being GC'd |
| `PIDPressure` | Too many processes |
| `Ready: Unknown` | kubelet stopped reporting — network or kubelet crash |

### Prometheus target is down

```bash
# 1. What is the error?
curl -s localhost:9090/api/v1/targets | jq -r '.data.activeTargets[]|select(.health!="up")|"\(.scrapeUrl)\n  \(.lastError)"'

# 2. Can anything reach it?
kubectl run curltest --rm -it --restart=Never --image=curlimages/curl:8.10.1 -- curl -sv -m 5 <scrapeUrl>

# 3. Does the ServiceMonitor exist and match?
kubectl -n <ns> get servicemonitor <name> -o yaml
kubectl -n <ns> get svc --show-labels        # do the labels match the selector?
kubectl -n <ns> get endpoints <svc>          # are there any endpoints at all?
```

`endpoints` being empty means the **Service's selector does not match any pod** — the problem is upstream of Prometheus entirely.

| Error | Cause |
|---|---|
| `connection refused` | Nothing listening (kube-proxy bind address!) |
| `context deadline exceeded` | Timeout — NetworkPolicy, or a slow endpoint |
| `no such host` | Service or endpoints missing |
| `404` | Wrong `path` in the ServiceMonitor |
| `server returned HTTP 401/403` | Needs auth config |

### Argo Application won't sync

```bash
argocd app get <app>
kubectl -n argocd logs deploy/argocd-application-controller --tail=100 | grep -i error
argocd app diff <app>
argocd app sync <app> --dry-run
```

### Universal first moves

```bash
# Cluster-wide events, newest last. Start here almost always.
kubectl get events -A --sort-by=.lastTimestamp | tail -40

# Anything not Running
kubectl get pods -A --field-selector=status.phase!=Running,status.phase!=Succeeded

# Recent restarts
kubectl get pods -A --sort-by=.status.containerStatuses[0].restartCount | tail -10

# What is actually consuming the cluster?
kubectl top nodes
kubectl top pods -A --sort-by=memory | head -20

# Resource requests vs. node capacity
kubectl describe node <node> | grep -A10 "Allocated resources"
```

> ⭐ **`kubectl get events -A --sort-by=.lastTimestamp` answers more questions than any other command.** Make it your reflex.

---

## 💰 Cost management

```bash
# What is running?
aws eks list-clusters
aws ec2 describe-instances --filters "Name=instance-state-name,Values=running" \
  --query 'Reservations[].Instances[].{ID:InstanceId,Type:InstanceType,Name:Tags[?Key==`Name`]|[0].Value}' --output table
aws ec2 describe-nat-gateways --filter Name=state,Values=available \
  --query 'NatGateways[].{ID:NatGatewayId,VPC:VpcId}' --output table

# ⚠️ ORPHANED VOLUMES - the classic surprise bill
aws ec2 describe-volumes --filters Name=status,Values=available \
  --query 'Volumes[].{ID:VolumeId,Size:Size,Created:CreateTime}' --output table

# Orphaned Elastic IPs ($3.60/mo each when unattached)
aws ec2 describe-addresses --query 'Addresses[?AssociationId==null].[AllocationId,PublicIp]' --output table

# Orphaned load balancers
aws elbv2 describe-load-balancers --query 'LoadBalancers[].{Name:LoadBalancerName,Type:Type}' --output table
```

**The biggest wins, in order:**

1. **Delete the lab when not using it** — 100% saving
2. **Graviton (`arm64`)** — ~20% off compute
3. **Spot for stateless** — 60–90% off those nodes
4. **Karpenter consolidation** — typically 30–50% off node spend
5. **VPC endpoints** — kills NAT per-GB charges
6. **gp3 not gp2** — 20% off storage
7. **Right-size requests** — most clusters over-request 2–3×
   ```promql
   # Requested vs. actually used, per namespace
   sum by (namespace) (kube_pod_container_resource_requests{resource="cpu"})
     - sum by (namespace) (rate(container_cpu_usage_seconds_total[1h]))
   ```
8. **CloudWatch log retention** — never leave it at "Never Expire"

---

---

## 💰 The cost audit script

`scripts/11-cost-audit.sh` answers the question you should ask every Monday: **what is still running, and what is it costing me?** It uses only `describe`/`list` calls, so it creates nothing and deletes nothing — it is always safe to run.

```bash
./11-cost-audit.sh                 # current region
./11-cost-audit.sh --all-regions   # every enabled region
./11-cost-audit.sh --orphans-only  # just the waste
```

It walks ten services, prints a line per resource with an estimated monthly cost, subtotals each service, and finishes with a grand total and a list of orphans.

```
EKS CONTROL PLANES
  learn-eks-dev            v1.33  ACTIVE                      $    73.00
EC2 INSTANCES
  2x t3.large              learn-eks-dev                      $   121.47
  1x t3.medium             learn-eks-dev (spot est.)          $     9.11
EBS VOLUMES
  vol-aaa                  50GB gp3  attached to i-123        $     4.00
  vol-bbb                  100GB gp2  ORPHANED - nothing attached  $ 10.00
NAT GATEWAYS
  nat-abc                  in vpc-123  + per-GB data charges  $    32.85
...
  TOTAL (estimated)                              $    288.76 / month
                                                 $      9.63 / day

ORPHANED RESOURCES - money for nothing
  ! EBS volume vol-bbb (100GB gp2) — $10.00/mo for nothing
  ! Elastic IP 5.6.7.8 — $3.65/mo, release it
  ! Load balancer k8s-shared-abc has no target groups — $16.43/mo
  ! Log group /aws/eks/... has no retention policy — it grows forever
```

### What counts as an orphan

The script flags four things that are pure waste, because **nothing is using them**:

| Orphan | How it happens | Cost |
|---|---|---|
| EBS volume in state `available` | A StatefulSet was deleted; Kubernetes **never** deletes its PVCs | $0.08/GB-mo |
| Elastic IP with no `AssociationId` | A NAT Gateway was deleted but the IP was not released | $3.65/mo |
| Load balancer with zero target groups | A Service or Ingress was deleted after its controller was already gone | ~$16/mo |
| Log group with `retentionInDays: null` | EKS created it for you, and its default is **never expire** | grows forever |

> ⭐ **`--all-regions` is the one that finds real money.** Nearly everyone eventually has a NAT Gateway or a load balancer running in a region they experimented in once and forgot about. It takes a few minutes to scan and skips empty regions.

### What the estimate deliberately excludes

The numbers are **public on-demand list prices for us-east-1**, hard-coded in a table at the top of the script. They ignore Savings Plans, Reserved Instances, real Spot pricing, and the free tier. Also **not** counted:

- NAT Gateway **per-GB data processing** (~$0.045/GB) — often larger than the hourly charge
- Load balancer **LCU** charges
- CloudWatch Logs **ingest** (~$0.50/GB, versus $0.03/GB storage)
- S3, and data transfer out

Treat the total as *"the order of magnitude I am burning."* For an actual invoice:

```bash
aws ce get-cost-and-usage \
  --time-period Start=$(date -u +%Y-%m-01),End=$(date -u +%Y-%m-%d) \
  --granularity MONTHLY --metrics UnblendedCost \
  --group-by Type=DIMENSION,Key=SERVICE
```

> ⚠️ **The script flags any cluster on an old minor version in red.** EKS charges **$0.60/hour instead of $0.10** once a version falls out of standard support — six times the price, applied automatically, with no email warning. A forgotten cluster on an old version costs $438/month instead of $73.

---

## 🧹 The destroy scripts

There is one script per layer, so you can tear down surgically instead of all-or-nothing.

| Script | Deletes | Safe to run alone? |
|---|---|---|
| `90-destroy-orphans.sh` | Only things nothing is using | ✅ **Yes — run this monthly on any account** |
| `91-destroy-workloads.sh` | LoadBalancer Services, Ingresses, PVCs | ✅ Yes (deletes data on the PVCs) |
| `92-destroy-observability.sh` | Argo CD, Prometheus, Grafana | ✅ Yes |
| `93-destroy-nodegroups.sh` | All managed node groups | ⚠️ Kills every pod |
| `94-destroy-cluster.sh` | Add-ons + control plane | ⚠️ Irreversible |
| `95-destroy-network.sh` | NAT, EIPs, subnets, VPC | ⚠️ Irreversible |
| `96-destroy-iam.sh` | Roles, log groups, KMS key | ⚠️ Irreversible |
| `99-teardown.sh` | Runs 91→96 in order, then audits | ⚠️ **Everything** |

**Every one of them supports:**

```bash
DRY_RUN=1 ./95-destroy-network.sh    # print every action, change nothing
FORCE=1   ./93-destroy-nodegroups.sh # skip the confirmation prompt (CI)
./99-teardown.sh --from 93           # resume after a failure
```

> ⭐ **Always run `DRY_RUN=1` first.** Every destroy script prints exactly the AWS commands it would run. It costs you ten seconds and has saved people from deleting the wrong cluster.

### Why the order is what it is

This is the whole reason the scripts are split up:

```
91 workloads    Kubernetes objects own real AWS resources. A LoadBalancer
                Service creates an ELB and an ENI INSIDE YOUR SUBNET. AWS did
                not create it, so step 95 cannot delete it — and an ENI in a
                subnet blocks the subnet, which blocks the VPC.
     ↓
92 helm         Argo CD FIRST. Delete the monitoring stack while Argo is still
                watching it with selfHeal on, and Argo simply puts it back.
     ↓
93 nodegroups   Before the cluster. Deleting a cluster with live node groups
                orphans the Auto Scaling Groups and their EC2 instances, which
                keep billing and are awkward to find later.
     ↓
94 cluster      Stops the $73/month.
     ↓
95 network      ENIs → NAT → EIP → endpoints → subnets → routes → IGW → SGs → VPC
     ↓
96 iam          Roles, log groups, KMS.
```

> ⚠️ **`DependencyViolation` is AWS's way of saying "something still needs this," and it never tells you what.** Ninety percent of the time the answer is an ENI left behind by a LoadBalancer Service. That is why step 91 exists and why it comes first.

### Two things that surprise people

**KMS keys cannot be deleted immediately.** `96-destroy-iam.sh` *schedules* deletion 7 days out (the minimum AWS allows) and the key bills ~$1/month until then. The waiting period is deliberate: deleting a key destroys every secret ever encrypted with it, permanently.

**Helm does not delete StatefulSet PVCs.** `helm uninstall kube-prom-stack` leaves the Prometheus and Grafana volumes behind, still billing. This is by design — Kubernetes protects your data — but it is the single most common source of *"why am I still paying for EBS after I deleted everything?"* Step 92 deletes them explicitly.

### Using these with Terraform

If you built with Terraform, use `terraform destroy` — but **still run `91-destroy-workloads.sh` first.** Terraform has no idea the AWS Load Balancer Controller created an ALB, so it will hang on the VPC exactly the same way.

```bash
./91-destroy-workloads.sh     # let the controllers clean up AWS
cd terraform && terraform destroy
./11-cost-audit.sh            # confirm
```


## 🧹 Teardown — order matters

> ⚠️ **The #1 teardown failure:** `terraform destroy` hangs for 20+ minutes on the VPC with `DependencyViolation`. **Cause:** a `Service type: LoadBalancer` created an AWS load balancer and an ENI that Terraform does not know about. Terraform cannot delete a subnet containing an ENI it did not create.

**Always delete in this order:**

```bash
# 1. Kubernetes objects that create AWS resources
kubectl delete svc -A --field-selector spec.type=LoadBalancer
kubectl delete ingress -A --all
kubectl delete pvc -A --all
sleep 60      # let the controllers actually clean up in AWS

# 2. Verify AWS is clean
aws elbv2 describe-load-balancers --query 'length(LoadBalancers)'
aws ec2 describe-volumes --filters Name=status,Values=available --query 'length(Volumes)'

# 3. Now destroy the infrastructure
cd terraform && terraform destroy      # or: scripts/99-teardown.sh
```

### If it is still stuck

```bash
# Find the ENIs holding the subnet hostage
aws ec2 describe-network-interfaces --filters "Name=vpc-id,Values=$VPC_ID" \
  --query 'NetworkInterfaces[].{ID:NetworkInterfaceId,Desc:Description,Status:Status}' --output table

# Detach and delete any that are "available" (not in-use)
aws ec2 delete-network-interface --network-interface-id eni-xxxxx
```

Descriptions tell you the culprit: `ELB app/...` = a load balancer; `Amazon EKS ...` = the control plane (deleting the cluster removes these).

### Final sweep

```bash
aws eks list-clusters
aws ec2 describe-instances --filters Name=instance-state-name,Values=running --query 'length(Reservations)'
aws ec2 describe-nat-gateways --filter Name=state,Values=available --query 'length(NatGateways)'
aws ec2 describe-volumes --filters Name=status,Values=available --query 'length(Volumes)'
aws ec2 describe-addresses --query 'length(Addresses)'
aws elbv2 describe-load-balancers --query 'length(LoadBalancers)'
aws logs describe-log-groups --log-group-name-prefix /aws/eks --query 'logGroups[].logGroupName'
```

All zeros (and no leftover log groups) means you are clean. **Check your billing dashboard the next day** — some charges lag by 24 hours.

---

## 📝 Quiz — Phase 10

1. `kubectl describe pod` says `volume node affinity conflict`. What happened and what prevents it?
2. `Exit Code 137` — what does it mean and what are the two fixes?
3. A Prometheus target says `connection refused`. Which specific EKS component is the most likely culprit?
4. `kubectl get endpoints my-svc` returns nothing. Where is the problem — Prometheus, the ServiceMonitor, or the Service?
5. Why must you delete LoadBalancer Services before `terraform destroy`?
6. What single command should be your first move for almost any cluster problem?
7. Why does `kubectl logs --previous` matter for a CrashLoopBackOff?
8. Name the three most common sources of orphaned AWS cost after a teardown.
9. Write the PromQL that shows how much CPU a namespace requests versus actually uses.
10. Rank the top four cost optimisations for an EKS cluster by likely saving.

**Answers:** `11-quiz-answers.md`

---

**Next:** [`11-quiz-answers.md`](11-quiz-answers.md) and [`12-reference.md`](12-reference.md).
