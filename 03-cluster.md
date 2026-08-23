# Phase 3 — The EKS Cluster (Control Plane)

> **Time:** 1 minute of typing, **10–15 minutes of waiting.** This is the slowest phase. Start it, then read the lesson while it builds.
> **Cost started here:** $0.10/hour, forever, until you delete the cluster.

---

## 📖 Lesson 3.1 — What you actually get

When you run `create-cluster`, AWS builds, in an account you cannot see:

- 2–3 **api-server** instances spread across AZs, behind a load balancer
- A 3-node **etcd** cluster with automatic backups
- **scheduler** and **controller-manager**, in HA
- All the TLS certificates
- Health checks that replace any of it if it dies

You get back **one HTTPS URL**:

```
https://ABC123DEF456.gr7.us-east-1.eks.amazonaws.com
```

That is your cluster. Everything `kubectl` does is an HTTPS call to that URL.

### The ENIs in your VPC

The control plane also creates **elastic network interfaces (ENIs)** inside *your* subnets. That is how the api-server reaches back into your network for things like `kubectl exec`, `kubectl logs`, and admission webhooks.

> ⚠️ This is why you must give EKS at least 2 subnets in 2 AZs, and why those subnets need free IP addresses. It is also why the VPC refuses to delete if you tear things down in the wrong order — those ENIs are still attached.

---

## 📖 Lesson 3.2 — Public vs. private endpoint

Three possible configurations:

| Config | `kubectl` from laptop | `kubectl` from inside VPC | Verdict |
|---|---|---|---|
| Public only | ✅ | ⚠️ hairpins out to the internet and back | Avoid |
| **Public + Private** | ✅ | ✅ direct | **Use this** |
| Private only | ❌ (needs VPN/bastion) | ✅ | Most secure, most friction |

We use **public + private**, but you must restrict the public side:

```hcl
public_access_cidrs = ["203.0.113.42/32"]   # YOUR ip only
```

Find yours: `curl -s https://checkip.amazonaws.com`

> ⚠️ **`0.0.0.0/0` means the entire internet can reach your Kubernetes API server.** It is still protected by IAM authentication, so it is not *instantly* fatal, but it is a needlessly large attack surface and most auditors will fail you for it. It is fine for a 2-hour lab; it is not fine for anything real.

> **Gotcha:** when both public and private access are on, **pods and nodes inside the VPC always use the private path.** So restricting `public_access_cidrs` never breaks your workloads — only your laptop. People fear this change unnecessarily.

---

## 📖 Lesson 3.3 — The two IAM roles, and why they are different

Beginners constantly confuse these.

| | Cluster role | Node role |
|---|---|---|
| **Worn by** | The EKS service itself | Your EC2 instances |
| **Trusted principal** | `eks.amazonaws.com` | `ec2.amazonaws.com` |
| **Policy** | `AmazonEKSClusterPolicy` | `AmazonEKSWorkerNodePolicy` + ECR pull |
| **Purpose** | Lets AWS make ENIs and LBs on your behalf | Lets nodes register and pull images |

A **trust policy** answers "who may wear this hat?" A **permissions policy** answers "what can the wearer do?" You need both.

```hcl
data "aws_iam_policy_document" "cluster_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
  }
}
```

Line by line:
- `data` = compute a value, do not create anything. This one builds a JSON policy document.
- `sts:AssumeRole` = the API call that means "let me temporarily become this role."
- `type = "Service"` = the thing assuming it is an AWS service, not a person.
- `identifiers = ["eks.amazonaws.com"]` = **only** the EKS service. Nothing else, not even you, can assume this role.

> ⚠️ **IAM is eventually consistent.** You create a role and immediately use it, and AWS says *"cannot be assumed."* It just has not propagated yet. Terraform's `depends_on` mostly handles this; the shell script has an explicit `sleep 10`. If a `terraform apply` fails with an IAM error, just run it again — it usually works the second time.

---

## 📖 Lesson 3.4 — Authentication mode: `API` vs. the old ConfigMap

This is one of the most important settings on the whole cluster.

**The old way (`CONFIG_MAP`):** a ConfigMap called `aws-auth` in `kube-system` mapped IAM ARNs to Kubernetes usernames and groups. To grant someone access you edited YAML *inside the cluster*.

The problem: **one typo locked everyone out permanently.** No IAM permission could fix it, because the mapping lived inside the thing you could no longer reach. AWS Support had to rebuild clusters over this.

**The new way (`API`):** permissions live in the AWS control plane as **Access Entries**. You manage them with `aws eks create-access-entry`. Fully IAM-controlled, auditable in CloudTrail, and impossible to lock yourself out of.

```hcl
access_config {
  authentication_mode                         = "API"
  bootstrap_cluster_creator_admin_permissions = true
}
```

| Value | Meaning |
|---|---|
| `CONFIG_MAP` | Old way only. Deprecated. |
| `API_AND_CONFIG_MAP` | Both. Use this if migrating an existing cluster. |
| `API` | **New way only. Use for anything new.** |

> ⚠️ **You can move `CONFIG_MAP → API_AND_CONFIG_MAP → API`. You can never go back.** Migrate deliberately: switch to `API_AND_CONFIG_MAP`, create Access Entries for everyone, verify, *then* switch to `API`.

**`bootstrap_cluster_creator_admin_permissions = true`** grants cluster-admin to whichever IAM identity ran the create call.

> ⚠️ **Know which identity that is.** If you build with a CI role like `GitHubActionsRole`, then *that role* is the admin — not you. You will connect from your laptop and get `error: You must be logged in to the server (Unauthorized)`. Always add your human role to `admin_principal_arns` too.

---

## 📖 Lesson 3.5 — Secrets encryption with KMS

Kubernetes Secrets are, by default, **base64-encoded, not encrypted**. Base64 is not security; it is an encoding anyone can reverse in one command.

```hcl
encryption_config {
  provider { key_arn = aws_kms_key.eks.arn }
  resources = ["secrets"]
}
```

This turns on **envelope encryption**: Kubernetes generates a data key, encrypts the secret with it, then encrypts *that key* with your KMS key before writing to etcd. Even someone with raw etcd access gets ciphertext.

> ⚠️ **You cannot remove or change this key later.** Deleting the KMS key permanently bricks the cluster — every secret becomes unreadable. Set `deletion_window_in_days` and never delete the key while the cluster exists.

`enable_key_rotation = true` rotates the underlying material yearly at no extra cost. Always on.

---

## 📖 Lesson 3.6 — Control plane logging

```hcl
enabled_cluster_log_types = ["api", "audit", "authenticator", "controllerManager", "scheduler"]
```

| Type | What it records | Worth it? |
|---|---|---|
| `audit` | **Every API call**: who, what, when | ✅ Essential for security |
| `authenticator` | IAM → Kubernetes auth attempts | ✅ Essential for debugging "Unauthorized" |
| `api` | api-server operations | ✅ Useful |
| `controllerManager` | Controller loop activity | Situational |
| `scheduler` | Why pods landed where | Situational |

> 💰 **`audit` is chatty and CloudWatch Logs is billed per GB ingested (~$0.50/GB).** A busy cluster can produce several GB a day. Two mitigations: set retention (we use 30 days), and consider exporting to S3 with a lifecycle policy for long-term storage.

> ⚠️ **Create the log group yourself.** If you let EKS create `/aws/eks/<name>/cluster`, retention defaults to **Never Expire**, and you pay storage forever. Our Terraform creates it explicitly with 30-day retention and makes the cluster depend on it.

---

## 📖 Lesson 3.7 — The OIDC provider

Every EKS cluster is also an **OpenID Connect identity provider**. It can issue signed JWT tokens that prove "this token belongs to ServiceAccount `foo` in namespace `bar`."

Registering it with IAM lets an IAM role trust those tokens — that is **IRSA (IAM Roles for Service Accounts)**.

```hcl
data "tls_certificate" "oidc" {
  url = aws_eks_cluster.this.identity[0].oidc[0].issuer
}

resource "aws_iam_openid_connect_provider" "this" {
  url             = aws_eks_cluster.this.identity[0].oidc[0].issuer
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = [data.tls_certificate.oidc.certificates[0].sha1_fingerprint]
}
```

- `identity[0].oidc[0].issuer` — the attribute is a list of lists in the API, so you index into it twice.
- `thumbprint_list` — the SHA-1 fingerprint of the CA that signed the issuer's TLS certificate. It proves you are trusting the *right* endpoint. The `tls` provider fetches it for you rather than you pasting a magic hex string.

> **Do you still need this?** EKS **Pod Identity** (2023) is simpler and does not need OIDC. But *many* Helm charts still generate IRSA annotations, so create the provider anyway — it costs nothing. See Phase 5 for the full comparison.

---

## 🔧 Build it — Terraform

```bash
cd terraform
terraform init                  # download providers
terraform plan -out=tfplan      # READ THIS
terraform apply tfplan
```

**Always read the plan.** Look for:
- `+ create` — new, expected
- `~ update in-place` — fine
- `-/+ destroy and then create replacement` — 🚨 **stop and understand why.** On a cluster or node group this means downtime.

---

## 🔧 Build it — AWS CLI

```bash
aws eks create-cluster \
  --name "$CLUSTER_NAME" \
  --kubernetes-version "$K8S_VERSION" \
  --role-arn "$CLUSTER_ROLE_ARN" \
  --resources-vpc-config "subnetIds=${PRIV_1},${PRIV_2},${PUB_1},${PUB_2},endpointPublicAccess=true,endpointPrivateAccess=true" \
  --access-config "authenticationMode=API,bootstrapClusterCreatorAdminPermissions=true" \
  --logging '{"clusterLogging":[{"types":["api","audit","authenticator"],"enabled":true}]}'

aws eks wait cluster-active --name "$CLUSTER_NAME"
```

Note the **shorthand syntax** on `--resources-vpc-config`: `key=value,key=value` with **no spaces**. A space breaks it with a confusing parse error. The `--logging` flag needs real JSON instead — the AWS CLI is inconsistent about this, and there is no rule; check `aws eks create-cluster help`.

Then connect:

```bash
aws eks update-kubeconfig --region us-east-1 --name learn-eks-dev
```

This writes to `~/.kube/config`. What it writes is interesting — it does **not** store a password:

```yaml
users:
- name: arn:aws:eks:us-east-1:111122223333:cluster/learn-eks-dev
  user:
    exec:
      apiVersion: client.authentication.k8s.io/v1beta1
      command: aws
      args: ["--region","us-east-1","eks","get-token","--cluster-name","learn-eks-dev"]
```

Every time you run `kubectl`, it shells out to `aws eks get-token`, which signs a request with your current AWS credentials and returns a **15-minute** token. This is why your access follows your AWS identity automatically, and why an expired SSO session shows up as a Kubernetes error.

---

## ✅ Verify

```bash
# 1. Cluster is ACTIVE
aws eks describe-cluster --name "$CLUSTER_NAME" \
  --query 'cluster.{Status:status,Version:version,Endpoint:endpoint,Auth:accessConfig.authenticationMode}' \
  --output table

# 2. kubectl can reach it
kubectl cluster-info
kubectl version -o json | jq '{client:.clientVersion.gitVersion, server:.serverVersion.gitVersion}'

# 3. Core API objects exist (proves auth works end to end)
kubectl get namespaces
kubectl get svc kubernetes    # the built-in api-server service, always present

# 4. You are an admin
kubectl auth can-i '*' '*' --all-namespaces    # should print: yes

# 5. Endpoint access is what you intended
aws eks describe-cluster --name "$CLUSTER_NAME" \
  --query 'cluster.resourcesVpcConfig.{Public:endpointPublicAccess,Private:endpointPrivateAccess,CIDRs:publicAccessCidrs}'

# 6. OIDC provider registered
aws iam list-open-id-connect-providers
```

**Expected:** `status: ACTIVE`, `kubectl get ns` lists `default kube-node-lease kube-public kube-system`, `can-i` says `yes`.

**`kubectl get nodes` returning nothing is CORRECT here.** There are no nodes yet — that is Phase 4.

---

## ⚠️ Gotchas

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | `You must be logged in to the server (Unauthorized)` | Your IAM identity is not the cluster creator | Add an Access Entry (Phase 5), or assume the creating role |
| 2 | `error: exec plugin ... credentials expired` | SSO session lapsed | `aws sso login` |
| 3 | Cluster creation fails, `subnets must be in at least two AZs` | Both subnets in one AZ | Fix the subnets |
| 4 | Creation fails on the role | IAM propagation delay | Wait 15s, re-run |
| 5 | `kubectl` times out from your laptop | Public access off, or your IP not in the CIDR list | Update `publicAccessCidrs` |
| 6 | Weird `unknown field` errors from `kubectl` | Client more than 1 minor version from server | Match versions (EKS supports ±1) |
| 7 | Surprise CloudWatch bill | `audit` logging with infinite retention | Set retention; create the log group yourself |
| 8 | Every Secret unreadable, cluster useless | KMS key deleted | **Unrecoverable.** Never delete the key. |
| 9 | `terraform apply` says the cluster must be replaced | You changed `encryption_config`, the name, or the role | Almost always a mistake — check before applying |
| 10 | CI can deploy but no human can | Bootstrap admin is the CI role | Add human roles to `admin_principal_arns` |

---

## ⭐ Best practices

| Practice | Lab | Production |
|---|---|---|
| Public endpoint | `0.0.0.0/0` | **Your VPN/office CIDR only**, or private-only |
| Auth mode | `API` | `API` |
| Bootstrap admin | true | true, **plus** a break-glass role in Access Entries |
| Secrets encryption | on | on, with a **customer-managed** KMS key and a strict key policy |
| Logging | api/audit/authenticator | all five, exported to S3, with retention |
| Version | latest | **one minor behind latest**, upgraded quarterly |
| Deletion protection | — | Wrap in `lifecycle { prevent_destroy = true }` |

### Upgrading Kubernetes versions

EKS supports each minor version for **14 months of standard support**, then extended support (which costs **6× more** — $0.60/hr). Never let a cluster fall into extended support by accident.

The upgrade order is fixed:

1. Read the release notes for **removed APIs** (`kubectl` plugins like `pluto` or `kubent` find manifests using them)
2. Upgrade the **control plane** (`aws eks update-cluster-version`) — ~25 min, zero downtime
3. Upgrade the **add-ons** to versions matching the new minor
4. Upgrade the **node groups** — rolling, respects PodDisruptionBudgets
5. Verify

**One minor version at a time.** 1.31 → 1.33 is not allowed; you go 1.31 → 1.32 → 1.33.

> ⚠️ **PodDisruptionBudgets can block a node group upgrade forever.** If a PDB says `minAvailable: 1` and you only run 1 replica, the node can never drain. EKS will retry for hours and then fail. Check your PDBs before upgrading.

---

## 📝 Quiz — Phase 3

1. What exactly are you paying $0.10/hour for?
2. Why does EKS create network interfaces inside *your* subnets?
3. Trust policy vs. permissions policy — what does each one answer?
4. Why is `authentication_mode = "API"` safer than the old `aws-auth` ConfigMap?
5. You built the cluster from a GitHub Actions role. You run `kubectl get pods` from your laptop and get `Unauthorized`. Why, and what are two fixes?
6. Your kubeconfig contains no password. How does `kubectl` authenticate?
7. What happens if you delete the KMS key used for secrets encryption?
8. Restricting `publicAccessCidrs` to your office IP — does that break pods running in the cluster? Explain.
9. You are on 1.30 and want 1.33. What is the upgrade path and what must you check first?
10. Why does the Terraform create the CloudWatch log group instead of letting EKS do it?

**Answers:** `11-quiz-answers.md`

---

**Next:** [`04-nodegroups.md`](04-nodegroups.md) — worker nodes.
