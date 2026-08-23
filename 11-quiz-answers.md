# Quiz Answers

Check yourself honestly. If an answer surprises you, re-read that lesson — these are the exact things that bite people at 2am.

---

## Phase 1 — Background

1. **Pod vs. node.** A pod is the smallest runnable unit (usually one container); a node is a machine (an EC2 instance) that pods run *on*. Many pods per node.
2. **The scheduler** picks which node a new pod goes to, based on free CPU/memory, taints, affinity, and topology rules.
3. **etcd, kube-scheduler, kube-controller-manager.** They run in an AWS-owned account with no reachable IP. It matters because kube-prometheus-stack ships ServiceMonitors for all three, which fail forever and train your team to ignore alerts.
4. **Pull advantages:** (a) a failed scrape is itself a free health signal (`up == 0`), so you always know if a target is alive; (b) nothing can flood or DoS your monitoring by pushing too hard — Prometheus controls the rate. (Also: no agent config to distribute, and targets need no knowledge of Prometheus.)
5. **node-exporter.** It reports the machine's CPU/RAM/disk/network. kube-state-metrics reports the state of Kubernetes *objects* (how many pods are Pending, is a Deployment rolled out).
6. **The managed control plane** — HA api-servers, etcd with backups, scheduler, controller-manager, certificates, and version upgrades, spread across 3 AZs.
7. **Argo CD reverts it**, because `selfHeal: true`. Within roughly 3 minutes (the default `timeout.reconciliation` of 180s).
8. **Fargate cannot run DaemonSets**, and node-exporter is a DaemonSet. You would lose all per-node metrics. It also gives you no persistent local block storage for Prometheus's TSDB.

---

## Phase 2 — Networking

1. **251 usable.** AWS reserves 5 addresses in every subnet: network address, VPC router, DNS, one reserved for future use, and broadcast.
2. **What their route table says for `0.0.0.0/0`.** Public → Internet Gateway. Private → NAT Gateway (or nothing). That is the entire difference.
3. **A public subnet.** The NAT itself needs a route to the Internet Gateway to forward traffic out. Putting it in a private subnet creates a loop and nothing works.
4. Instances stop getting DNS hostnames, and cluster DNS resolution breaks — pods fail with `Temporary failure in name resolution`. It looks like a CoreDNS bug but is not.
5. **Missing subnet tags** (`kubernetes.io/role/elb` on public subnets). The AWS Load Balancer Controller cannot auto-discover subnets and the Ingress never gets an address.
6. **`true`:** ~$33/month, but a single point of failure — if that AZ dies, private pods in *every* AZ lose internet. **`false`:** ~$99/month for 3, but each AZ is independent and you also avoid cross-AZ data transfer charges.
7. **`for_each` keys resources by AZ name; `count` keys them by index.** With `count`, removing the middle AZ from the list renumbers everything, and Terraform destroys and recreates subnets that did not actually change — taking your nodes with them.
8. **`10.0.10.0/24`.**
9. **The S3 Gateway endpoint.** Container image *layers* are stored in S3, so without it every image pull is billed at NAT's ~$0.045/GB. It costs nothing.
10. **You left LoadBalancer Services (or Ingresses) in place.** They created AWS load balancers with ENIs inside your subnets that Terraform did not create and cannot delete. Delete Kubernetes objects first, wait ~60s, then destroy.

---

## Phase 3 — Cluster

1. The managed control plane: HA api-servers, a 3-node etcd cluster with backups, scheduler, controller-manager, all TLS certificates, and automatic patching — across 3 AZs.
2. So the control plane can reach *back into* your network — for `kubectl exec`, `kubectl logs`, port-forward, and admission webhooks. That is also why the VPC refuses to delete until the cluster is gone.
3. **Trust policy:** "who may wear this hat?" (who can `sts:AssumeRole`). **Permissions policy:** "what can the wearer do?" You need both.
4. Permissions live in the AWS control plane as Access Entries, managed by IAM and audited in CloudTrail. The old `aws-auth` ConfigMap lived *inside* the cluster, so one typo could lock everyone out permanently, with no IAM fix possible.
5. **`bootstrap_cluster_creator_admin_permissions` granted admin to the CI role, not to you.** Fixes: (a) create an Access Entry + `AmazonEKSClusterAdminPolicy` association for your role; (b) assume the CI role from your laptop temporarily to do so.
6. Via an **exec credential plugin.** kubectl runs `aws eks get-token`, which signs a request with your current AWS credentials and returns a 15-minute token. That is why an expired SSO session shows up as a Kubernetes error.
7. **The cluster is permanently bricked** — every Secret in etcd becomes undecryptable. It is unrecoverable. Never delete the key while the cluster exists.
8. **No.** When both public and private access are enabled, pods and nodes inside the VPC always use the private path. Restricting `publicAccessCidrs` only affects access from outside the VPC (your laptop).
9. **One minor at a time: 1.30 → 1.31 → 1.32 → 1.33.** First check for removed APIs in each release's notes (tools like `pluto`/`kubent` scan your manifests), then upgrade control plane → add-ons → node groups, verifying between each.
10. If EKS creates it, retention defaults to **Never Expire** and you pay CloudWatch storage forever. Creating it explicitly lets you set 30-day retention.

---

## Phase 4 — Node groups

1. **kubelet** (talks to the api-server, starts/stops containers, reports health), **containerd** (the runtime that actually runs containers), **kube-proxy** (programs iptables/IPVS so Service IPs reach real pods).
2. **You hit the max-pods IP limit.** A t3.small allows only 11 pods total and 5–6 are already system DaemonSets. Fix: enable prefix delegation, or use a larger instance type.
3. It limits IMDS responses to **one network hop**. A process on the host is 1 hop; a process inside a container is 2 — so **containers cannot reach the instance metadata service at all**. This deliberately breaks pods that were silently stealing the node's IAM credentials, forcing them onto Pod Identity or IRSA.
4. **Least privilege.** `PullOnly` is a newer, tighter policy that allows pulling images but not enumerating your registry. `ReadOnly` grants more than a node needs.
5. Because it is attached to the **VPC CNI add-on's own role via Pod Identity** instead. On the node role, every pod that could reach IMDS would inherit the ability to manipulate ENIs and IP addresses.
6. It stops Terraform from resetting `desired_size` to whatever is in your `.tf`. **The incident:** an autoscaler scaled you from 2 nodes to 6 during a traffic peak; someone runs an unrelated `terraform apply`, and it scales you back to 2 mid-peak.
7. **Three rules:** (a) supply many instance types so Spot has multiple capacity pools; (b) run a separate On-Demand node group for critical workloads; (c) run the Node Termination Handler (or Karpenter) to drain gracefully on the 2-minute warning. Also taint Spot nodes so only opt-in workloads land there. **Never on Spot: Prometheus** (StatefulSet with an EBS volume — every interruption means re-attach and WAL replay, leaving gaps exactly when you need data).
8. **HPA scales pods**, triggered by CPU/memory/custom metrics (needs metrics-server). **Cluster Autoscaler/Karpenter scales nodes**, triggered by pods stuck `Pending`.
9. **A PodDisruptionBudget that can never be satisfied** — e.g. `minAvailable: 1` on a single-replica Deployment means the node can never be drained. EKS retries for hours, then fails.
10. **The failure spiral:** images and logs fill 20 GB → kubelet sets `DiskPressure` at ~85% → pods are evicted and images garbage-collected → the evicted pods reschedule and must re-pull those images → disk fills again. 50 GB is the cheap fix.
11. **Karpenter cannot launch the node it needs to run on.** You still need a small managed node group (usually On-Demand and tainted) to host Karpenter itself, CoreDNS, and other critical controllers.

---

## Phase 5 — Access

1. **Authentication ("who are you?") is handled by AWS IAM + EKS Access Entries. Authorization ("may you do that?") is handled by Kubernetes RBAC / EKS access policies.** Two separate systems.
2. IAM permissions do not automatically map to Kubernetes permissions. You need an **Access Entry** registering your IAM principal with the cluster, plus a policy association.
3. **Associating an access policy** (`aws eks associate-access-policy`). The entry alone says the identity exists; it grants nothing.
4. **`AmazonEKSViewPolicy`** — read-only. Most engineers only need to look; least privilege by default, and it cannot cause an outage.
5. **`system:serviceaccount:monitoring:grafana`** — literally `system:serviceaccount:` then namespace, colon, service account name.
6. (a) The trust policy is generic (`pods.eks.amazonaws.com`) with no cluster OIDC ID, so **the same role works on every cluster**; (b) no OIDC provider needed; (c) no ServiceAccount annotation needed — the association is managed in the AWS API. (Also: easier to audit via `list-pod-identity-associations`.)
7. **`sts:TagSession`.** Omit it and you get an opaque `AccessDenied` with no indication of the missing action.
8. A wildcard such as `system:serviceaccount:*:*` lets **any service account in the cluster** assume the role — so any pod anywhere gets those AWS permissions. Use `StringEquals` and always include the `:aud` condition.
9. It forces you to **grant exactly what is needed and nothing more.** You cannot write "allow everything except Secrets" — you must enumerate the allowed resources and verbs.
10. **The `pods/log` subresource.** Granting `pods` alone does not include logs; add `"pods/log"` to `resources`.
11. **`kubectl auth can-i <verb> <resource> --as=<user-or-serviceaccount>`** (with `--list` to dump everything).

---

## Phase 6 — Add-ons and storage

1. CoreDNS is a Deployment. With zero nodes its pods stay `Pending`, so the add-on never reaches `ACTIVE` and `terraform apply` fails with a timeout that looks like an add-on bug.
2. **It gives every pod a real IP from your VPC subnet** instead of a fake overlay IP behind a tunnel. Benefits: no encapsulation overhead, security groups and Flow Logs apply to pods, direct reachability. **The price: you can run out of subnet IPs**, and pod density per node is capped by ENI/IP limits.
3. **`max-pods` is baked into the kubelet configuration at node boot.** Enabling prefix delegation only affects newly launched nodes — you must replace the existing ones.
4. The scheduler picks a node **first**, then the EBS volume is created **in that node's AZ**. It prevents the permanent `volume node affinity conflict` failure where an eagerly-created volume lands in an AZ the pod was never scheduled into.
5. (a) gp3 gives **3,000 IOPS baseline regardless of size** (gp2 gives 3 IOPS per GB, so a 50 GB gp2 gets a miserable 150); (b) gp3 is about **20% cheaper**. Also gp3's IOPS and throughput are independently tunable.
6. **Undefined behaviour** — Kubernetes picks one arbitrarily, so PVCs without an explicit `storageClassName` land on whichever it happened to choose. Verify with `kubectl get sc`; exactly one line should say `(default)`.
7. Prometheus's TSDB does heavy small random writes and memory-mapping. NFS latency makes it slow, and network hiccups can corrupt the database. It wants a local block device — EBS gp3.
8. `ndots:5` in every pod's `/etc/resolv.conf` means any name with **fewer than 5 dots** is first tried against every cluster search domain. `api.github.com` (2 dots) produces five failed queries before the correct one — roughly quadrupling DNS load. Fix with a trailing-dot FQDN or a per-pod `dnsConfig` lowering `ndots`.
9. **StatefulSet PVCs are never deleted automatically, by design** (so you do not lose data). The EBS volumes survive `helm uninstall` and keep billing. Clean up with `kubectl delete pvc -n monitoring --all`.
10. **`OVERWRITE` on create** takes clean ownership of the self-managed version EKS pre-installed. **`PRESERVE` on update** means a later version bump does not wipe customisations you made. The pairing gives you a clean start plus safe upgrades.
11. kube-proxy binds `/metrics` to `127.0.0.1:10249` by default, so Prometheus (in a different pod) gets `connection refused` and shows a permanently red target. **Two acceptable fixes:** set `metricsBindAddress: 0.0.0.0:10249` via `update-addon`, or set `kubeProxy.enabled: false` in the Prometheus values. A disabled target beats a permanently broken one.

---

## Phase 6B — Your First Web Server

1. **A bare Pod is a pet — nothing recreates it.** If the node dies, the pod dies with it, permanently. A Deployment manages a ReplicaSet that maintains N pods, so failures self-heal. You also lose rolling updates, rollback history, and declarative scaling.
2. **A `nodeSelector` attracts; a taint repels.** The nodeSelector narrows where a pod *may* go (only nodes with `workload-type=web`). The taint stops *everything else* coming in. With only a nodeSelector, your pods land correctly but nothing stops other workloads sharing the nodes — no isolation. With only a taint, your own pods are repelled too, unless they carry a toleration. You need the nodeSelector **and** the toleration on the pod, plus the label **and** the taint on the node.
3. **`NoSchedule`** rejects new pods without a matching toleration; pods already running are untouched. **`NoExecute`** does that *and evicts pods already running* that lack the toleration. `NoExecute` is the one that has caused outages — people add it to a live node group thinking it is simply a stronger `NoSchedule`, and immediately evict workloads they had forgotten were there.
4. **startupProbe:** "has it booted?" On failure it keeps retrying and **disables the other two probes** until it passes. **readinessProbe:** "should traffic go here now?" On failure the pod is **removed from the Service endpoints** — it is *not* restarted. **livenessProbe:** "is it wedged?" On failure the container is **restarted**.
5. The app calls a database; the database gets slow; the liveness probe times out; Kubernetes restarts the container; the restarted container reconnects and hammers the already-struggling database. **Every replica does this at once**, so a slow dependency becomes a total outage — and the restart storm masks the real cause. Liveness must test only whether the process itself is wedged.
6. **CPU is compressible, memory is not.** Hitting a CPU limit causes *throttling* — the app just goes slow, adding latency at the worst possible moment. Hitting a memory limit means the OOM killer terminates the container. So a memory limit is a genuine safety net for the node, while a CPU limit only hurts. Set a CPU **request** (guaranteed share) with no CPU limit.
7. **The scheduler assumes the pod needs nothing** and packs nodes until they collapse. You also land in the **`BestEffort`** QoS class, which is the **first to be evicted** under node memory pressure.
8. **Ports below 1024 are privileged on Linux.** Binding port 80 requires root or the `NET_BIND_SERVICE` capability, and the pod runs as non-root user 101 to satisfy the `restricted` Pod Security profile. The Service maps 80 → 8080, so callers still use the normal port and nobody outside the pod notices.
9. Container `ports[].name: http` (on 8080) ← Service `targetPort: http`, exposing `port: 80` under `name: http` ← Ingress `backend.service.port.name: http`. **Names decouple the layers:** change the container port number and nothing else needs editing. With numbers you must update three files, and missing one gives a Service that resolves but never answers.
10. **The Service.** Empty endpoints means the Service's `selector` matches no pod labels. The Deployment and Ingress are irrelevant to this symptom — the Ingress is downstream of the Service, and the Deployment's own selector is a separate thing.
11. **The node can never be drained.** Evicting any pod would drop availability below 3, so the PDB blocks it. It breaks the moment you upgrade the node group, drain a node, or let the autoscaler scale down — the operation hangs for hours and then fails. `minAvailable` must be **less than** `replicas`.
12. **ConfigMap changes do not restart pods.** A mounted ConfigMap eventually updates the file on disk (up to ~60s), but nginx never re-reads its config, and `subPath` mounts never update at all. **Two fixes:** bump the `configmap-revision` pod annotation (which changes the pod template and triggers a rollout), or run `kubectl rollout restart deploy/hello-world`.
13. **A sidecar is a second container in the same pod**, running alongside the main one to add a capability the main container does not have — here, translating nginx's status page into Prometheus format. **Containers in a pod share a network namespace**, so the exporter reaches nginx on `127.0.0.1:8080` with no Service, no DNS, and no network hop. It is how you instrument software you cannot modify.
14. **`DoNotSchedule` is a hard rule** — if the spread cannot be satisfied, pods stay `Pending` forever rather than being placed imperfectly. That turns a minor imbalance (say, one AZ temporarily short of capacity) into an outage. `ScheduleAnyway` treats it as a strong preference, which is what you almost always want.
15. When a pod is deleted, endpoint removal and `SIGTERM` happen **in parallel, not in order** — and `SIGTERM` usually wins, so the container stops accepting connections while the load balancer is still sending traffic. A `preStop` sleep (a) holds the container open while the endpoint removal propagates through kube-proxy on every node, and (b) gives the ALB time to complete target deregistration, which is slower still.

---

## Phase 7 — Prometheus

1. **Counter, Gauge, Histogram, Summary.** Never graph a **counter** directly — it only ever goes up, so the graph is meaningless. Use `rate(counter[5m])`, which also handles counter resets correctly.
2. `up` is generated automatically for every scrape: **1** if the scrape succeeded, **0** if it failed. It is a free liveness check for every target, and `up == 0` is the single most valuable alert you can write.
3. **`kubeControllerManager`, `kubeScheduler`, `kubeEtcd`.** EKS runs these in an AWS-owned account with no reachable endpoint, so the ServiceMonitors fail forever, firing `TargetDown` alerts from day one and teaching your team to ignore alerts.
4. (a) `serviceMonitorSelectorNilUsesHelmValues` is still `true`, so Prometheus only picks up ServiceMonitors labelled `release: <helm-release>`; (b) the `endpoints[].port` used a **number instead of the Service's port name** (or the Service port has no name at all). Also check the `selector` matches the **Service's** labels, not the pod's.
5. Kubernetes enforces CPU limits by **throttling**. A throttled Prometheus misses scrapes, which creates gaps, which break `rate()` and fire false alerts. A CPU *request* reserves scheduler capacity without throttling. Memory is different — it is OOM-killed, not throttled — so a memory limit is a genuine safety net.
6. `300,000 × (1,296,000 s / 30 s) × 2 bytes ≈ 25.9 GB`. So a 30–40 GB volume, with `retentionSize` set to ~80% of it.
7. **User IDs, request/session IDs, full URLs with query parameters** (also emails, timestamps, container IDs, pod IPs). Each distinct value creates a new time series — a million users means a million series, roughly 4 GB of RAM for one metric — and Prometheus gets OOM-killed.
8. `container_memory_usage_bytes` includes reclaimable page cache and **overstates** real usage. `container_memory_working_set_bytes` is what the OOM killer actually evaluates.
9. It makes Prometheus discover ServiceMonitors (and PodMonitors, rules, probes) in **every namespace regardless of labels**. If left `true`, your own ServiceMonitors are silently ignored with no error anywhere.
10. **Watchdog is a deliberate always-firing heartbeat.** If you stop receiving it, your alerting pipeline is broken. In production you route it to a real dead-man's-switch service (healthchecks.io, Cronitor, PagerDuty heartbeat) rather than to `"null"`.
11. **`group_by`** in the Alertmanager route (e.g. `["namespace", "alertname"]`), together with `group_wait`/`group_interval`. Without grouping, one node failure pages you once per affected pod.
12. Client-side `kubectl apply` stores a full copy of the object in the `last-applied-configuration` **annotation**, which is capped at 262144 bytes — and the Prometheus Operator CRDs exceed that. Fix: **`kubectl apply --server-side --force-conflicts`** (or `ServerSideApply=true` in Argo).
13. **Prometheus has no authentication at all.** Anyone who reaches port 9090 can read every metric and, via the admin API, delete data. Use port-forward or an authenticating proxy.

---

## Phase 8 — Grafana

1. **In Prometheus** — check `/targets` and run the query in Explore. Grafana stores no metrics; it only draws what Prometheus returns, so empty panels almost always mean the data was never scraped.
2. Its own **configuration**: dashboards, users, folders, alert rules, API keys, datasource definitions — by default in an embedded SQLite file at `/var/lib/grafana`.
3. (a) Dashboards survive the pod, the volume, and the whole cluster; (b) changes get **code review** like everything else; (c) they can be recreated on a new cluster instantly (disaster recovery) — and they ship alongside the app they monitor.
4. `proxy` means the **Grafana server** makes the request. `direct` means the **browser** does — which cannot resolve an in-cluster `svc.cluster.local` address, and would leak internal addresses to clients.
5. Without a pinned `revision` you get whatever is currently latest on grafana.com, which can change under you and silently break panels. (It also requires internet access at pod start, so air-gapped clusters need the ConfigMap method.)
6. Anonymous users can hit the **Grafana datasource proxy**, which means anyone who reaches the URL can run **arbitrary PromQL** against your Prometheus — not just view the dashboards you intended.
7. (a) Missing subnet tags (`kubernetes.io/role/elb`), so the AWS Load Balancer Controller cannot auto-discover subnets; (b) the AWS Load Balancer Controller is not installed at all (EKS does not ship one).
8. `$__rate_interval` is a Grafana variable that computes a rate window appropriate to the **current zoom level and scrape interval**. A hard-coded `[5m]` produces wrong or empty results when you zoom out to 30 days.
9. ```promql
   sum(rate(http_requests_total{job="checkout"}[5m]))
   100 * sum(rate(http_requests_total{job="checkout",status=~"5.."}[5m])) / sum(rate(http_requests_total{job="checkout"}[5m]))
   histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{job="checkout"}[5m])))
   ```
10. Rules that live with Prometheus **keep working when Grafana is down or being upgraded** — and Grafana is the component you restart most. Alerting should not depend on your dashboard tool.
11. **`alb.ingress.kubernetes.io/group.name`** — it shares a single ALB across many Ingresses instead of creating one (~$16/month) per Ingress.
12. The persistent volume is `ReadWriteOnce` and cannot be attached to two pods at once, so the Deployment must use `strategy: Recreate` — the old pod must fully terminate before the new one starts.

---

## Phase 9 — Argo CD and GitOps

1. (a) **No cluster credentials leave the cluster** — CI only needs write access to git; (b) **drift is corrected automatically**; (c) **git is the audit log and the rollback mechanism** (`git blame`, `git revert`). Also: disaster recovery is one manifest.
2. It reverts any manual change to the cluster so it matches git again — within roughly **3 minutes** (default `timeout.reconciliation: 180s`).
3. It **deletes resources removed from git.** Combined with `selfHeal` and no branch protection, a bad merge to `main` reaches production within three minutes with no human in the loop — so branch protection on the config repo becomes a production safety control.
4. **App of apps:** you apply one `Application` by hand, once; it watches a folder of *other* Application manifests, each of which watches its own path. "Bootstrap" is that single manual `kubectl apply` — the only one you ever do. Adding an app afterwards is committing one YAML file.
5. Branches for environments cause endless merge conflicts, cherry-pick mistakes, and silent configuration drift. **Folders with Kustomize overlays** on one branch make promotion an explicit PR editing one file, and shared changes to `base/` apply everywhere automatically.
6. Client-side apply stores the whole object in the `last-applied-configuration` annotation, capped at 262144 bytes; the Prometheus Operator CRDs are bigger. **`ServerSideApply=true`.**
7. The Prometheus Operator injects a TLS `caBundle` into its webhook configurations *after* apply, and the API server writes CRD `.status`. Argo sees fields it did not write and calls it drift. **You need both** `ignoreDifferences` (with `jqPathExpressions` for the caBundle and `jsonPointers: ['/status']`) **and** `- RespectIgnoreDifferences=true` in `syncOptions` — without the second, self-heal still overwrites.
8. Argo compares **rendered manifests**, and `image: myapp:latest` is byte-identical before and after your push. Argo reports `Synced` and deploys nothing. Use immutable tags (git SHA, semver) or a digest.
9. **`argocd.argoproj.io/secret-type=repository`.** Without it the Secret is inert and you get repository authentication failures with no obvious cause.
10. An **AppProject** restricts which repos an Application may deploy from, which clusters/namespaces it may write to, and which resource kinds it may create. The built-in `default` project allows **everything from anywhere to anywhere** — so anyone who can create an Application there can deploy arbitrary code as cluster-admin.
11. **Never in git as plaintext.** Two approaches: **External Secrets Operator** (git holds only a *reference* to AWS Secrets Manager; the operator authenticates via Pod Identity and syncs the value) — **best for AWS**; and **Sealed Secrets** (encrypted with a cluster public key, safe to commit). Also SOPS and Vault Agent Injector.
12. **Anyone who can merge into `gitops/apps/` can run anything as root on your cluster.** Branch protection, required reviews, and CODEOWNERS on that folder are production security controls, not conveniences.
13. Because that gives CI cluster-admin credentials and makes the pipeline, not git, the source of truth. **CI should commit the new image tag to the config repo** (e.g. `yq -i '.images[0].newTag = "$SHA"'`), and Argo deploys it.

---

## Phase 10 — Verify and troubleshoot

1. An EBS volume was created **before** the pod was scheduled, landing in an AZ the pod cannot reach — and an EBS volume lives in exactly one AZ. **`volumeBindingMode: WaitForFirstConsumer`** prevents it by scheduling the pod first.
2. **OOM-killed** (128 + signal 9). Fixes: raise the container's memory limit, or fix the memory leak / reduce the workload's footprint.
3. **kube-proxy**, whose `metricsBindAddress` defaults to `127.0.0.1:10249` so nothing outside the pod can reach it.
4. **The Service.** Empty endpoints means the Service's `selector` matches no pods — the problem is entirely upstream of the ServiceMonitor and Prometheus.
5. They create AWS load balancers and **ENIs inside your subnets that Terraform did not create**. Terraform cannot delete a subnet containing a foreign ENI, so destroy hangs with `DependencyViolation`.
6. **`kubectl get events -A --sort-by=.lastTimestamp | tail -40`.**
7. `--previous` shows the logs of the **container that already crashed**. Without it you get the logs of the newly-started container, which usually has not failed yet and tells you nothing.
8. **Unattached EBS volumes** (from StatefulSet PVCs that were never deleted), **NAT Gateways**, and **unassociated Elastic IPs** — plus orphaned load balancers and CloudWatch log groups set to never expire.
9. ```promql
   sum by (namespace) (kube_pod_container_resource_requests{resource="cpu"})
     - sum by (namespace) (rate(container_cpu_usage_seconds_total[1h]))
   ```
10. (1) **Delete the lab when idle** — 100%; (2) **Karpenter consolidation** — 30–50% of node spend; (3) **Spot for stateless** — 60–90% on those nodes; (4) **Graviton/arm64** — ~20% off compute. (Then: right-sizing requests, VPC endpoints, gp3, log retention.)
11. **(a) EBS volumes in state `available`** — a StatefulSet was deleted and Kubernetes never deletes its PVCs, by design. **(b) Elastic IPs with no `AssociationId`** — a NAT Gateway was deleted but the IP was never released. **(c) Load balancers with zero target groups** — a Service or Ingress was deleted after its controller was already gone, so nothing cleaned up the AWS side. **(d) Log groups with `retentionInDays: null`** — EKS creates them with a default of *never expire*, so they grow forever.
12. Because Kubernetes objects create real AWS resources that Terraform and the CLI did not create and therefore cannot delete. A `LoadBalancer` Service makes an ELB **and an ENI inside your subnet**; an ENI blocks the subnet, and the subnet blocks the VPC. You get `DependencyViolation` twenty minutes into a destroy with no indication of the cause. Deleting the Kubernetes objects first lets the AWS controllers clean up their own resources.
13. Because Argo CD has `selfHeal: true`. Delete the monitoring stack while Argo is still watching it and **Argo simply reinstalls it** within about three minutes. Argo has to go first, and its Applications need their finalizers removed or they hang in `Terminating` once the controller is gone.
14. **`helm uninstall` does not delete StatefulSet PVCs** — Kubernetes deliberately protects your data. The Prometheus and Grafana EBS volumes survive and keep billing. `92-destroy-observability.sh` deletes them explicitly with `kubectl -n monitoring delete pvc --all`.
15. AWS only allows KMS keys to be **scheduled** for deletion, 7–30 days out; `96-destroy-iam.sh` uses the 7-day minimum. The key bills about **$1/month until deletion completes**, and that cannot be skipped. The waiting period is deliberate — deleting a key permanently destroys every secret encrypted with it.
16. **The cluster's Kubernetes version fell out of standard support and moved to extended support**, which is **$0.60/hour instead of $0.10** — six times the price. It is applied automatically with no warning email. `11-cost-audit.sh` flags old minor versions in red for exactly this reason.
