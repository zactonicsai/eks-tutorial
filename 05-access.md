# Phase 5 — Access, RBAC, and Pod Permissions

> **Time:** ~5 minutes.
> **Cost:** free. **Value:** enormous. This is the phase that keeps you out of the news.

---

## 📖 Lesson 5.1 — Two completely separate questions

Every request to the Kubernetes API answers two questions in order:

1. **Authentication (authn):** *Who are you?*
2. **Authorization (authz):** *Are you allowed to do that?*

On EKS these are handled by two different systems, and mixing them up is the source of most confusion.

```
  aws eks get-token
        │
        ▼
┌───────────────────┐   "You are arn:aws:iam::...:role/Dev"
│  AUTHENTICATION   │   ← AWS IAM + EKS Access Entries
│      (AWS)        │
└─────────┬─────────┘
          ▼
┌───────────────────┐   "That identity may list pods in namespace 'demo'"
│  AUTHORIZATION    │   ← Kubernetes RBAC (or an EKS Access Policy)
│   (Kubernetes)    │
└───────────────────┘
```

**AWS IAM tells the cluster who you are. Kubernetes RBAC decides what you may do.**

> ⚠️ This is why `iam:PassRole` and even `AdministratorAccess` in IAM do **not** automatically give you `kubectl` powers. You can have full AWS admin and still get `Unauthorized` from a cluster. That surprises everybody once.

---

## 📖 Lesson 5.2 — Access Entries

An **Access Entry** links an IAM principal to the cluster. It comes in two parts:

**Part 1 — the entry** ("this identity exists here"):

```bash
aws eks create-access-entry \
  --cluster-name learn-eks-dev \
  --principal-arn arn:aws:iam::111122223333:role/Developer \
  --type STANDARD
```

**Part 2 — the policy** ("and it may do this"):

```bash
aws eks associate-access-policy \
  --cluster-name learn-eks-dev \
  --principal-arn arn:aws:iam::111122223333:role/Developer \
  --policy-arn arn:aws:iam::aws:policy/AmazonEKSViewPolicy \
  --access-scope type=namespace,namespaces=demo,staging
```

### The AWS-managed access policies

| Policy | Powers |
|---|---|
| `AmazonEKSClusterAdminPolicy` | Everything. `cluster-admin`. |
| `AmazonEKSAdminPolicy` | Admin over workloads, but cannot modify cluster-scoped RBAC |
| `AmazonEKSEditPolicy` | Create/update/delete workloads. Cannot read Secrets. |
| `AmazonEKSViewPolicy` | Read-only. **Give this to most people.** |
| `AmazonEKSAdminViewPolicy` | View, *including* Secrets and other sensitive kinds |

### Access scope

```bash
--access-scope type=cluster
--access-scope type=namespace,namespaces=team-a,team-b
```

> ⭐ **Namespace scope is the single most useful access-control feature here.** Give each team edit rights only in their own namespaces, and nobody can accidentally delete another team's deployment.

### Entry types

| `--type` | Used for |
|---|---|
| `STANDARD` | Humans and CI roles |
| `EC2_LINUX` | Node IAM roles (managed node groups create these automatically) |
| `FARGATE_LINUX` | Fargate pod execution roles |

> ⚠️ **A role ARN with a path breaks matching.** `arn:aws:iam::123:role/service-role/MyRole` and `arn:aws:iam::123:role/MyRole` are different strings. Also, when you assume a role, your caller identity is an **STS assumed-role ARN** (`arn:aws:sts::123:assumed-role/MyRole/session`) but the Access Entry must use the **IAM role ARN** (`arn:aws:iam::123:role/MyRole`). EKS normalises this for you, but if it is not working, that mismatch is the first thing to check.

---

## 📖 Lesson 5.3 — Kubernetes RBAC, when you need more control

The AWS-managed policies cover 90% of cases. For the rest, use native RBAC. Four objects:

| Object | Scope | Answers |
|---|---|---|
| **Role** | one namespace | "what may be done here" |
| **ClusterRole** | whole cluster | "what may be done anywhere" |
| **RoleBinding** | one namespace | "who gets that Role here" |
| **ClusterRoleBinding** | whole cluster | "who gets that ClusterRole everywhere" |

```yaml
# A Role: read-only access to pods and their logs, in namespace "demo"
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  namespace: demo
  name: pod-reader
rules:
  - apiGroups: [""]                       # "" = the core API group
    resources: ["pods", "pods/log"]       # note the subresource for logs
    verbs: ["get", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  namespace: demo
  name: devs-read-pods
subjects:
  - kind: Group                # comes from the Access Entry's kubernetesGroups
    name: developers
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: Role
  name: pod-reader
  apiGroup: rbac.authorization.k8s.io
```

Line notes:
- `apiGroups: [""]` — the empty string is the **core** group (Pod, Service, ConfigMap, Secret). Deployments live in `"apps"`, Ingress in `"networking.k8s.io"`.
- `pods/log` is a **subresource**. Granting `pods` alone does not let you run `kubectl logs`.
- `verbs` — `get` is one object, `list` is many, `watch` is a live stream. `kubectl get pods` needs `list`. Grant all three.

> ⚠️ **RBAC is additive only. There is no `deny`.** You cannot write "allow everything except Secrets." You grant exactly what is needed and nothing more. A common mistake is granting `verbs: ["*"]` on `resources: ["*"]` "temporarily" and never removing it.

To connect Access Entries to your own RBAC, use `kubernetesGroups`:

```bash
aws eks create-access-entry \
  --cluster-name learn-eks-dev \
  --principal-arn arn:aws:iam::111122223333:role/Developer \
  --type STANDARD \
  --kubernetes-groups developers      # <- now RBAC bindings on "developers" apply
```

---

## 📖 Lesson 5.4 — How pods get AWS permissions

Your Prometheus, your EBS driver, your app that reads S3 — they all need AWS credentials. There are four ways, three of which are wrong.

| Approach | Verdict |
|---|---|
| Hard-code keys in a Secret | ❌ Never. Keys leak, never rotate, and end up in git. |
| Let pods use the **node's** IAM role | ❌ Every pod on that node gets the same powers. One compromised pod owns everything. |
| **IRSA** (IAM Roles for Service Accounts) | ✅ Good. The established standard. |
| **EKS Pod Identity** | ✅ **Better and simpler. Use for new work.** |

### IRSA — how it works

1. The cluster is an OIDC provider (Phase 3).
2. Kubernetes projects a signed JWT into the pod at `/var/run/secrets/eks.amazonaws.com/serviceaccount/token`.
3. The AWS SDK sees `AWS_ROLE_ARN` and `AWS_WEB_IDENTITY_TOKEN_FILE` in the environment.
4. It calls `sts:AssumeRoleWithWebIdentity`, sending the token.
5. IAM validates the signature against the registered OIDC provider, checks the trust policy, and returns temporary credentials.

The trust policy is the fiddly part:

```json
{
  "Effect": "Allow",
  "Principal": { "Federated": "arn:aws:iam::111122223333:oidc-provider/oidc.eks.us-east-1.amazonaws.com/id/ABC123" },
  "Action": "sts:AssumeRoleWithWebIdentity",
  "Condition": {
    "StringEquals": {
      "oidc.eks.us-east-1.amazonaws.com/id/ABC123:sub": "system:serviceaccount:monitoring:my-app",
      "oidc.eks.us-east-1.amazonaws.com/id/ABC123:aud": "sts.amazonaws.com"
    }
  }
}
```

> ⚠️ **Use `StringEquals`, not `StringLike`, and always include the `:aud` condition.** A trust policy using `StringLike` with a wildcard like `system:serviceaccount:*:*` lets **any** service account in the cluster assume the role. This is a real, commonly-found misconfiguration.

Then annotate the ServiceAccount:

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: my-app
  namespace: monitoring
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::111122223333:role/my-app-role
```

**IRSA's pain points:** the trust policy hard-codes the cluster's OIDC ID, so the same role cannot be reused across clusters; and it is easy to get the `sub` string subtly wrong (it is `system:serviceaccount:<namespace>:<name>` — three colons, exactly).

### Pod Identity — the better way

Introduced in late 2023. The trust policy becomes generic:

```json
{
  "Effect": "Allow",
  "Principal": { "Service": "pods.eks.amazonaws.com" },
  "Action": ["sts:AssumeRole", "sts:TagSession"]
}
```

No cluster ID. No OIDC. **The same role works on every cluster.** Then you create an association:

```bash
aws eks create-pod-identity-association \
  --cluster-name learn-eks-dev \
  --namespace monitoring \
  --service-account my-app \
  --role-arn arn:aws:iam::111122223333:role/my-app-role
```

| | IRSA | Pod Identity |
|---|---|---|
| Needs OIDC provider | Yes | No |
| Trust policy | Cluster-specific | Generic, reusable |
| ServiceAccount annotation | Required | Not needed |
| Role reuse across clusters | ❌ | ✅ |
| Needs an agent DaemonSet | No | Yes (`eks-pod-identity-agent`) |
| Works on Fargate | ✅ | ❌ (as of writing) |
| Supported by every Helm chart | ✅ | Improving, not universal |

> ⭐ **Recommendation:** Pod Identity for anything you control. Keep the OIDC provider registered anyway, because plenty of third-party charts still assume IRSA. Our build does exactly this — Pod Identity for the CNI and EBS driver, OIDC provider created but idle.

> ⚠️ **`sts:TagSession` is mandatory in the Pod Identity trust policy.** Leave it out and you get an opaque `AccessDenied` with no hint about the missing action. This trips up almost everyone the first time.

---

## 🔧 Build it — Terraform

File: `terraform/07-access.tf`

```hcl
resource "aws_eks_access_entry" "admins" {
  for_each      = toset(var.admin_principal_arns)
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = each.value
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "admins" {
  for_each      = toset(var.admin_principal_arns)
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = each.value
  policy_arn    = "arn:aws:iam::aws:policy/AmazonEKSClusterAdminPolicy"

  access_scope { type = "cluster" }
  depends_on = [aws_eks_access_entry.admins]
}
```

`toset()` converts a list into a set, which `for_each` requires. The `depends_on` matters: the policy association fails if the entry does not exist yet, and Terraform cannot infer the ordering from these attributes alone.

Set it in `terraform.tfvars`:

```hcl
admin_principal_arns = [
  "arn:aws:iam::111122223333:role/PlatformAdmin",
  "arn:aws:iam::111122223333:role/BreakGlass",
]
```

---

## 🔧 Build it — AWS CLI

```bash
./05-access.sh arn:aws:iam::111122223333:role/Developer view
./05-access.sh arn:aws:iam::111122223333:role/Deployer  edit
```

---

## ✅ Verify

```bash
# 1. Who does the cluster think I am?
aws sts get-caller-identity

# 2. All access entries
aws eks list-access-entries --cluster-name "$CLUSTER_NAME" --output table

# 3. Detail on one
aws eks describe-access-entry --cluster-name "$CLUSTER_NAME" \
  --principal-arn arn:aws:iam::111122223333:role/Developer

# 4. What policies does it have?
aws eks list-associated-access-policies --cluster-name "$CLUSTER_NAME" \
  --principal-arn arn:aws:iam::111122223333:role/Developer

# 5. THE MOST USEFUL RBAC COMMAND THERE IS
kubectl auth can-i --list
kubectl auth can-i delete pods -n kube-system
kubectl auth can-i create deployments -n demo

# 6. Test as SOMEONE ELSE without logging in as them
kubectl auth can-i get secrets -n demo --as=system:serviceaccount:demo:default

# 7. Pod Identity associations
aws eks list-pod-identity-associations --cluster-name "$CLUSTER_NAME" --output table

# 8. Prove a pod really has the right identity
kubectl -n kube-system exec -it deploy/ebs-csi-controller -c ebs-plugin -- \
  sh -c 'echo $AWS_ROLE_ARN; aws sts get-caller-identity' 2>/dev/null || true
```

**`kubectl auth can-i --as=...` is the tool to reach for** whenever someone says "I can't do X." You reproduce their exact permissions without needing their credentials.

---

## ⚠️ Gotchas

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | `Unauthorized` despite AWS admin | IAM ≠ Kubernetes RBAC | Create an Access Entry |
| 2 | Access entry exists, still denied | Entry created, **policy not associated** | Both steps are required |
| 3 | Works for one person, not another | Role path or assumed-role ARN mismatch | Use the plain IAM role ARN |
| 4 | Pod gets `AccessDenied` from AWS | Wrong `sub` in the IRSA trust policy | It is `system:serviceaccount:<ns>:<sa>`, exactly |
| 5 | Pod Identity silently does nothing | `eks-pod-identity-agent` not installed | Install the add-on first |
| 6 | Pod Identity `AccessDenied`, no detail | Missing `sts:TagSession` in trust policy | Add it |
| 7 | Pod uses the node's role instead | No association, SDK fell back to IMDS | Set hop limit 1 so the fallback cannot happen |
| 8 | `kubectl logs` denied but `get pods` works | Missing the `pods/log` subresource | Add it to the Role |
| 9 | Everyone is cluster-admin | Someone bound `cluster-admin` broadly | Audit: `kubectl get clusterrolebindings -o wide` |
| 10 | Migrating to `API` mode locked people out | `aws-auth` entries were not recreated as Access Entries | Migrate via `API_AND_CONFIG_MAP` first |

---

## ⭐ Best practices

1. **Nobody is cluster-admin by default.** Default everyone to `AmazonEKSViewPolicy`, scoped to their namespaces.
2. **Keep one break-glass role** with cluster-admin, that requires MFA to assume, and alarm on every use.
3. **Never use long-lived IAM access keys in pods.** Pod Identity or IRSA, always.
4. **One role per workload.** Not one shared "app role."
5. **Audit regularly:**
   ```bash
   kubectl get clusterrolebindings -o json \
     | jq -r '.items[] | select(.roleRef.name=="cluster-admin") | .metadata.name'
   ```
6. **Turn on the `audit` control-plane log** and alert on `create` of ClusterRoleBindings.
7. **Use namespace-scoped access entries** rather than cluster-wide, from day one.

---

## 📝 Quiz — Phase 5

1. Explain the difference between authentication and authorization on EKS, naming which system handles each.
2. You have `AdministratorAccess` in IAM but `kubectl get pods` says `Unauthorized`. Why?
3. Creating an Access Entry is not enough. What is the second step?
4. Which AWS-managed access policy should most engineers get, and why?
5. Write out (in words) the exact `sub` string an IRSA trust policy needs for ServiceAccount `grafana` in namespace `monitoring`.
6. Name three concrete advantages Pod Identity has over IRSA.
7. What action besides `sts:AssumeRole` must be in a Pod Identity trust policy, and what happens if you forget?
8. Why is `StringLike` with a wildcard dangerous in an IRSA trust policy?
9. RBAC has no `deny` rule. What does that force you to do differently?
10. A developer says "I can't read logs but I can list pods." What is missing?
11. What single command reproduces another identity's permissions without their credentials?

**Answers:** `11-quiz-answers.md`

---

**Next:** [`06-addons.md`](06-addons.md) — add-ons and storage.
