The restart isn't required — the IAM change is the actual fix. `aws-node` is in `CrashLoopBackOff`, so kubelet retries it on its own within a couple of minutes and it picks up the new permissions then. The restart just skips the backoff wait.

So if only the second command failed, **check whether it's already recovering:**

```bash
kubectl -n kube-system get pods -l k8s-app=aws-node
```

If that also comes back empty or errors, here's what to check, in order:

```bash
# 1. Is kubectl pointed at the cluster at all?
kubectl config current-context
kubectl get nodes

# 2. What is the DaemonSet actually called?
kubectl -n kube-system get daemonsets

# 3. Find the pods by name instead of label
kubectl -n kube-system get pods | grep aws-node
```

**Most likely explanations:**

- **`aws-node: command not found`** — a shell error, not a Kubernetes one. The `aws iam attach-role-policy` command spans two lines with a trailing `\`; if the backslash was lost in copy-paste, the second line ran as its own command. Run it as a single line:

```bash
aws iam attach-role-policy --role-name learn-eks-dev-node-role --policy-arn arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy
```

- **`daemonsets.apps "aws-node" not found`** — kubectl is pointed at a different cluster, or not configured. Re-point it:

```bash
aws eks update-kubeconfig --region us-east-1 --name learn-eks-dev
```

- **`rollout restart` unsupported** — on older kubectl, delete the pods instead; the DaemonSet recreates them:

```bash
kubectl -n kube-system delete pod -l k8s-app=aws-node
```

**To confirm the fix landed regardless of kubectl:**

```bash
aws iam list-attached-role-policies --role-name learn-eks-dev-node-role --query 'AttachedPolicies[].PolicyName' --output text
```

You want `AmazonEKS_CNI_Policy` in that output. Once it's there, wait about two minutes and `kubectl get nodes` should show `Ready`.

If you paste the exact error text you got, I can be more specific — "no aws-node command" could be any of the above.