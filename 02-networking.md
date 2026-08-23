# Phase 2 — Networking (VPC, Subnets, NAT, Routes)

> **Time:** ~5 minutes of typing, ~4 minutes of waiting.
> **Cost started here:** the NAT Gateway (~$0.045/hr + data).

Get this phase wrong and *everything* after it breaks in confusing ways. Get it right and the rest is easy.

---

## 📖 Lesson 2.1 — What a VPC is

A **VPC (Virtual Private Cloud)** is your own private network inside AWS. Nobody else's machines are on it.

**School analogy:** the VPC is the school building. Subnets are floors. Route tables are the "EXIT →" signs. The Internet Gateway is the front door. The NAT Gateway is a one-way delivery hatch: staff can send mail out, but nobody outside can walk in.

### IP addresses and CIDR blocks

An IP address is a machine's phone number: `10.0.5.23`.

A **CIDR block** is a *range* of them, written `10.0.0.0/16`. The `/16` means "the first 16 bits are locked, the rest are free to vary."

| CIDR | Locked | Free addresses | Meaning |
|---|---|---|---|
| `10.0.0.0/16` | `10.0` | 65,536 | Everything from 10.0.0.0 to 10.0.255.255 |
| `10.0.1.0/24` | `10.0.1` | 256 | 10.0.1.0 to 10.0.1.255 |
| `10.0.1.0/28` | `10.0.1.0-15` | 16 | A tiny slice |

**Smaller number = bigger range.** `/16` is huge, `/28` is tiny.

> ⚠️ **AWS steals 5 addresses from every subnet** (network address, VPC router, DNS, future use, broadcast). A `/24` gives you 251 usable, not 256.

### Sizing rule for EKS

With the AWS VPC CNI, **every pod gets a real VPC IP address.** Not a fake internal one — a real one, out of your subnet. This is unusual and it is the #1 cause of "we ran out of IPs" outages.

Rough math: `pods you will ever run × 1.3` (for rolling updates) + `nodes`.

| Cluster size | Recommended private subnet |
|---|---|
| Lab, <100 pods | `/24` each (251 IPs) |
| Small prod, <1,000 pods | `/20` each (4,091 IPs) |
| Real prod | `/18` or bigger, and plan a second CIDR |

We use `/24` here because it is a lab. **In production start with `/20` minimum.** Growing a subnet later is impossible; you must add a whole new one.

---

## 📖 Lesson 2.2 — Public vs. private subnets

The *only* difference is what their route table says.

```
PUBLIC SUBNET                        PRIVATE SUBNET
route: 0.0.0.0/0 → Internet Gateway  route: 0.0.0.0/0 → NAT Gateway
Can be reached FROM the internet.    Cannot be reached from the internet.
Can reach the internet.              CAN reach the internet (outbound only).
```

**What goes where:**

| Lives in public | Lives in private |
|---|---|
| Internet-facing load balancers | **Worker nodes** |
| NAT Gateways | **Every pod** |
| Bastion hosts (if you must) | Databases |

> ⭐ **Best practice:** worker nodes go in private subnets, always. A node has no reason to be reachable from the internet. This one decision removes an entire class of attack.

### Why you still need public subnets

Even with everything private, you need public subnets so AWS can place **internet-facing load balancers** there. An ALB needs a foot in a public subnet in each AZ; it then forwards to your private pods.

---

## 📖 Lesson 2.3 — Availability Zones

An **Availability Zone (AZ)** is a separate physical data centre. `us-east-1a` and `us-east-1b` are miles apart with independent power.

**EKS requires subnets in at least 2 AZs.** If your whole cluster is in one AZ and that AZ has a bad day, you are entirely down.

> ⚠️ **AZ names are shuffled per AWS account.** Your `us-east-1a` may be a different physical building from a colleague's `us-east-1a`. This is deliberate, to spread load. If you ever need the real one, use the AZ *ID* (`use1-az4`) from `aws ec2 describe-availability-zones --query 'AvailabilityZones[].[ZoneName,ZoneId]'`.

---

## 📖 Lesson 2.4 — NAT Gateways, and why they cost so much

Your private pods still need to reach the internet: pulling container images, calling APIs, downloading OS patches.

A **NAT Gateway** does address translation. Outgoing packets get rewritten to look like they came from the NAT's public IP. Replies come back and get rewritten again. Nothing on the internet can *start* a conversation inward.

**The costs:**
- ~$0.045 per hour just for existing (~$33/month)
- ~$0.045 **per gigabyte processed**

That per-GB charge is the killer. A cluster pulling 500 GB of images a month adds $22 on top. Multiply by 3 AZs and it is real money.

### The trade-off you must make

| Setup | Monthly cost | If one AZ dies |
|---|---|---|
| **1 NAT for all AZs** | ~$33 | ⚠️ Pods in **all** AZs lose internet |
| **1 NAT per AZ** | ~$99 for 3 | ✅ Only that AZ is affected |

We default to one NAT (`single_nat_gateway = true`) to keep the lab cheap. **Flip it to `false` for production.**

### How to cut the bill (do these in production)

1. **S3 Gateway endpoint — FREE, always enable.** Huge win, since container image *layers* are stored in S3.
2. **ECR Interface endpoints** (`ecr.api`, `ecr.dkr`) — $0.01/hr each but cheaper than NAT per-GB once you pull a lot.
3. **CloudWatch Logs endpoint** — log shipping stops going through NAT.

Our Terraform enables the free S3 one automatically.

---

## 📖 Lesson 2.5 — The subnet tags EKS needs

⚠️ **This is the #1 silent failure in the whole course.**

The AWS Load Balancer Controller has to figure out which subnets to put a load balancer in. It does this by looking for **tags**. No tags, no discovery — and the error is buried in a controller log you would never think to read.

| Tag | Value | Put it on | Meaning |
|---|---|---|---|
| `kubernetes.io/role/elb` | `1` | Public subnets | "Internet-facing LBs go here" |
| `kubernetes.io/role/internal-elb` | `1` | Private subnets | "Internal LBs go here" |
| `kubernetes.io/cluster/<name>` | `shared` or `owned` | All subnets | Legacy; still needed by some older tooling |

> **Symptom if you forget:** you create an Ingress, it sits there with no address forever, and `kubectl describe ingress` says something like *"couldn't auto-discover subnets: unable to resolve at least one subnet."* Two hours of your life, gone.

---

## 🔧 Build it — Terraform, line by line

File: `terraform/02-vpc.tf`

### The VPC itself

```hcl
resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags = { Name = "${local.cluster_name}-vpc" }
}
```

| Line | What it does |
|---|---|
| `resource "aws_vpc" "this"` | `aws_vpc` is the **type**, `this` is the **local nickname**. Refer to it later as `aws_vpc.this.id`. |
| `cidr_block = var.vpc_cidr` | The big range, `10.0.0.0/16`. |
| `enable_dns_support = true` | Turns on the VPC's built-in DNS resolver at `10.0.0.2`. |
| `enable_dns_hostnames = true` | Instances get DNS names. |
| `tags` | `${...}` inserts a value into a string. |

> ⚠️ **Both DNS flags are mandatory for EKS.** With them off, CoreDNS starts but resolves nothing, and every pod fails with `Temporary failure in name resolution`. It looks like a Kubernetes bug. It is not.

### Subnets with a loop

```hcl
resource "aws_subnet" "public" {
  for_each = { for idx, az in local.azs : az => idx }

  vpc_id            = aws_vpc.this.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, each.value)
  availability_zone = each.key
  map_public_ip_on_launch = true

  tags = {
    Name                     = "${local.cluster_name}-public-${each.key}"
    "kubernetes.io/role/elb" = "1"
  }
}
```

**`for_each` explained.** `local.azs` is `["us-east-1a", "us-east-1b"]`. The comprehension `{ for idx, az in local.azs : az => idx }` turns it into a map:

```
{ "us-east-1a" = 0, "us-east-1b" = 1 }
```

Terraform then runs this block once per entry. Inside, `each.key` is the AZ name and `each.value` is the number.

> ⭐ **Why `for_each` and not `count`?** With `count`, subnets are tracked as `[0]`, `[1]`, `[2]`. Delete the middle AZ and Terraform renumbers everything — it will **destroy and recreate** subnets that did not change. With `for_each` they are keyed by AZ name, so removing one only touches that one. Use `for_each` whenever the list can change.

**`cidrsubnet` explained.** `cidrsubnet(prefix, newbits, netnum)` carves a smaller block out of a bigger one.

```
cidrsubnet("10.0.0.0/16", 8, 0)  →  10.0.0.0/24
cidrsubnet("10.0.0.0/16", 8, 1)  →  10.0.1.0/24
cidrsubnet("10.0.0.0/16", 8, 10) →  10.0.10.0/24
```

`newbits = 8` means "add 8 bits to the /16" → /24. `netnum` picks which /24. Private subnets use `each.value + 10` so they land at `.10` and `.11`, safely away from public ones.

**`map_public_ip_on_launch = true`** — anything launched here gets a public IP automatically. Required, because the NAT Gateway itself needs one.

### The NAT Gateway

```hcl
resource "aws_eip" "nat" {
  for_each = var.single_nat_gateway ? toset([local.azs[0]]) : toset(local.azs)
  domain   = "vpc"
}
```

`condition ? a : b` is a **ternary** — "if condition, use a, else use b." If `single_nat_gateway` is true, make a set with only the first AZ (one EIP). Otherwise, one per AZ.

```hcl
resource "aws_nat_gateway" "this" {
  for_each      = var.single_nat_gateway ? toset([local.azs[0]]) : toset(local.azs)
  allocation_id = aws_eip.nat[each.key].id
  subnet_id     = aws_subnet.public[each.key].id
  depends_on    = [aws_internet_gateway.this]
}
```

> ⚠️ **`subnet_id` must be a PUBLIC subnet.** People put it in the private one because "it serves private subnets." Then nothing works and the error is unhelpful. The NAT needs a route to the IGW to do its job.

`depends_on` forces ordering. Terraform normally figures ordering out from references, but here there is no direct reference — the NAT just needs the IGW to be attached first.

### Route tables

```hcl
resource "aws_route_table" "private" {
  for_each = toset(local.azs)
  vpc_id   = aws_vpc.this.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = var.single_nat_gateway ? aws_nat_gateway.this[local.azs[0]].id : aws_nat_gateway.this[each.key].id
  }
}
```

`0.0.0.0/0` means **"anywhere I do not have a more specific rule for."** Traffic inside the VPC is handled by an automatic `local` route that always wins because it is more specific. This line only catches traffic leaving.

One route table per AZ, even with a shared NAT — that way flipping to multi-NAT later needs no restructuring.

### The free S3 endpoint

```hcl
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [for rt in aws_route_table.private : rt.id]
}
```

A **Gateway** endpoint works by injecting routes for all of S3's IP ranges into your route tables, pointing at AWS's internal network. It is free and there is no reason not to use it. (**Interface** endpoints are the other type — they create an ENI in your subnet, and they cost money.)

`[for rt in aws_route_table.private : rt.id]` is a **list comprehension**: "give me the `.id` of every private route table."

---

## 🔧 Build it — AWS CLI

File: `scripts/02-network.sh`

```bash
VPC_ID=$(aws ec2 create-vpc \
  --cidr-block "$VPC_CIDR" \
  --tag-specifications "ResourceType=vpc,Tags=[{Key=Name,Value=${CLUSTER_NAME}-vpc}]" \
  --query 'Vpc.VpcId' --output text)
```

| Part | Meaning |
|---|---|
| `$( ... )` | Run the command, capture its output into the variable |
| `--tag-specifications` | Tag at creation time. Tagging afterwards leaves a window where the resource is untagged and your cost tooling misses it. |
| `--query 'Vpc.VpcId'` | **JMESPath** — dig into the JSON reply and pull out just this field |
| `--output text` | Plain string instead of `"vpc-abc"` with quotes |

```bash
aws ec2 modify-vpc-attribute --vpc-id "$VPC_ID" --enable-dns-hostnames '{"Value":true}'
```

Two separate calls, because the API only accepts one attribute at a time. The odd `'{"Value":true}'` shape is required by this specific API.

```bash
mapfile -t AZS < <(aws ec2 describe-availability-zones ... )
```

- `mapfile -t AZS` reads lines into a bash array named `AZS`, stripping newlines
- `< <(command)` is **process substitution** — it feeds a command's output in as if it were a file. (Using a plain pipe here would put `mapfile` in a subshell, and the array would vanish.)

```bash
aws ec2 wait nat-gateway-available --nat-gateway-ids "$NAT_ID"
```

`aws ... wait` polls until the resource reaches a state, then returns. Far better than `sleep 120` — it is both faster when things go well and correct when they are slow.

**The `save` helper** writes `export KEY="value"` into `~/.eks-lab-state.env`, so the next script can pick up where this one left off. This is a hand-rolled, single-file version of what Terraform's state file does for you — which is a nice illustration of *why* Terraform exists.

---

## ✅ Verify

```bash
# 1. VPC exists and DNS is on (both must say True)
aws ec2 describe-vpcs --vpc-ids "$VPC_ID" \
  --query 'Vpcs[0].{CIDR:CidrBlock,State:State}' --output table
aws ec2 describe-vpc-attribute --vpc-id "$VPC_ID" --attribute enableDnsHostnames
aws ec2 describe-vpc-attribute --vpc-id "$VPC_ID" --attribute enableDnsSupport

# 2. Four subnets across two AZs
aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC_ID" \
  --query 'Subnets[].{ID:SubnetId,AZ:AvailabilityZone,CIDR:CidrBlock,Public:MapPublicIpOnLaunch}' \
  --output table

# 3. THE TAG CHECK — this is the one people skip
aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC_ID" \
  --query 'Subnets[].{ID:SubnetId,Tags:Tags[?starts_with(Key,`kubernetes.io`)]}' --output json

# 4. Private route table points at the NAT (not the IGW!)
aws ec2 describe-route-tables --route-table-ids "$RT_PRIVATE" \
  --query 'RouteTables[0].Routes[]' --output table

# 5. NAT is available and has a public IP
aws ec2 describe-nat-gateways --nat-gateway-ids "$NAT_ID" \
  --query 'NatGateways[0].{State:State,IP:NatGatewayAddresses[0].PublicIp}' --output table
```

**Pass criteria:**
- ✅ Both DNS attributes `true`
- ✅ 4 subnets, 2 AZs, public ones show `Public: True`
- ✅ Public subnets tagged `kubernetes.io/role/elb`, private tagged `kubernetes.io/role/internal-elb`
- ✅ Private route table has `0.0.0.0/0 → nat-xxxxx`
- ✅ NAT `State: available`

---

## ⚠️ Gotchas

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | Pods stuck `ContainerCreating`, `failed to assign an IP address` | Subnet out of IPs | Bigger subnets, or turn on prefix delegation (Phase 6) |
| 2 | Ingress never gets an address | Missing subnet tags | Add `kubernetes.io/role/elb` |
| 3 | Everything resolves to nothing | DNS attributes off | `modify-vpc-attribute` |
| 4 | NAT built but no internet | NAT in a private subnet | Recreate in a public one |
| 5 | `terraform destroy` hangs on the VPC | LoadBalancer Services left an ENI behind | `kubectl delete svc --all` **first**, wait 2 min |
| 6 | `AddressLimitExceeded` | Default 5 EIPs per region | Release unused, or raise the quota |
| 7 | Cannot create the VPC at all | Default 5 VPCs per region | Delete an old one |
| 8 | Two clusters cannot talk / VPC peering rejected | Overlapping CIDRs | Plan a non-overlapping IP scheme *before* you build |
| 9 | Massive unexplained NAT bill | Image pulls and log shipping through NAT | Add S3 + ECR + Logs endpoints |
| 10 | Nodes in AZ-c never get created | You made subnets in only 2 AZs but told the node group 3 | Match them |

---

## ⭐ Best practices

| Practice | Lab | Production |
|---|---|---|
| AZs | 2 | **3** |
| Private subnet size | /24 | **/20 or bigger** |
| NAT Gateways | 1 shared | **1 per AZ** |
| VPC endpoints | S3 only | S3 + ECR ×2 + Logs + STS |
| VPC Flow Logs | off | **on**, to S3, 30-day retention |
| CIDR planning | ad hoc | **Central IPAM.** Never overlap with on-prem or other VPCs |
| Secondary CIDR for pods | no | Consider `100.64.0.0/16` (carrier-grade NAT space) so pods do not eat routable IPs |

**The secondary-CIDR trick:** because the VPC CNI gives every pod a real IP, big clusters exhaust routable space fast. You can attach `100.64.0.0/16` as a second CIDR and put pod ENIs there via custom networking, keeping your real address space for nodes and load balancers.

---

## 📝 Quiz — Phase 2

1. How many *usable* IPs does a `/24` subnet give you in AWS, and why is it not 256?
2. What is the one and only technical difference between a public and a private subnet?
3. Which subnet must a NAT Gateway be created in, and why?
4. Both DNS attributes on the VPC must be `true`. What breaks if `enableDnsHostnames` is false?
5. You created an Ingress and it has had no address for 20 minutes. What is your first guess?
6. Explain the trade-off between `single_nat_gateway = true` and `false` in both money and risk.
7. Why does the Terraform use `for_each` instead of `count` for subnets? Give a concrete failure `count` would cause.
8. `cidrsubnet("10.0.0.0/16", 8, 10)` — what does it return?
9. Which VPC endpoint is free, and why does it save real money on an EKS cluster?
10. `terraform destroy` is stuck deleting the VPC with `DependencyViolation`. What did you forget?

**Answers:** `11-quiz-answers.md`

---

**Next:** [`03-cluster.md`](03-cluster.md) — the control plane.
