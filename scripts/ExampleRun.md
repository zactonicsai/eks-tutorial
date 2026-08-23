# What Cost
```
[INFO]  What you have right now:
 SUMMARY BY SERVICE
══════════════════════════════════════════════════════════════════════════════

  EC2 instances                            $    121.47 / month
  EKS control plane                        $     73.00 / month
  NAT gateways                             $     32.85 / month
  EBS volumes                              $     13.60 / month
  VPC endpoints                            $      0.00 / month
  Elastic IPs (idle)                       $      0.00 / month
  CloudWatch Logs storage                  $      0.00 / month
  ----------------------------------------------------------------
  TOTAL (estimated)                        $    240.92 / month
                                           $      8.03 / day

```
-----

# ./scripts/02-networking

```
[INFO]  Using AZs: us-east-1a us-east-1b
[ OK ]  VPC: vpc-0f4e63172db72e61f
[ OK ]  IGW: igw-00853ede29fe8be3e
[ OK ]  Subnets: subnet-040999e1f97b345cf subnet-0a7747bc55eb0ecfe (public)  subnet-04daf96a4bae12244 subnet-012667d300d8608ad (private)
[INFO]  Waiting for NAT Gateway (takes ~2 minutes)...
[ OK ]  NAT: nat-0c5c626a4e7836b28
[ OK ]  Route tables done.
[INFO]  VERIFY: subnets and their tags
------------------------------------------------------------------------
|                            DescribeSubnets                           |
+------------+---------------+----------------------------+------------+
|     AZ     |     CIDR      |            ID              | PublicIP   |
+------------+---------------+----------------------------+------------+
|  us-east-1a|  10.0.10.0/24 |  subnet-04daf96a4bae12244  |  False     |
|  us-east-1b|  10.0.1.0/24  |  subnet-0a7747bc55eb0ecfe  |  True      |
|  us-east-1b|  10.0.11.0/24 |  subnet-012667d300d8608ad  |  False     |
|  us-east-1a|  10.0.0.0/24  |  subnet-040999e1f97b345cf  |  True      |
+------------+---------------+----------------------------+------------+
[ OK ]  PHASE 2 COMPLETE.
```

# Networking Config
```
[INFO]  Using AZs: us-east-1a us-east-1b
[ OK ]  VPC: vpc-0f4e63172db72e61f
[ OK ]  IGW: igw-00853ede29fe8be3e
[ OK ]  Subnets: subnet-040999e1f97b345cf subnet-0a7747bc55eb0ecfe (public)  subnet-04daf96a4bae12244 subnet-012667d300d8608ad (private)
[INFO]  Waiting for NAT Gateway (takes ~2 minutes)...
[ OK ]  NAT: nat-0c5c626a4e7836b28
[ OK ]  Route tables done.
[INFO]  VERIFY: subnets and their tags
------------------------------------------------------------------------
|                            DescribeSubnets                           |
+------------+---------------+----------------------------+------------+
|     AZ     |     CIDR      |            ID              | PublicIP   |
+------------+---------------+----------------------------+------------+
|  us-east-1a|  10.0.10.0/24 |  subnet-04daf96a4bae12244  |  False     |
|  us-east-1b|  10.0.1.0/24  |  subnet-0a7747bc55eb0ecfe  |  True      |
|  us-east-1b|  10.0.11.0/24 |  subnet-012667d300d8608ad  |  False     |
|  us-east-1a|  10.0.0.0/24  |  subnet-040999e1f97b345cf  |  True      |
+------------+---------------+----------------------------+------------+
[ OK ]  PHASE 2 COMPLETE.
bash-3.2$ ./scripts/03*
[INFO]  Waiting 10s for IAM to propagate (IAM is eventually consistent - this WILL bite you)...
[ OK ]  Cluster role: arn:aws:iam::406207085797:role/learn-eks-dev-cluster-role
[INFO]  Creating EKS cluster 'learn-eks-dev'. This takes 10-15 minutes. Go get a snack.
[INFO]  Waiting for the control plane to become ACTIVE...
[ OK ]  Cluster is ACTIVE.
[ OK ]  OIDC provider ready: https://oidc.eks.us-east-1.amazonaws.com/id/D3F6E969CE56B4445404B34A213392ED
Added new context arn:aws:eks:us-east-1:406207085797:cluster/learn-eks-dev to /Users/zach/.kube/config
[INFO]  VERIFY: can we talk to the API server?
Kubernetes control plane is running at https://D3F6E969CE56B4445404B34A213392ED.gr7.us-east-1.eks.amazonaws.com
CoreDNS is running at https://D3F6E969CE56B4445404B34A213392ED.gr7.us-east-1.eks.amazonaws.com/api/v1/namespaces/kube-system/services/kube-dns:dns/proxy

To further debug and diagnose cluster problems, use 'kubectl cluster-info dump'.
No resources found
[ OK ]  PHASE 3 COMPLETE.
```

# 04 - Node Set -

```
[ OK ]  Node role: arn:aws:iam::406207085797:role/learn-eks-dev-node-role
[INFO]  Waiting for nodes to join...
[INFO]  VERIFY: nodes should be Ready within ~60s
node/ip-10-0-10-106.ec2.internal condition met
node/ip-10-0-11-214.ec2.internal condition met
NAME                          STATUS   ROLES    AGE   VERSION                INTERNAL-IP   EXTERNAL-IP   OS-IMAGE                        KERNEL-VERSION                     CONTAINER-RUNTIME
ip-10-0-10-106.ec2.internal   Ready    <none>   32m   v1.33.13-eks-b3f9404   10.0.10.106   <none>        Amazon Linux 2023.12.20260817   6.12.100-125.179.amzn2023.x86_64   containerd://2.2.5+unknown
ip-10-0-11-214.ec2.internal   Ready    <none>   32m   v1.33.13-eks-b3f9404   10.0.11.214   <none>        Amazon Linux 2023.12.20260817   6.12.100-125.179.amzn2023.x86_64   containerd://2.2.5+unknown
[ OK ]  PHASE 4 COMPLETE.
```

# Fix Node Roles

```
 aws iam attach-role-policy \
  --role-name learn-eks-dev-node-role \
  --policy-arn arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy

kubectl -n kube-system rollout restart daemonset/aws-node
kubectl -n kube-system rollout status daemonset/aws-node --timeout=180s
```


# 05. Pod ID 

```
[INFO]  Installing eks-pod-identity-agent @ v1.4.0-eksbuild.1
[ OK ]  eks-pod-identity-agent active.
[INFO]  Installing aws-ebs-csi-driver @ v1.64.0-eksbuild.1
[ OK ]  aws-ebs-csi-driver active.
[INFO]  Installing metrics-server @ v0.8.1-eksbuild.15
[ OK ]  metrics-server active.
[INFO]  Patching kube-proxy metricsBindAddress (classic EKS gotcha)...
[WARN]  kube-proxy add-on not managed by EKS; patch the ConfigMap manually.
[INFO]  Creating gp3 StorageClass and making it the default...
storageclass.storage.k8s.io/gp3 created
storageclass.storage.k8s.io/gp2 patched
[INFO]  VERIFY: add-ons
------------------------------
|         ListAddons         |
+----------------------------+
||          addons          ||
|+--------------------------+|
||  aws-ebs-csi-driver      ||
||  eks-pod-identity-agent  ||
||  metrics-server          ||
|+--------------------------+|
[INFO]  VERIFY: storage classes (exactly one should say (default))
NAME            PROVISIONER             RECLAIMPOLICY   VOLUMEBINDINGMODE      ALLOWVOLUMEEXPANSION   AGE
gp2             kubernetes.io/aws-ebs   Delete          WaitForFirstConsumer   false                  76m
gp3 (default)   ebs.csi.aws.com         Delete          WaitForFirstConsumer   true                   1s
[INFO]  VERIFY: system pods
NAME                                  READY   STATUS    RESTARTS        AGE
aws-node-js6jg                        2/2     Running   1 (9m48s ago)   11m
aws-node-qllvm                        2/2     Running   1 (9m48s ago)   11m
coredns-5f8688c5d5-g5llw              1/1     Running   0               74m
coredns-5f8688c5d5-m26r9              1/1     Running   0               74m
ebs-csi-controller-85878fcc88-m4t6l   6/6     Running   0               81s
ebs-csi-controller-85878fcc88-nzb2m   6/6     Running   0               81s
ebs-csi-node-lr8lm                    3/3     Running   0               81s
ebs-csi-node-qqqvr                    3/3     Running   0               81s
eks-pod-identity-agent-26nb2          1/1     Running   0               117s
eks-pod-identity-agent-mg2nx          1/1     Running   0               117s
kube-proxy-4m72b                      1/1     Running   0               34m
kube-proxy-lmrnd                      1/1     Running   0               34m
metrics-server-67f4d99588-7mtll       1/1     Running   0               39s
metrics-server-67f4d99588-mk8t9       1/1     Running   0               39s
```

# 06 Node

```06*
[INFO]  eks-pod-identity-agent already installed, skipping.
[INFO]  aws-ebs-csi-driver already installed, skipping.
[INFO]  metrics-server already installed, skipping.
[INFO]  Patching kube-proxy metricsBindAddress (classic EKS gotcha)...
[WARN]  kube-proxy add-on not managed by EKS; patch the ConfigMap manually.
[INFO]  Creating gp3 StorageClass and making it the default...
storageclass.storage.k8s.io/gp3 unchanged
storageclass.storage.k8s.io/gp2 patched (no change)
[INFO]  VERIFY: add-ons
------------------------------
|         ListAddons         |
+----------------------------+
||          addons          ||
|+--------------------------+|
||  aws-ebs-csi-driver      ||
||  eks-pod-identity-agent  ||
||  metrics-server          ||
|+--------------------------+|
[INFO]  VERIFY: storage classes (exactly one should say (default))
NAME            PROVISIONER             RECLAIMPOLICY   VOLUMEBINDINGMODE      ALLOWVOLUMEEXPANSION   AGE
gp2             kubernetes.io/aws-ebs   Delete          WaitForFirstConsumer   false                  79m
gp3 (default)   ebs.csi.aws.com         Delete          WaitForFirstConsumer   true                   3m45s
[INFO]  VERIFY: system pods
NAME                                  READY   STATUS    RESTARTS      AGE
aws-node-js6jg                        2/2     Running   1 (13m ago)   15m
aws-node-qllvm                        2/2     Running   1 (13m ago)   15m
coredns-5f8688c5d5-g5llw              1/1     Running   0             78m
coredns-5f8688c5d5-m26r9              1/1     Running   0             78m
ebs-csi-controller-85878fcc88-m4t6l   6/6     Running   0             5m5s
ebs-csi-controller-85878fcc88-nzb2m   6/6     Running   0             5m5s
ebs-csi-node-lr8lm                    3/3     Running   0             5m5s
ebs-csi-node-qqqvr                    3/3     Running   0             5m5s
eks-pod-identity-agent-26nb2          1/1     Running   0             5m41s
eks-pod-identity-agent-mg2nx          1/1     Running   0             5m41s
kube-proxy-4m72b                      1/1     Running   0             38m
kube-proxy-lmrnd                      1/1     Running   0             38m
metrics-server-67f4d99588-7mtll       1/1     Running   0             4m23s
metrics-server-67f4d99588-mk8t9       1/1     Running   0             4m23s
[ OK ]  PHASE 6 COMPLETE.
```

# Phase 7 and 8 nodes grafana

```
07*
[INFO]  Adding the Helm repository...
"prometheus-community" has been added to your repositories
Hang tight while we grab the latest from your chart repositories...
...Successfully got an update from the "prometheus-community" chart repository
Update Complete. ⎈Happy Helming!⎈
namespace/monitoring created
secret/grafana-admin created
[ OK ]  Grafana password created. Retrieve it any time with:
    kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
[INFO]  Installing kube-prometheus-stack (10-15 minutes on first run)...
Flag --atomic has been deprecated, use --rollback-on-failure instead
Release "kube-prom-stack" does not exist. Installing it now.
NAME: kube-prom-stack
LAST DEPLOYED: Sun Aug 23 14:42:22 2026
NAMESPACE: monitoring
STATUS: deployed
REVISION: 1
DESCRIPTION: Install complete
TEST SUITE: None
NOTES:
kube-prometheus-stack has been installed. Check its status by running:
  kubectl --namespace monitoring get pods -l "release=kube-prom-stack"

Get Grafana 'admin' user password by running:

  kubectl --namespace monitoring get secrets kube-prom-stack-grafana -o jsonpath="{.data.admin-password}" | base64 -d ; echo

Access Grafana local instance:

  export POD_NAME=$(kubectl --namespace monitoring get pod -l "app.kubernetes.io/name=grafana,app.kubernetes.io/instance=kube-prom-stack" -oname)
  kubectl --namespace monitoring port-forward $POD_NAME 3000

Get your grafana admin user password by running:

  kubectl get secret --namespace monitoring -l app.kubernetes.io/component=admin-secret -o jsonpath="{.items[0].data.admin-password}" | base64 --decode ; echo


Visit https://github.com/prometheus-operator/kube-prometheus for instructions on how to create & configure Alertmanager and Prometheus instances using the Operator.
[INFO]  VERIFY: everything should be Running / 1-1 Ready
NAME                                                     READY   STATUS    RESTARTS   AGE
alertmanager-kube-prom-stack-kube-prome-alertmanager-0   2/2     Running   0          72s
kube-prom-stack-grafana-bffd5797c-58rrt                  3/3     Running   0          77s
kube-prom-stack-kube-prome-operator-55ff6b4c6f-8qzxw     1/1     Running   0          77s
kube-prom-stack-kube-state-metrics-6b58fcc9c6-lx89q      1/1     Running   0          77s
kube-prom-stack-prometheus-node-exporter-b7ddp           1/1     Running   0          77s
kube-prom-stack-prometheus-node-exporter-k5rnt           1/1     Running   0          77s
prometheus-kube-prom-stack-kube-prome-prometheus-0       2/2     Running   0          72s
NAME                                                                                                             STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   VOLUMEATTRIBUTESCLASS   AGE
alertmanager-kube-prom-stack-kube-prome-alertmanager-db-alertmanager-kube-prom-stack-kube-prome-alertmanager-0   Bound    pvc-362c30aa-de06-411c-81b3-b692ecd7c73b   10Gi       RWO            gp3            <unset>                 72s
kube-prom-stack-grafana                                                                                          Bound    pvc-96bdcf6e-6800-4c4a-af8c-a19c25cf3864   10Gi       RWO            gp3            <unset>                 77s
prometheus-kube-prom-stack-kube-prome-prometheus-db-prometheus-kube-prom-stack-kube-prome-prometheus-0           Bound    pvc-6cacd135-6e7f-42b6-b208-b556b84888b5   50Gi       RWO            gp3            <unset>                 72s
[INFO]  VERIFY: are the persistent volumes actually bound?
NAME                                                                                                             STATUS   SIZE   SC
alertmanager-kube-prom-stack-kube-prome-alertmanager-db-alertmanager-kube-prom-stack-kube-prome-alertmanager-0   Bound    10Gi   gp3
kube-prom-stack-grafana                                                                                          Bound    10Gi   gp3
prometheus-kube-prom-stack-kube-prome-prometheus-db-prometheus-kube-prom-stack-kube-prome-prometheus-0           Bound    50Gi   gp3
[INFO]  VERIFY: how many scrape targets are healthy?
   1 up	node-exporter	http://10.0.11.214:9100/metrics
   1 up	node-exporter	http://10.0.10.106:9100/metrics
   1 up	kubelet	https://10.0.11.214:10250/metrics/probes
   1 up	kubelet	https://10.0.11.214:10250/metrics/cadvisor
   1 up	kubelet	https://10.0.11.214:10250/metrics
   1 up	kubelet	https://10.0.10.106:10250/metrics/probes
   1 up	kubelet	https://10.0.10.106:10250/metrics/cadvisor
   1 up	kubelet	https://10.0.10.106:10250/metrics
   1 up	kube-state-metrics	http://10.0.10.85:8080/metrics
   1 up	kube-proxy	http://10.0.11.214:10249/metrics
   1 up	kube-proxy	http://10.0.10.106:10249/metrics
   1 up	kube-prom-stack-kube-prome-prometheus	http://10.0.11.112:9090/metrics
   1 up	kube-prom-stack-kube-prome-prometheus	http://10.0.11.112:8080/metrics
   1 up	kube-prom-stack-kube-prome-operator	https://10.0.10.228:10250/metrics
   1 up	kube-prom-stack-kube-prome-alertmanager	http://10.0.11.67:9093/metrics
   1 up	kube-prom-stack-kube-prome-alertmanager	http://10.0.11.67:8080/metrics
   1 up	kube-prom-stack-grafana	http://10.0.10.234:3000/metrics
   1 up	coredns	http://10.0.11.240:9153/metrics
   1 up	coredns	http://10.0.11.115:9153/metrics
   1 up	apiserver	https://10.0.1.210:443/metrics
   1 up	apiserver	https://10.0.0.16:443/metrics

--------------------------------------------------------------------
OPEN THE UIs (each command blocks; run in separate terminals)

  Grafana:
    kubectl -n monitoring port-forward svc/kube-prom-stack-grafana 3000:80
    -> http://localhost:3000   (user: admin)

  Prometheus:
    kubectl -n monitoring port-forward svc/kube-prom-stack-kube-prome-prometheus 9090:9090
    -> http://localhost:9090/targets

  Alertmanager:
    kubectl -n monitoring port-forward svc/kube-prom-stack-kube-prome-alertmanager 9093:9093
--------------------------------------------------------------------
[ OK ]  PHASES 7 & 8 COMPLETE.
```