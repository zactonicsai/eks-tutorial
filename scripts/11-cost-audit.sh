#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 11-cost-audit.sh -- WHAT IS STILL RUNNING, AND WHAT IS IT COSTING ME?
#
# Uses only `describe`/`list` calls. It creates nothing and deletes nothing,
# so it is always safe to run.
#
#   ./11-cost-audit.sh                 audit the current region
#   ./11-cost-audit.sh --all-regions   scan every enabled region (slower,
#                                      but this is how you find the $40/month
#                                      NAT Gateway you left in eu-west-1)
#   ./11-cost-audit.sh --orphans-only  just the things nothing is using
#
# ⚠️ Prices are PUBLIC ON-DEMAND LIST PRICES for us-east-1, hard-coded below.
#    They ignore Savings Plans, Reserved Instances, Spot discounts, free tier,
#    and per-GB data processing. Treat the total as "the order of magnitude I
#    am burning", not as an invoice. For real numbers use Cost Explorer:
#      aws ce get-cost-and-usage --time-period Start=2026-08-01,End=2026-08-31 \
#        --granularity MONTHLY --metrics UnblendedCost \
#        --group-by Type=DIMENSION,Key=SERVICE
# ---------------------------------------------------------------------------
set -uo pipefail          # deliberately NOT -e: one failed describe must not
                          # abort the whole audit

HOURS=730                 # average hours in a month

# ---------------------------------------------------------------- arguments
ALL_REGIONS=0
ORPHANS_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --all-regions)  ALL_REGIONS=1 ;;
    --orphans-only) ORPHANS_ONLY=1 ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

command -v jq >/dev/null || { echo "jq is required"; exit 1; }

# ---------------------------------------------------------------- colours
if [ -t 1 ]; then
  B=$'\033[1m'; DIM=$'\033[2m'; RED=$'\033[1;31m'; YEL=$'\033[1;33m'
  GRN=$'\033[1;32m'; CYN=$'\033[1;36m'; N=$'\033[0m'
else
  B=""; DIM=""; RED=""; YEL=""; GRN=""; CYN=""; N=""
fi

# ---------------------------------------------------------------- price table
# EC2 on-demand, USD per hour, us-east-1 Linux.
declare -A PRICE=(
  [t3.micro]=0.0104   [t3.small]=0.0208   [t3.medium]=0.0416
  [t3.large]=0.0832   [t3.xlarge]=0.1664  [t3.2xlarge]=0.3328
  [t3a.medium]=0.0376 [t3a.large]=0.0752
  [t2.medium]=0.0464  [t2.large]=0.0928
  [m5.large]=0.096    [m5.xlarge]=0.192   [m5.2xlarge]=0.384
  [m5.4xlarge]=0.768  [m5.8xlarge]=1.536
  [m6i.large]=0.096   [m6i.xlarge]=0.192  [m6i.2xlarge]=0.384
  [m6g.large]=0.077   [m6g.xlarge]=0.154  [m7g.large]=0.0816
  [c5.large]=0.085    [c5.xlarge]=0.17    [c5.2xlarge]=0.34
  [c6i.large]=0.085   [c6g.large]=0.068
  [r5.large]=0.126    [r5.xlarge]=0.252   [r6g.large]=0.1008
)
FALLBACK_HOURLY=0.10    # used for any instance type not in the table

# Flat service prices, USD per hour unless noted
P_EKS_STANDARD=0.10     # per cluster
P_EKS_EXTENDED=0.60     # per cluster, once the version leaves standard support
P_NAT=0.045
P_EIP_IDLE=0.005        # unattached Elastic IP
P_ALB=0.0225
P_NLB=0.0225
P_CLB=0.025
P_VPCE_IFACE=0.01       # per endpoint per AZ
P_GP3_GB_MONTH=0.08
P_GP2_GB_MONTH=0.10
P_IO1_GB_MONTH=0.125
P_SNAP_GB_MONTH=0.05
P_KMS_KEY_MONTH=1.00
P_LOGS_GB_MONTH=0.03    # storage only; ingest is ~$0.50/GB and not counted here

# ---------------------------------------------------------------- helpers
money() { awk -v a="${1:-0}" 'BEGIN{printf "%.2f", a}'; }
add()   { awk -v a="${1:-0}" -v b="${2:-0}" 'BEGIN{printf "%.6f", a+b}'; }
mul()   { awk -v a="${1:-0}" -v b="${2:-0}" 'BEGIN{printf "%.6f", a*b}'; }

GRAND=0
declare -a SUMMARY_LINES=()
declare -a ORPHANS=()

row() {  # row <resource> <detail> <monthly-usd>
  printf "  %-30s %-42s ${B}\$%9s${N}\n" "$1" "$2" "$(money "$3")"
}

section() { printf "\n${CYN}${B}%s${N}\n" "$1"; printf "${DIM}  %s${N}\n" "$(printf '%.0s-' {1..84})"; }

note_service() { SUMMARY_LINES+=("$1|$2"); }

orphan() { ORPHANS+=("$1"); }

price_for() {  # price_for <instance-type> <lifecycle>
  local t="$1" life="${2:-normal}" p="${PRICE[$1]:-$FALLBACK_HOURLY}"
  # Spot is typically 60-90% off. Assume 70% for the estimate.
  [ "$life" = "spot" ] && p=$(mul "$p" 0.30)
  echo "$p"
}

# ===========================================================================
audit_region() {
  local R="$1"
  local region_total=0

  printf "\n${B}══════════════════════════════════════════════════════════════════════════════${N}\n"
  printf "${B} REGION: %s${N}\n" "$R"
  printf "${B}══════════════════════════════════════════════════════════════════════════════${N}\n"

  # ------------------------------------------------------------- EKS clusters
  local svc_total=0
  local clusters
  clusters=$(aws eks list-clusters --region "$R" --query 'clusters[]' --output text 2>/dev/null)
  if [ -n "$clusters" ] && [ "$clusters" != "None" ]; then
    section "EKS CONTROL PLANES"
    for C in $clusters; do
      local info ver status
      info=$(aws eks describe-cluster --region "$R" --name "$C" \
             --query 'cluster.{v:version,s:status,c:createdAt}' --output json 2>/dev/null)
      ver=$(echo "$info" | jq -r '.v'); status=$(echo "$info" | jq -r '.s')
      local hourly=$P_EKS_STANDARD tag=""
      # Cheap heuristic: anything two or more minors behind is likely on
      # extended support, which is SIX TIMES the price.
      case "$ver" in
        1.2[0-9]|1.30|1.31) hourly=$P_EKS_EXTENDED; tag=" ${RED}[likely EXTENDED support - 6x price!]${N}" ;;
      esac
      local m; m=$(mul "$hourly" "$HOURS")
      row "$C" "v${ver}  ${status}${tag}" "$m"
      svc_total=$(add "$svc_total" "$m")
    done
    printf "  %-73s ${B}\$%9s${N}\n" "subtotal" "$(money "$svc_total")"
    region_total=$(add "$region_total" "$svc_total")
    note_service "EKS control plane" "$svc_total"
  fi

  # ------------------------------------------------------------- EC2 instances
  svc_total=0
  local inst
  inst=$(aws ec2 describe-instances --region "$R" \
    --filters Name=instance-state-name,Values=running,pending \
    --query 'Reservations[].Instances[].{t:InstanceType,l:InstanceLifecycle,n:Tags[?Key==`Name`]|[0].Value,e:Tags[?Key==`eks:cluster-name`]|[0].Value}' \
    --output json 2>/dev/null)
  if [ -n "$inst" ] && [ "$(echo "$inst" | jq 'length')" -gt 0 ]; then
    section "EC2 INSTANCES (worker nodes and anything else)"
    # group identical type+lifecycle pairs so 40 nodes are one line, not 40
    echo "$inst" | jq -r '.[] | "\(.t)|\(.l // "on-demand")|\(.e // .n // "-")"' \
      | sort | uniq -c | while read -r count key; do
          local t l owner p m
          t=${key%%|*}; local rest=${key#*|}; l=${rest%%|*}; owner=${rest#*|}
          p=$(price_for "$t" "$l")
          m=$(mul "$(mul "$p" "$HOURS")" "$count")
          local lifetag=""; [ "$l" = "spot" ] && lifetag=" ${GRN}(spot est.)${N}"
          row "${count}x ${t}" "${owner}${lifetag}" "$m"
          echo "$m" >> /tmp/.audit_ec2_$$
        done
    if [ -f /tmp/.audit_ec2_$$ ]; then
      svc_total=$(awk '{s+=$1} END{printf "%.6f", s}' /tmp/.audit_ec2_$$)
      rm -f /tmp/.audit_ec2_$$
    fi
    printf "  %-73s ${B}\$%9s${N}\n" "subtotal" "$(money "$svc_total")"
    region_total=$(add "$region_total" "$svc_total")
    note_service "EC2 instances" "$svc_total"
  fi

  # ------------------------------------------------------------- EBS volumes
  svc_total=0
  local vols
  vols=$(aws ec2 describe-volumes --region "$R" \
    --query 'Volumes[].{id:VolumeId,size:Size,type:VolumeType,state:State,att:Attachments[0].InstanceId}' \
    --output json 2>/dev/null)
  if [ -n "$vols" ] && [ "$(echo "$vols" | jq 'length')" -gt 0 ]; then
    section "EBS VOLUMES"
    local in_use_gb avail_gb
    while IFS='|' read -r id size type state att; do
      [ -z "$id" ] && continue
      local gbp=$P_GP3_GB_MONTH
      case "$type" in
        gp2) gbp=$P_GP2_GB_MONTH ;; io1|io2) gbp=$P_IO1_GB_MONTH ;;
      esac
      local m; m=$(mul "$size" "$gbp")
      if [ "$state" = "available" ]; then
        row "$id" "${size}GB ${type}  ${RED}ORPHANED - nothing attached${N}" "$m"
        orphan "EBS volume $id (${size}GB $type) in $R — \$$(money "$m")/mo for nothing"
      else
        row "$id" "${size}GB ${type}  attached to ${att:-?}" "$m"
      fi
      svc_total=$(add "$svc_total" "$m")
    done < <(echo "$vols" | jq -r '.[] | "\(.id)|\(.size)|\(.type)|\(.state)|\(.att // "")"')
    printf "  %-73s ${B}\$%9s${N}\n" "subtotal" "$(money "$svc_total")"
    region_total=$(add "$region_total" "$svc_total")
    note_service "EBS volumes" "$svc_total"
  fi

  # ------------------------------------------------------------- NAT gateways
  svc_total=0
  local nats
  nats=$(aws ec2 describe-nat-gateways --region "$R" \
    --filter Name=state,Values=available,pending \
    --query 'NatGateways[].{id:NatGatewayId,vpc:VpcId}' --output json 2>/dev/null)
  if [ -n "$nats" ] && [ "$(echo "$nats" | jq 'length')" -gt 0 ]; then
    section "NAT GATEWAYS  ${DIM}(plus ~\$0.045/GB processed - NOT counted below)${N}"
    while IFS='|' read -r id vpc; do
      [ -z "$id" ] && continue
      local m; m=$(mul "$P_NAT" "$HOURS")
      row "$id" "in $vpc  ${YEL}+ per-GB data charges${N}" "$m"
      svc_total=$(add "$svc_total" "$m")
    done < <(echo "$nats" | jq -r '.[] | "\(.id)|\(.vpc)"')
    printf "  %-73s ${B}\$%9s${N}\n" "subtotal" "$(money "$svc_total")"
    region_total=$(add "$region_total" "$svc_total")
    note_service "NAT gateways" "$svc_total"
  fi

  # ------------------------------------------------------------- Elastic IPs
  svc_total=0
  local eips
  eips=$(aws ec2 describe-addresses --region "$R" \
    --query 'Addresses[].{ip:PublicIp,alloc:AllocationId,assoc:AssociationId}' --output json 2>/dev/null)
  if [ -n "$eips" ] && [ "$(echo "$eips" | jq 'length')" -gt 0 ]; then
    section "ELASTIC IPs"
    while IFS='|' read -r ip alloc assoc; do
      [ -z "$ip" ] && continue
      if [ -z "$assoc" ] || [ "$assoc" = "null" ]; then
        local m; m=$(mul "$P_EIP_IDLE" "$HOURS")
        row "$ip" "${RED}UNATTACHED - billed for doing nothing${N}" "$m"
        orphan "Elastic IP $ip ($alloc) in $R — \$$(money "$m")/mo, release it"
        svc_total=$(add "$svc_total" "$m")
      else
        row "$ip" "attached  ${GRN}(free while in use)${N}" 0
      fi
    done < <(echo "$eips" | jq -r '.[] | "\(.ip)|\(.alloc)|\(.assoc // "")"')
    printf "  %-73s ${B}\$%9s${N}\n" "subtotal" "$(money "$svc_total")"
    region_total=$(add "$region_total" "$svc_total")
    note_service "Elastic IPs (idle)" "$svc_total"
  fi

  # ------------------------------------------------------------- Load balancers
  svc_total=0
  local lbs
  lbs=$(aws elbv2 describe-load-balancers --region "$R" \
    --query 'LoadBalancers[].{n:LoadBalancerName,t:Type,s:Scheme,a:LoadBalancerArn}' --output json 2>/dev/null)
  if [ -n "$lbs" ] && [ "$(echo "$lbs" | jq 'length')" -gt 0 ]; then
    section "LOAD BALANCERS  ${DIM}(plus LCU charges - NOT counted below)${N}"
    while IFS='|' read -r n t s arn; do
      [ -z "$n" ] && continue
      local hourly=$P_ALB; [ "$t" = "network" ] && hourly=$P_NLB
      local m; m=$(mul "$hourly" "$HOURS")
      # A load balancer with no healthy targets is usually a leftover.
      local tgcount
      tgcount=$(aws elbv2 describe-target-groups --region "$R" --load-balancer-arn "$arn" \
                --query 'length(TargetGroups)' --output text 2>/dev/null || echo 0)
      local tag=""
      [ "$tgcount" = "0" ] && { tag="  ${RED}no target groups - likely orphaned${N}";
        orphan "Load balancer $n ($t) in $R has no target groups — \$$(money "$m")/mo"; }
      row "$n" "${t}/${s}${tag}" "$m"
      svc_total=$(add "$svc_total" "$m")
    done < <(echo "$lbs" | jq -r '.[] | "\(.n)|\(.t)|\(.s)|\(.a)"')
    # classic ELBs live in a different API
    local clbs
    clbs=$(aws elb describe-load-balancers --region "$R" \
           --query 'LoadBalancerDescriptions[].LoadBalancerName' --output text 2>/dev/null)
    for c in $clbs; do
      [ "$c" = "None" ] && continue
      local m; m=$(mul "$P_CLB" "$HOURS")
      row "$c" "classic  ${YEL}(legacy - migrate to ALB/NLB)${N}" "$m"
      svc_total=$(add "$svc_total" "$m")
    done
    printf "  %-73s ${B}\$%9s${N}\n" "subtotal" "$(money "$svc_total")"
    region_total=$(add "$region_total" "$svc_total")
    note_service "Load balancers" "$svc_total"
  fi

  # ------------------------------------------------------------- VPC endpoints
  svc_total=0
  local vpces
  vpces=$(aws ec2 describe-vpc-endpoints --region "$R" \
    --query 'VpcEndpoints[].{id:VpcEndpointId,t:VpcEndpointType,s:ServiceName,n:length(SubnetIds)}' \
    --output json 2>/dev/null)
  if [ -n "$vpces" ] && [ "$(echo "$vpces" | jq 'length')" -gt 0 ]; then
    section "VPC ENDPOINTS"
    while IFS='|' read -r id t s n; do
      [ -z "$id" ] && continue
      if [ "$t" = "Gateway" ]; then
        row "$id" "${s##*.}  Gateway  ${GRN}(free)${N}" 0
      else
        local azs=${n:-1}; [ "$azs" = "0" ] && azs=1
        local m; m=$(mul "$(mul "$P_VPCE_IFACE" "$HOURS")" "$azs")
        row "$id" "${s##*.}  Interface x${azs} AZ" "$m"
        svc_total=$(add "$svc_total" "$m")
      fi
    done < <(echo "$vpces" | jq -r '.[] | "\(.id)|\(.t)|\(.s)|\(.n)"')
    printf "  %-73s ${B}\$%9s${N}\n" "subtotal" "$(money "$svc_total")"
    region_total=$(add "$region_total" "$svc_total")
    note_service "VPC endpoints" "$svc_total"
  fi

  # ------------------------------------------------------------- EBS snapshots
  svc_total=0
  local snaps
  snaps=$(aws ec2 describe-snapshots --region "$R" --owner-ids self \
    --query 'Snapshots[].{id:SnapshotId,size:VolumeSize}' --output json 2>/dev/null)
  local snapcount; snapcount=$(echo "$snaps" | jq 'length' 2>/dev/null || echo 0)
  if [ "${snapcount:-0}" -gt 0 ]; then
    section "EBS SNAPSHOTS"
    local gb; gb=$(echo "$snaps" | jq '[.[].size] | add')
    svc_total=$(mul "$gb" "$P_SNAP_GB_MONTH")
    row "${snapcount} snapshots" "${gb}GB total (compressed - actual bill is lower)" "$svc_total"
    printf "  %-73s ${B}\$%9s${N}\n" "subtotal" "$(money "$svc_total")"
    region_total=$(add "$region_total" "$svc_total")
    note_service "EBS snapshots" "$svc_total"
  fi

  # ------------------------------------------------------------- KMS keys
  svc_total=0
  local keys
  keys=$(aws kms list-keys --region "$R" --query 'Keys[].KeyId' --output text 2>/dev/null)
  local kcount=0
  if [ -n "$keys" ] && [ "$keys" != "None" ]; then
    for K in $keys; do
      local mgr state
      read -r mgr state < <(aws kms describe-key --region "$R" --key-id "$K" \
        --query '[KeyMetadata.KeyManager,KeyMetadata.KeyState]' --output text 2>/dev/null)
      # AWS-managed keys are free; only customer-managed keys cost $1/month.
      [ "$mgr" = "CUSTOMER" ] && [ "$state" = "Enabled" ] && kcount=$((kcount+1))
    done
  fi
  if [ "$kcount" -gt 0 ]; then
    section "KMS KEYS"
    svc_total=$(mul "$kcount" "$P_KMS_KEY_MONTH")
    row "${kcount} customer-managed keys" "\$1.00 each per month" "$svc_total"
    printf "  %-73s ${B}\$%9s${N}\n" "subtotal" "$(money "$svc_total")"
    region_total=$(add "$region_total" "$svc_total")
    note_service "KMS keys" "$svc_total"
  fi

  # ------------------------------------------------------------- CloudWatch logs
  svc_total=0
  local lgs
  lgs=$(aws logs describe-log-groups --region "$R" \
    --query 'logGroups[].{n:logGroupName,b:storedBytes,r:retentionInDays}' --output json 2>/dev/null)
  if [ -n "$lgs" ] && [ "$(echo "$lgs" | jq 'length')" -gt 0 ]; then
    section "CLOUDWATCH LOG GROUPS  ${DIM}(storage only; ingest ~\$0.50/GB is extra)${N}"
    while IFS='|' read -r n b r; do
      [ -z "$n" ] && continue
      local gb m
      gb=$(awk -v b="${b:-0}" 'BEGIN{printf "%.3f", b/1073741824}')
      m=$(mul "$gb" "$P_LOGS_GB_MONTH")
      local rtag="${r} days"
      if [ "$r" = "null" ] || [ -z "$r" ]; then
        rtag="${RED}NEVER EXPIRES${N}"
        orphan "Log group $n in $R has no retention policy — it grows forever"
      fi
      # only print the ones big enough to matter
      awk -v g="$gb" 'BEGIN{exit !(g>0.01)}' && row "${n:0:30}" "${gb}GB  retention: ${rtag}" "$m"
      svc_total=$(add "$svc_total" "$m")
    done < <(echo "$lgs" | jq -r '.[] | "\(.n)|\(.b // 0)|\(.r // "null")"')
    printf "  %-73s ${B}\$%9s${N}\n" "subtotal" "$(money "$svc_total")"
    region_total=$(add "$region_total" "$svc_total")
    note_service "CloudWatch Logs storage" "$svc_total"
  fi

  # ------------------------------------------------------------- region total
  printf "\n${B}  REGION TOTAL: \$%s / month   (~\$%s / day)${N}\n" \
    "$(money "$region_total")" "$(money "$(awk -v t="$region_total" 'BEGIN{print t/30}')")"

  GRAND=$(add "$GRAND" "$region_total")
}

# ===========================================================================
# EKS-specific detail: node groups, add-ons, Fargate profiles
# ===========================================================================
eks_detail() {
  local R="$1"
  local clusters
  clusters=$(aws eks list-clusters --region "$R" --query 'clusters[]' --output text 2>/dev/null)
  [ -z "$clusters" ] && return
  [ "$clusters" = "None" ] && return

  printf "\n${CYN}${B}EKS DETAIL${N}\n"
  for C in $clusters; do
    printf "  ${B}%s${N}\n" "$C"

    local ngs
    ngs=$(aws eks list-nodegroups --region "$R" --cluster-name "$C" \
          --query 'nodegroups[]' --output text 2>/dev/null)
    if [ -n "$ngs" ] && [ "$ngs" != "None" ]; then
      for NG in $ngs; do
        aws eks describe-nodegroup --region "$R" --cluster-name "$C" --nodegroup-name "$NG" \
          --query 'nodegroup.{s:status,c:capacityType,t:instanceTypes,d:scalingConfig.desiredSize,mn:scalingConfig.minSize,mx:scalingConfig.maxSize}' \
          --output json 2>/dev/null \
        | jq -r --arg ng "$NG" '"    nodegroup \($ng)  \(.s)  \(.c)  \(.t|join(","))  desired=\(.d) (min \(.mn) / max \(.mx))"'
      done
    else
      printf "    ${DIM}no managed node groups${N}\n"
    fi

    local addons
    addons=$(aws eks list-addons --region "$R" --cluster-name "$C" --query 'addons[]' --output text 2>/dev/null)
    [ -n "$addons" ] && [ "$addons" != "None" ] && printf "    add-ons: %s\n" "$(echo "$addons" | tr '\t' ' ')"

    local fp
    fp=$(aws eks list-fargate-profiles --region "$R" --cluster-name "$C" \
         --query 'fargateProfileNames[]' --output text 2>/dev/null)
    [ -n "$fp" ] && [ "$fp" != "None" ] && printf "    ${YEL}fargate profiles: %s${N}\n" "$fp"
  done
}

# ===========================================================================
# MAIN
# ===========================================================================
printf "${B}AWS RESOURCE AND COST AUDIT${N}\n"
printf "${DIM}account %s   %s${N}\n" \
  "$(aws sts get-caller-identity --query Account --output text 2>/dev/null)" \
  "$(date -u '+%Y-%m-%d %H:%M UTC')"

if [ "$ALL_REGIONS" = "1" ]; then
  REGIONS=$(aws ec2 describe-regions --query 'Regions[].RegionName' --output text 2>/dev/null | tr '\t' '\n' | sort)
  printf "${DIM}scanning all enabled regions - this takes a few minutes${N}\n"
else
  REGIONS="${AWS_REGION:-$(aws configure get region 2>/dev/null || echo us-east-1)}"
fi

for R in $REGIONS; do
  # Skip regions with nothing in them so the output stays readable.
  if [ "$ALL_REGIONS" = "1" ]; then
    HAS=$(aws ec2 describe-instances --region "$R" \
          --filters Name=instance-state-name,Values=running \
          --query 'length(Reservations)' --output text 2>/dev/null)
    NAT=$(aws ec2 describe-nat-gateways --region "$R" --filter Name=state,Values=available \
          --query 'length(NatGateways)' --output text 2>/dev/null)
    EKS=$(aws eks list-clusters --region "$R" --query 'length(clusters)' --output text 2>/dev/null)
    VOL=$(aws ec2 describe-volumes --region "$R" --query 'length(Volumes)' --output text 2>/dev/null)
    [ "${HAS:-0}" = "0" ] && [ "${NAT:-0}" = "0" ] && [ "${EKS:-0}" = "0" ] && [ "${VOL:-0}" = "0" ] && continue
  fi
  audit_region "$R"
  [ "$ORPHANS_ONLY" = "0" ] && eks_detail "$R"
done

# ---------------------------------------------------------------- summary
printf "\n${B}══════════════════════════════════════════════════════════════════════════════${N}\n"
printf "${B} SUMMARY BY SERVICE${N}\n"
printf "${B}══════════════════════════════════════════════════════════════════════════════${N}\n"
if [ ${#SUMMARY_LINES[@]} -eq 0 ]; then
  printf "\n  ${GRN}Nothing billable found. You are clean.${N}\n"
else
  declare -A AGG=()
  for line in "${SUMMARY_LINES[@]}"; do
    k="${line%%|*}"; v="${line#*|}"
    AGG[$k]=$(add "${AGG[$k]:-0}" "$v")
  done
  printf "\n"
  for k in "${!AGG[@]}"; do
    printf "  %-40s \$%10s / month\n" "$k" "$(money "${AGG[$k]}")"
  done | sort -t'$' -k2 -rn
  printf "  %s\n" "$(printf '%.0s-' {1..64})"
  printf "  ${B}%-40s \$%10s / month${N}\n" "TOTAL (estimated)" "$(money "$GRAND")"
  printf "  ${B}%-40s \$%10s / day${N}\n" "" "$(money "$(awk -v t="$GRAND" 'BEGIN{print t/30}')")"
fi

# ---------------------------------------------------------------- orphans
printf "\n${B}══════════════════════════════════════════════════════════════════════════════${N}\n"
printf "${B} ORPHANED RESOURCES - money for nothing${N}\n"
printf "${B}══════════════════════════════════════════════════════════════════════════════${N}\n\n"
if [ ${#ORPHANS[@]} -eq 0 ]; then
  printf "  ${GRN}None found.${N}\n"
else
  for o in "${ORPHANS[@]}"; do printf "  ${RED}!${N} %s\n" "$o"; done
  printf "\n  ${YEL}Clean these up with ./90-destroy-orphans.sh${N}\n"
fi

cat <<MSG

${DIM}Reminders:
  - These are list prices. Your actual bill differs with Savings Plans,
    Reserved Instances, real Spot prices, and the free tier.
  - NOT included: NAT per-GB data processing, load balancer LCUs, CloudWatch
    log INGEST (~\$0.50/GB), S3, data transfer out, or Amazon Managed
    Prometheus/Grafana.
  - For the real numbers:
      aws ce get-cost-and-usage --time-period Start=\$(date -u +%Y-%m-01),End=\$(date -u +%Y-%m-%d) \\
        --granularity MONTHLY --metrics UnblendedCost \\
        --group-by Type=DIMENSION,Key=SERVICE${N}
MSG
