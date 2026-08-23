# Phase 9 — Argo CD and GitOps

> **Time:** ~10 minutes to install, then you change how you work forever.

---

## 📖 Lesson 9.1 — Push vs. pull

**Push deployment** (what CI/CD normally does):

```
GitHub Actions ──kubectl apply──▶ cluster
```

Problems: CI needs cluster-admin credentials stored in GitHub; if someone changes the cluster by hand nothing notices; nobody can tell you what is *actually* running versus what the last pipeline *tried* to run.

**Pull deployment (GitOps):**

```
cluster ──polls every 3 min──▶ GitHub
        ──applies the difference
```

Better because:
- ✅ **No cluster credentials leave the cluster.** CI only writes to git.
- ✅ **Drift is corrected automatically.** Hand-edit something and it reverts.
- ✅ **Git is the audit log.** "Who changed this and why" is `git blame`.
- ✅ **Rollback is `git revert`.**
- ✅ **Disaster recovery is trivial.** New cluster + one manifest = everything back.

### The four GitOps principles

1. **Declarative** — the whole system is described as data, not scripts.
2. **Versioned and immutable** — git is the source of truth, with full history.
3. **Pulled automatically** — agents in the cluster pull approved changes.
4. **Continuously reconciled** — agents constantly fix drift.

---

## 📖 Lesson 9.2 — Argo CD's parts

| Component | Job |
|---|---|
| **application-controller** | The engine. Compares git to cluster, applies differences. |
| **repo-server** | Clones repos, renders Helm/Kustomize into plain YAML. |
| **api-server** | The web UI, CLI, and gRPC API. |
| **redis** | Cache of rendered manifests. |
| **applicationset-controller** | Generates many Applications from a template. |
| **dex** | Optional SSO broker. |

### The Application object

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: demo-app
  namespace: argocd          # Applications MUST live in the argocd namespace
spec:
  project: platform          # which AppProject's rules apply
  source:
    repoURL: https://github.com/you/gitops.git
    targetRevision: main
    path: manifests/demo-app
  destination:
    server: https://kubernetes.default.svc   # "this cluster"
    namespace: demo
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
```

| Field | Meaning |
|---|---|
| `source.repoURL` | Where the truth lives |
| `targetRevision` | Branch, tag, or commit SHA. **Use a tag or SHA in production.** |
| `path` | Folder inside the repo |
| `destination.server` | `kubernetes.default.svc` = the cluster Argo runs in |
| `prune: true` | Delete things removed from git |
| `selfHeal: true` | Revert manual cluster changes |

> ⚠️ **`prune: false` is the default, and it silently accumulates garbage.** You delete a file from git, the resource stays in the cluster forever. Six months later nobody knows what half the objects are. Turn pruning on — but understand it: **deleting a file deletes the resource.** With `selfHeal` also on, a bad merge to `main` reaches production within three minutes with no human in the loop. That is the trade: fast and self-correcting, but your branch protection rules are now your production safety.

> ⭐ **A good middle ground:** `selfHeal: true` everywhere (drift correction is pure upside), `prune: true` for apps, and `automated` **off** for the most critical workloads so a human clicks Sync.

---

## 📖 Lesson 9.3 — App of Apps

The bootstrapping question: if everything comes from git, how does the first thing get there?

**Answer: one manifest, applied by hand, once.** It points at a folder full of *other* Applications.

```
kubectl apply -f root-app.yaml
        │
        ▼
   Application "root"  ──watches──▶  gitops/apps/
                                       ├── 01-monitoring.yaml   → Application
                                       ├── 02-demo-app.yaml     → Application
                                       └── 03-ingress.yaml      → Application
                                             │
                                             ▼ each watches its own path
                                        actual workloads
```

Adding a new app to the cluster is now: **commit one YAML file to `gitops/apps/`.** No kubectl, no console.

### Sync waves for ordering

```yaml
metadata:
  annotations:
    argocd.argoproj.io/sync-wave: "-1"
```

Lower numbers sync first. Waves are how you say "CRDs before the things that use them," or "monitoring before apps."

| Wave | Typical contents |
|---|---|
| `-3` | Namespaces, CRDs |
| `-2` | Cert-manager, External Secrets, ALB controller |
| `-1` | **Monitoring** (so it captures apps starting) |
| `0` | Default |
| `1` | Applications |

> ⚠️ **Argo waits for each wave to be Healthy before starting the next.** So a resource with no health check, or one stuck Progressing, blocks everything behind it forever. If a sync seems hung, look at the lowest unfinished wave.

### AppProjects — guard rails

```yaml
kind: AppProject
metadata: { name: platform, namespace: argocd }
spec:
  sourceRepos: ["https://github.com/YOUR-ORG/eks-gitops.git"]
  destinations:
    - { server: https://kubernetes.default.svc, namespace: monitoring }
    - { server: https://kubernetes.default.svc, namespace: demo }
  clusterResourceWhitelist: [{ group: "*", kind: "*" }]
```

An AppProject restricts which repos an Application may deploy from, which namespaces it may write to, and which kinds it may create.

> ⚠️ **The built-in `default` project allows everything, from anywhere, to anywhere.** Anyone who can create an Application in the `argocd` namespace can deploy arbitrary code from an arbitrary repo as cluster-admin. Create real projects early.

---

## 📖 Lesson 9.4 — Repository structure

**Do not use branches for environments.** `dev`/`staging`/`prod` branches sound intuitive and cause endless merge conflicts, cherry-pick mistakes, and configuration drift.

**Use folders:**

```
gitops/
├── apps/                          # app-of-apps: one Application per file
│   ├── 01-monitoring.yaml
│   └── 02-demo-app.yaml
├── bootstrap/
│   ├── project.yaml
│   └── root-app.yaml
├── values/                        # Helm values, reviewed like code
│   └── kube-prometheus-stack.yaml
└── manifests/
    └── demo-app/
        ├── base/                  # Kustomize base
        └── overlays/
            ├── dev/
            └── prod/
```

Then dev and prod are two Applications pointing at two overlay paths on the **same branch**. A change to `base/` affects both; a change to `overlays/prod/` affects only prod. Promotion is a PR editing an image tag in one overlay.

### The multi-source pattern (Argo 2.6+)

You want an upstream Helm chart but with *your* values file under review. Multi-source does exactly this:

```yaml
spec:
  sources:
    - repoURL: https://prometheus-community.github.io/helm-charts
      chart: kube-prometheus-stack
      targetRevision: 65.5.0
      helm:
        valueFiles:
          - $values/gitops/values/kube-prometheus-stack.yaml
    - repoURL: https://github.com/YOUR-ORG/eks-gitops.git
      targetRevision: main
      ref: values          # contributes files only, deploys nothing
```

`$values` refers to the source with `ref: values`. Before this existed, people forked charts — which is miserable to maintain.

> ⚠️ **An Application uses either `source:` (one) or `sources:` (many). Never both.** Argo rejects a manifest with both, with a validation error people find confusing.

---

## 📖 Lesson 9.5 — ⚠️ The Argo + Prometheus gotcha

This one hits nearly everyone who puts kube-prometheus-stack behind Argo CD.

```
Failed to sync: metadata.annotations: Too long: must have at most 262144 bytes
```

**Why:** normal `kubectl apply` is *client-side*. It stores a copy of the whole object in the `kubectl.kubernetes.io/last-applied-configuration` annotation so it can diff later. Annotations are capped at 256 KB. The Prometheus Operator CRDs are **larger than that**.

**Fix — one sync option:**

```yaml
syncPolicy:
  syncOptions:
    - ServerSideApply=true
```

Server-side apply lets the **API server** track field ownership instead of stuffing a copy into an annotation. No annotation, no limit.

### The other one: permanent OutOfSync

The Prometheus Operator injects a TLS CA bundle into its webhook configurations *after* they are applied. Argo sees a field it did not write, calls it drift, and reports `OutOfSync` forever. With `selfHeal: true` it fights the operator in a loop.

```yaml
ignoreDifferences:
  - group: admissionregistration.k8s.io
    kind: MutatingWebhookConfiguration
    jqPathExpressions: ['.webhooks[]?.clientConfig.caBundle']
  - group: admissionregistration.k8s.io
    kind: ValidatingWebhookConfiguration
    jqPathExpressions: ['.webhooks[]?.clientConfig.caBundle']
  - group: apiextensions.k8s.io
    kind: CustomResourceDefinition
    jsonPointers: ['/status']
```

And add `- RespectIgnoreDifferences=true` to `syncOptions`, or `ignoreDifferences` affects only the *diff view* and self-heal still overwrites.

**The same pattern applies elsewhere:** ignore `.spec.replicas` on Deployments managed by an HPA, and `.spec.template.spec.containers[].image` if something else mutates images.

---

## 📖 Lesson 9.6 — Secrets in GitOps

**The unsolved problem:** git is the source of truth, but you cannot put passwords in git.

Four answers:

| Approach | How | Verdict |
|---|---|---|
| **Sealed Secrets** | Encrypt with a cluster public key; only that cluster can decrypt. Encrypted blob is safe in git. | ✅ Simple. Key is cluster-bound, so DR needs a key backup. |
| **External Secrets Operator** | A CRD that *references* AWS Secrets Manager. Git holds only the reference. | ⭐ **Best for AWS.** Rotation is automatic. |
| **SOPS + age/KMS** | Encrypt values in-place; files stay readable except the secret parts. | ✅ Great with Flux; needs a plugin for Argo. |
| **Vault Agent Injector** | Sidecar fetches from HashiCorp Vault at pod start. | ✅ If you already run Vault. |

The External Secrets version, which fits this course:

```yaml
apiVersion: external-secrets.io/v1beta1
kind: ExternalSecret
metadata:
  name: grafana-admin
  namespace: monitoring
spec:
  refreshInterval: 1h
  secretStoreRef:
    name: aws-secrets-manager
    kind: ClusterSecretStore
  target:
    name: grafana-admin        # the k8s Secret it creates
  data:
    - secretKey: admin-password
      remoteRef:
        key: prod/grafana
        property: admin_password
```

**Nothing sensitive is in git** — only the *address* of the secret. The operator authenticates with Pod Identity and syncs the value in every hour.

---

## 🔧 Build it

```bash
helm repo add argo https://argoproj.github.io/argo-helm
kubectl create namespace argocd

helm upgrade --install argocd argo/argo-cd \
  -n argocd -f helm/argocd-values.yaml --atomic --timeout 10m

# Bootstrap password
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d; echo

kubectl -n argocd port-forward svc/argocd-server 8080:80
```

**Immediately:**

```bash
argocd login localhost:8080 --username admin --insecure
argocd account update-password
kubectl -n argocd delete secret argocd-initial-admin-secret   # ⭐ do this
```

> ⚠️ **`argocd-initial-admin-secret` sits in the cluster in plaintext until you delete it.** Anyone with read access to that namespace has admin. Change the password and delete it, every time.

### `server.insecure: true`, explained

```yaml
configs:
  params:
    server.insecure: true
```

By default argocd-server serves HTTPS with a self-signed certificate. Behind an ALB that already terminates TLS, this causes an **infinite redirect loop** — the ALB sends HTTP, Argo redirects to HTTPS, the ALB rewrites, forever. Serving plain HTTP internally while the ALB handles TLS is the correct configuration. (Traffic inside the VPC between the ALB and the pod is still isolated; if you need it encrypted too, use `backend-protocol: HTTPS` and skip this flag.)

### Connecting a private repo

```bash
kubectl -n argocd create secret generic gitops-repo \
  --from-literal=type=git \
  --from-literal=url=https://github.com/YOUR-ORG/eks-gitops.git \
  --from-literal=username=git \
  --from-literal=password="$GITHUB_TOKEN"

kubectl -n argocd label secret gitops-repo \
  argocd.argoproj.io/secret-type=repository
```

> ⚠️ **That label is what makes Argo notice the secret.** Without it the secret is inert and you get authentication failures with no obvious cause.

> ⭐ Prefer a **GitHub App** or a read-only **deploy key** over a personal access token. A PAT is tied to a human who eventually leaves.

### Bootstrap

```bash
./scripts/09-gitops-bootstrap.sh https://github.com/YOUR-ORG/eks-gitops.git main
kubectl -n argocd get applications -w
```

---

## 📖 Lesson 9.7 — Image updates, done properly

Your CI builds `myapp:v1.2.3`. How does that reach the cluster without CI having cluster credentials?

**❌ Wrong:** CI runs `kubectl set image`. Now CI has cluster-admin and git is no longer the truth.

**✅ Right — CI writes to git:**

```yaml
- name: Bump image tag
  run: |
    cd gitops
    yq -i '.images[0].newTag = "${{ github.sha }}"' \
      manifests/demo-app/overlays/prod/kustomization.yaml
    git commit -am "deploy ${{ github.sha }}" && git push
```

Argo sees the commit and deploys. CI never touches the cluster.

**✅ Also right — Argo CD Image Updater:** a controller that watches your registry and writes the new tag back to git itself.

> ⚠️ **Never use `:latest`.** Argo compares *manifests*, and `image: myapp:latest` is byte-identical before and after your push. Argo reports Synced and deploys nothing. Use immutable tags — a git SHA or a semver — or a digest.

---

## ✅ Verify

```bash
# 1. Pods healthy
kubectl -n argocd get pods

# 2. Applications and their state
kubectl -n argocd get applications -o custom-columns=\
'NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REV:.status.sync.revision'

# 3. Via the CLI
argocd app list
argocd app get root

# 4. Why is something out of sync?
argocd app diff kube-prometheus-stack

# 5. Force a refresh from git right now
argocd app get root --refresh

# 6. THE DRIFT TEST - this is the fun one
kubectl -n demo scale deploy/demo-app --replicas=7
kubectl -n demo get deploy demo-app          # says 7
sleep 200
kubectl -n demo get deploy demo-app          # back to 2. selfHeal works.

# 7. THE PRUNE TEST
#    Delete a file from gitops/apps/ in your repo, push, then:
argocd app get root --refresh
kubectl -n argocd get applications           # the child Application is gone

# 8. THE ROLLBACK TEST
argocd app history demo-app
argocd app rollback demo-app <REVISION_ID>

# 9. Sync status of every resource in an app
argocd app resources demo-app

# 10. Prometheus should now see the demo app
kubectl -n monitoring port-forward svc/kube-prom-stack-kube-prome-prometheus 9090:9090 &
sleep 5
curl -s --data-urlencode 'query=up{job="demo-app"}' localhost:9090/api/v1/query | jq '.data.result'
```

**Pass criteria:** all Applications `Synced` + `Healthy`; the drift test reverts within ~3 minutes; the demo app appears as a healthy Prometheus target.

---

## ⚠️ Gotchas

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | `annotations: Too long: 262144 bytes` | Client-side apply on huge CRDs | `ServerSideApply=true` |
| 2 | Permanently `OutOfSync`, no visible diff | Webhook caBundle / CRD status injected after apply | `ignoreDifferences` + `RespectIgnoreDifferences=true` |
| 3 | Argo and an operator fight in a loop | `selfHeal` reverting operator-managed fields | `ignoreDifferences` on those paths |
| 4 | Repo authentication fails | Missing `argocd.argoproj.io/secret-type=repository` label | Add it |
| 5 | Infinite redirect behind an ALB | Argo serving HTTPS behind TLS termination | `server.insecure: true` |
| 6 | Sync hangs forever | A lower sync wave never becomes Healthy | Inspect the lowest unfinished wave |
| 7 | CI pushed a new image, nothing deployed | `:latest` — manifests unchanged | Immutable tags |
| 8 | Deleting an Application deleted everything | The `resources-finalizer` cascades | Expected; remove the finalizer for non-cascading delete |
| 9 | `repo-server` OOM-killed | Big Helm charts need memory to render | Raise `repoServer.resources.limits.memory` |
| 10 | Anyone can deploy anything | Everything in the `default` AppProject | Create real projects |
| 11 | Argo has admin, so any Application is cluster-admin | Inherent to the model | AppProject whitelists + review of `gitops/apps/` |
| 12 | Initial admin password still works months later | Never rotated | Delete `argocd-initial-admin-secret` |
| 13 | Two `sources` and a `source` in one Application | Not allowed | Pick one form |

> ⚠️ **The big architectural caveat:** Argo CD's controller *is* cluster-admin. Anyone who can merge a file into `gitops/apps/` can run anything, as root, on your cluster. **Branch protection on that repo is a production security control**, not a nicety. Require reviews, and consider CODEOWNERS on the `apps/` folder.

---

## ⭐ Best practices

| Practice | Lab | Production |
|---|---|---|
| Repo | one | **Separate app code from config.** Config repo is the deployment trigger |
| Environments | one | **Folders + Kustomize overlays**, never branches |
| `targetRevision` | `main` | **A tag or SHA** for prod; `main` for dev |
| Auto-sync | on everywhere | On for dev/staging; **manual sync for prod** |
| `selfHeal` | on | on |
| `prune` | on | on, with branch protection |
| Projects | default | **One AppProject per team**, tightly scoped |
| Secrets | plain Secrets | **External Secrets Operator** + Secrets Manager |
| SSO | admin password | **OIDC**, with RBAC by group |
| HA | 1 replica | `redis-ha`, 2+ of each component |
| Notifications | none | argocd-notifications → Slack on sync failure |

### A realistic promotion flow

```
1. Developer merges to app repo main
2. CI builds and pushes  myapp:abc123
3. CI opens a PR on the config repo: overlays/dev/kustomization.yaml newTag: abc123
4. PR auto-merges (dev)                  → Argo deploys to dev in <3 min
5. Smoke tests pass
6. A human opens a PR promoting abc123 to overlays/prod/
7. Two reviewers approve, PR merges
8. Argo deploys prod
9. Something is wrong → git revert → Argo rolls back in <3 min
```

Every step is a git commit. The whole audit trail is `git log`.

---

## 📝 Quiz — Phase 9

1. Name three concrete advantages of pull-based deployment over push.
2. What does `selfHeal: true` do, and roughly how fast?
3. What does `prune: true` do, and what is the danger of combining it with `selfHeal` and no branch protection?
4. Explain the app-of-apps pattern and what "bootstrap" means in it.
5. Why folders instead of branches for environments?
6. What causes the `262144 bytes` error and what one sync option fixes it?
7. kube-prometheus-stack shows permanently `OutOfSync` with an empty diff. Why, and what are the *two* things you must configure?
8. Why does `image: myapp:latest` break GitOps?
9. What label must a repository credential Secret carry, and what happens without it?
10. What is an AppProject for, and why is the `default` project dangerous?
11. Where should secrets live in a GitOps model? Name two approaches and which suits AWS best.
12. Argo CD's controller is cluster-admin. What does that imply about your git repo's permissions?
13. Why should CI never run `kubectl apply` in a GitOps setup, and what should it do instead?

**Answers:** `11-quiz-answers.md`

---

**Next:** [`10-verify-troubleshoot.md`](10-verify-troubleshoot.md) — proving it works and taking it down.
