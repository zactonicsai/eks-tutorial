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

# ---------------------------------------------------------------------------
# Helpers used by the destroy scripts
# ---------------------------------------------------------------------------

# DRY_RUN=1 ./9x-destroy-*.sh  prints what WOULD happen and changes nothing.
DRY_RUN="${DRY_RUN:-0}"

# run <command...>  -- executes, or just prints when DRY_RUN=1.
# Failures are tolerated on purpose: teardown must keep going when a resource
# has already been deleted by hand.
run() {
  if [ "$DRY_RUN" = "1" ]; then
    printf "\033[2m[dry-run]\033[0m %s\n" "$*"
    return 0
  fi
  "$@" || warn "command failed (continuing): $*"
}

# confirm <prompt> -- requires the exact word DELETE. Set FORCE=1 to skip,
# which is what CI and the orchestrator use.
confirm() {
  [ "${FORCE:-0}" = "1" ] && return 0
  [ "$DRY_RUN" = "1" ] && return 0
  local answer
  read -rp "$(printf '\033[1;31m%s\033[0m\nType DELETE to continue: ' "$1")" answer
  [ "$answer" = "DELETE" ] || die "Aborted."
}

# wait_gone <description> <check-command...> -- poll until the check fails
wait_gone() {
  local desc="$1"; shift
  [ "$DRY_RUN" = "1" ] && return 0
  local i=0
  while "$@" >/dev/null 2>&1; do
    i=$((i+1))
    [ "$i" -gt 60 ] && { warn "$desc still present after 5 minutes, moving on"; return 0; }
    printf "\r  waiting for %s to disappear... %ds" "$desc" "$((i*5))"
    sleep 5
  done
  printf "\r  %s is gone.%-30s\n" "$desc" ""
}
