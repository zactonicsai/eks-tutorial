#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 02-network.sh -- PHASE 2 the AWS CLI way: VPC, subnets, IGW, NAT, routes
# Safe to re-run: every step checks whether the thing already exists.
# ---------------------------------------------------------------------------
source "$(dirname "$0")/00-env.sh"

# ---------- pick two AZs ----------
mapfile -t AZS < <(aws ec2 describe-availability-zones \
  --region "$AWS_REGION" \
  --filters Name=opt-in-status,Values=opt-in-not-required \
  --query 'AvailabilityZones[].ZoneName' --output text | tr '\t' '\n' | head -2)
log "Using AZs: ${AZS[*]}"

# ---------- VPC ----------
if [ -z "${VPC_ID:-}" ]; then
  VPC_ID=$(aws ec2 create-vpc \
    --region "$AWS_REGION" \
    --cidr-block "$VPC_CIDR" \
    --tag-specifications "ResourceType=vpc,Tags=[{Key=Name,Value=${CLUSTER_NAME}-vpc}]" \
    --query 'Vpc.VpcId' --output text)
  save VPC_ID "$VPC_ID"

  # EKS REQUIRES both of these. Without them CoreDNS never resolves anything.
  aws ec2 modify-vpc-attribute --region "$AWS_REGION" --vpc-id "$VPC_ID" --enable-dns-support   '{"Value":true}'
  aws ec2 modify-vpc-attribute --region "$AWS_REGION" --vpc-id "$VPC_ID" --enable-dns-hostnames '{"Value":true}'
fi
ok "VPC: $VPC_ID"

# ---------- Internet Gateway ----------
if [ -z "${IGW_ID:-}" ]; then
  IGW_ID=$(aws ec2 create-internet-gateway --region "$AWS_REGION" \
    --tag-specifications "ResourceType=internet-gateway,Tags=[{Key=Name,Value=${CLUSTER_NAME}-igw}]" \
    --query 'InternetGateway.InternetGatewayId' --output text)
  aws ec2 attach-internet-gateway --region "$AWS_REGION" --internet-gateway-id "$IGW_ID" --vpc-id "$VPC_ID"
  save IGW_ID "$IGW_ID"
fi
ok "IGW: $IGW_ID"

# ---------- helper to make a subnet ----------
make_subnet() {
  local name="$1" cidr="$2" az="$3" role_tag="$4"
  local sid
  sid=$(aws ec2 create-subnet \
    --region "$AWS_REGION" --vpc-id "$VPC_ID" \
    --cidr-block "$cidr" --availability-zone "$az" \
    --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=${name}},{Key=${role_tag},Value=1}]" \
    --query 'Subnet.SubnetId' --output text)
  echo "$sid"
}

if [ -z "${PUB_SUBNET_1:-}" ]; then
  save PUB_SUBNET_1 "$(make_subnet "${CLUSTER_NAME}-public-1" "10.0.0.0/24"  "${AZS[0]}" "kubernetes.io/role/elb")"
  save PUB_SUBNET_2 "$(make_subnet "${CLUSTER_NAME}-public-2" "10.0.1.0/24"  "${AZS[1]}" "kubernetes.io/role/elb")"
  save PRIV_SUBNET_1 "$(make_subnet "${CLUSTER_NAME}-private-1" "10.0.10.0/24" "${AZS[0]}" "kubernetes.io/role/internal-elb")"
  save PRIV_SUBNET_2 "$(make_subnet "${CLUSTER_NAME}-private-2" "10.0.11.0/24" "${AZS[1]}" "kubernetes.io/role/internal-elb")"

  # Public subnets must auto-assign public IPs or the NAT Gateway cannot work.
  for s in "$PUB_SUBNET_1" "$PUB_SUBNET_2"; do
    aws ec2 modify-subnet-attribute --region "$AWS_REGION" --subnet-id "$s" --map-public-ip-on-launch
  done
fi
ok "Subnets: $PUB_SUBNET_1 $PUB_SUBNET_2 (public)  $PRIV_SUBNET_1 $PRIV_SUBNET_2 (private)"

# ---------- NAT Gateway ----------
if [ -z "${NAT_ID:-}" ]; then
  EIP_ALLOC=$(aws ec2 allocate-address --region "$AWS_REGION" --domain vpc --query AllocationId --output text)
  save EIP_ALLOC "$EIP_ALLOC"

  NAT_ID=$(aws ec2 create-nat-gateway --region "$AWS_REGION" \
    --subnet-id "$PUB_SUBNET_1" --allocation-id "$EIP_ALLOC" \
    --tag-specifications "ResourceType=natgateway,Tags=[{Key=Name,Value=${CLUSTER_NAME}-nat}]" \
    --query 'NatGateway.NatGatewayId' --output text)
  save NAT_ID "$NAT_ID"

  log "Waiting for NAT Gateway (takes ~2 minutes)..."
  aws ec2 wait nat-gateway-available --region "$AWS_REGION" --nat-gateway-ids "$NAT_ID"
fi
ok "NAT: $NAT_ID"

# ---------- Route tables ----------
if [ -z "${RT_PUBLIC:-}" ]; then
  RT_PUBLIC=$(aws ec2 create-route-table --region "$AWS_REGION" --vpc-id "$VPC_ID" \
    --tag-specifications "ResourceType=route-table,Tags=[{Key=Name,Value=${CLUSTER_NAME}-rt-public}]" \
    --query 'RouteTable.RouteTableId' --output text)
  save RT_PUBLIC "$RT_PUBLIC"

  aws ec2 create-route --region "$AWS_REGION" --route-table-id "$RT_PUBLIC" \
    --destination-cidr-block 0.0.0.0/0 --gateway-id "$IGW_ID" >/dev/null

  aws ec2 associate-route-table --region "$AWS_REGION" --route-table-id "$RT_PUBLIC" --subnet-id "$PUB_SUBNET_1" >/dev/null
  aws ec2 associate-route-table --region "$AWS_REGION" --route-table-id "$RT_PUBLIC" --subnet-id "$PUB_SUBNET_2" >/dev/null
fi

if [ -z "${RT_PRIVATE:-}" ]; then
  RT_PRIVATE=$(aws ec2 create-route-table --region "$AWS_REGION" --vpc-id "$VPC_ID" \
    --tag-specifications "ResourceType=route-table,Tags=[{Key=Name,Value=${CLUSTER_NAME}-rt-private}]" \
    --query 'RouteTable.RouteTableId' --output text)
  save RT_PRIVATE "$RT_PRIVATE"

  aws ec2 create-route --region "$AWS_REGION" --route-table-id "$RT_PRIVATE" \
    --destination-cidr-block 0.0.0.0/0 --nat-gateway-id "$NAT_ID" >/dev/null

  aws ec2 associate-route-table --region "$AWS_REGION" --route-table-id "$RT_PRIVATE" --subnet-id "$PRIV_SUBNET_1" >/dev/null
  aws ec2 associate-route-table --region "$AWS_REGION" --route-table-id "$RT_PRIVATE" --subnet-id "$PRIV_SUBNET_2" >/dev/null

  # Free S3 gateway endpoint - saves real NAT money on image layers stored in S3.
  aws ec2 create-vpc-endpoint --region "$AWS_REGION" \
    --vpc-id "$VPC_ID" --vpc-endpoint-type Gateway \
    --service-name "com.amazonaws.${AWS_REGION}.s3" \
    --route-table-ids "$RT_PRIVATE" >/dev/null
fi
ok "Route tables done."

# ---------- VERIFY ----------
log "VERIFY: subnets and their tags"
aws ec2 describe-subnets --region "$AWS_REGION" \
  --filters "Name=vpc-id,Values=$VPC_ID" \
  --query 'Subnets[].{ID:SubnetId,AZ:AvailabilityZone,CIDR:CidrBlock,PublicIP:MapPublicIpOnLaunch}' \
  --output table
ok "PHASE 2 COMPLETE."
