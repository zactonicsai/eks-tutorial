#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 00-env.sh -- shared settings. Every other script does:  source ./00-env.sh
# ---------------------------------------------------------------------------

# `set -euo pipefail` is the single most important line in any shell script.
#   -e            stop the moment a command fails
#   -u            stop if you use an undefined variable (catches typos)
#   -o pipefail   a failure ANYWHERE in a|b|c fails the whole pipeline
set -euo pipefail

export AWS_REGION="${AWS_REGION:-us-east-1}"
export CLUSTER_NAME="${CLUSTER_NAME:-learn-eks-dev}"
export K8S_VERSION="${K8S_VERSION:-1.33}"
export VPC_CIDR="${VPC_CIDR:-10.0.0.0/16}"
export NODE_INSTANCE_TYPE="${NODE_INSTANCE_TYPE:-t3.large}"
export NODE_DESIRED="${NODE_DESIRED:-2}"

# $(...) runs a command and captures its output.
export ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"

# A scratch file where scripts save IDs for the next script to read.
export STATE_FILE="${STATE_FILE:-$HOME/.eks-lab-state.env}"
touch "$STATE_FILE"
# shellcheck disable=SC1090
source "$STATE_FILE"

# save KEY VALUE  -> writes into the state file and exports it now
save() {
  local key="$1" val="$2"
  # remove any old line for this key, then append the new one
  grep -v "^export ${key}=" "$STATE_FILE" > "${STATE_FILE}.tmp" 2>/dev/null || true
  mv "${STATE_FILE}.tmp" "$STATE_FILE"
  echo "export ${key}=\"${val}\"" >> "$STATE_FILE"
  export "${key}=${val}"
}

log()  { printf "\033[1;34m[INFO]\033[0m  %s\n" "$*"; }
ok()   { printf "\033[1;32m[ OK ]\033[0m  %s\n" "$*"; }
warn() { printf "\033[1;33m[WARN]\033[0m  %s\n" "$*"; }
die()  { printf "\033[1;31m[FAIL]\033[0m  %s\n" "$*" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || die "Missing required tool: $1"; }
