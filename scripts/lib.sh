#!/usr/bin/env bash
# Common helpers for the Talos automation scripts.
# shellcheck shell=bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

# CLUSTER must be set in the environment (by the Makefile or by the operator).
: "${CLUSTER:?CLUSTER must be set — e.g. export CLUSTER=talos-01 or make CLUSTER=talos-01 <target>}"

CLUSTER_DIR="${ROOT_DIR}/clusters/${CLUSTER}"

# Load cluster-specific env (also sourced here so scripts work outside make).
if [[ -f "${CLUSTER_DIR}/cluster.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "${CLUSTER_DIR}/cluster.env"
  set +a
fi

# Paths — all cluster-specific artifacts live under clusters/${CLUSTER}/.
TOFU_DIR="${ROOT_DIR}/tofu"
TOFU_VARS="${CLUSTER_DIR}/terraform.tfvars"
TALOS_DIR="${ROOT_DIR}/talos"
BOOTSTRAP_DIR="${ROOT_DIR}/bootstrap"
GITOPS_TEMPLATES_DIR="${ROOT_DIR}/gitops"
GITOPS_DIR="${CLUSTER_DIR}/gitops"
CLUSTERCONFIG_DIR="${CLUSTER_DIR}/clusterconfig"
KUBECONFIG_PATH="${CLUSTER_DIR}/kubeconfig"
TALOSCONFIG_PATH="${CLUSTER_DIR}/talosconfig"

# MinIO keys are always derived from the cluster name (overridable via cluster.env).
MINIO_STATE_KEY="${MINIO_STATE_KEY:-${CLUSTER}/terraform.tfstate}"
MINIO_KUBECONFIG_KEY="${MINIO_KUBECONFIG_KEY:-${CLUSTER}/kubeconfig}"
export MINIO_STATE_KEY MINIO_KUBECONFIG_KEY

# Longhorn backups: shared bucket, per-cluster prefix (s3://<bucket>@<region>/<cluster>/).
LONGHORN_BACKUP_BUCKET="${LONGHORN_BACKUP_BUCKET:-longhorn-backups}"
LONGHORN_BACKUP_TARGET="${LONGHORN_BACKUP_TARGET:-s3://${LONGHORN_BACKUP_BUCKET}@${MINIO_REGION:-us-east-1}/${CLUSTER}/}"
export LONGHORN_BACKUP_BUCKET LONGHORN_BACKUP_TARGET

PLATFORM_FLAVOR="${PLATFORM_FLAVOR:-standard}"
export PLATFORM_FLAVOR

log()  { printf '\033[1;34m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
warn() { printf '\033[1;33m[%s] WARN:\033[0m %s\n' "$(date +%H:%M:%S)" "$*" >&2; }
err()  { printf '\033[1;31m[%s] ERROR:\033[0m %s\n' "$(date +%H:%M:%S)" "$*" >&2; }
die()  { err "$@"; exit 1; }

# PLATFORM_FLAVOR (cluster.env):
#   standard  – Cilium inline + stack ArgoCD (gitops/)
#   cozystack – Cozystack platform (gitops-cozystack/, talos/cozystack/)
# Talos work dir: shared talos/ for standard, per-cluster clusters/<name>/talos/
# for cozystack so two clusters never overwrite each other's generated files.
case "${PLATFORM_FLAVOR}" in
  standard)
    TALOS_SRC_DIR="${TALOS_DIR}"
    TALOS_WORK_DIR="${TALOS_DIR}"
    ;;
  cozystack)
    # COZY_GITOPS (cluster.env): argocd (default, cozy-01) or flux (Flux shipped with Cozystack).
    COZY_GITOPS="${COZY_GITOPS:-argocd}"
    case "${COZY_GITOPS}" in
      argocd) GITOPS_TEMPLATES_DIR="${ROOT_DIR}/gitops-cozystack" ;;
      flux) GITOPS_TEMPLATES_DIR="${ROOT_DIR}/gitops-cozystack-flux" ;;
      *) die "COZY_GITOPS must be 'argocd' or 'flux' (got: ${COZY_GITOPS})" ;;
    esac
    export COZY_GITOPS
    TALOS_SRC_DIR="${TALOS_DIR}/cozystack"
    TALOS_WORK_DIR="${CLUSTER_DIR}/talos"
    ;;
  *) die "PLATFORM_FLAVOR must be 'standard' or 'cozystack' (got: ${PLATFORM_FLAVOR})" ;;
esac
export TALOS_SRC_DIR TALOS_WORK_DIR

require_cmd() {
  local cmd="$1"
  command -v "$cmd" >/dev/null 2>&1 || die "required command not found: $cmd"
}

# Strip CSI color sequences (OpenTofu prints colorized diagnostics on stdout).
_tofu_strip_ansi() {
  sed $'s/\e\[[0-9;]*m//g'
}

# Strip framed diagnostic lines (╷ │ ╵) after ANSI removal so ^ matches.
_tofu_strip_box_diags() {
  LC_ALL=C.UTF-8 grep -vE '^[[:space:]]*(╷|│|╵)' || true
}

# Strip noise OpenTofu may print on stdout before JSON (same root cause as tofu_var).
_tofu_strip_warnings() {
  _tofu_strip_ansi | _tofu_strip_box_diags
}

# Read an OpenTofu output value as JSON (stderr suppressed, warnings stripped).
tofu_output() {
  local name="$1"
  tofu -chdir="${TOFU_DIR}" output -json "$name" 2>/dev/null | _tofu_strip_warnings
}

# Read an OpenTofu output value as a raw string.
tofu_output_raw() {
  local name="$1"
  tofu -chdir="${TOFU_DIR}" output -raw "$name" 2>/dev/null
}

# Evaluate a tfvars expression via `tofu console` (cluster tfvars).
# Diagnostics (undeclared var warnings, etc.) can be colorized on stdout; strip
# them and keep the last non-empty line (all current callers expect a scalar).
tofu_var() {
  local expression="$1"
  echo "$expression" \
    | tofu -chdir="${TOFU_DIR}" console -compact-warnings -var-file="${TOFU_VARS}" 2>/dev/null \
    | _tofu_strip_ansi \
    | _tofu_strip_box_diags \
    | LC_ALL=C.UTF-8 sed '/^[[:space:]]*[Ww]arning:/d' \
    | sed '/^[[:space:]]*$/d' \
    | tail -n 1
}

ensure_env() {
  local var
  for var in "$@"; do
    if [[ -z "${!var:-}" ]]; then
      die "missing required environment variable: ${var} (check clusters/${CLUSTER}/cluster.env)"
    fi
  done
}

# Slug d'environnement pour les hostnames ingress — uniquement PLATFORM_ENV (cluster.env).
platform_env() {
  printf '%s' "${PLATFORM_ENV}"
}

# argocd / longhorn / grafana → argocd-<PLATFORM_ENV>.<domaine> ou argocd.<domaine> si prd|prod.
platform_ingress_host() {
  local service="$1"
  local env domain
  env="$(platform_env)"
  domain="${PLATFORM_INGRESS_DOMAIN:-${CLOUDFLARE_DOMAIN:-}}"
  [[ -n "$domain" ]] || die "CLOUDFLARE_DOMAIN (or PLATFORM_INGRESS_DOMAIN) required for ingress hostnames"
  case "${env,,}" in
    prd|prod) printf '%s.%s' "$service" "$domain" ;;
    *) printf '%s-%s.%s' "$service" "$env" "$domain" ;;
  esac
}

# UNIFI_HOST doit être une URL complète (https://ip-ou-hostname).
normalize_unifi_host() {
  local h="${UNIFI_HOST:-}"
  [[ -n "$h" ]] || return 0
  if [[ "$h" != http://* && "$h" != https://* ]]; then
    h="https://${h}"
  fi
  printf '%s' "$h"
}

# True si la variable est définie explicitement dans cluster.env (pas l'environnement hérité).
cluster_env_has() {
  local var="$1"
  [[ -f "${CLUSTER_DIR}/cluster.env" ]] || return 1
  grep -qE "^[[:space:]]*${var}=" "${CLUSTER_DIR}/cluster.env"
}

# Renseigne les hostnames ingress depuis PLATFORM_ENV (prd|prod → sans suffixe).
# Surcharge possible uniquement via cluster.env, pas via l'environnement du shell.
export_platform_ingress_hosts() {
  local var service
  ensure_env PLATFORM_ENV CLOUDFLARE_DOMAIN
  for var in ARGOCD_INGRESS_HOST LONGHORN_INGRESS_HOST GRAFANA_INGRESS_HOST ARGOWF_INGRESS_HOST \
    MCP_K8S_INGRESS_HOST MCP_ARGOCD_INGRESS_HOST MCP_GRAFANA_INGRESS_HOST; do
    if cluster_env_has "$var"; then
      continue
    fi
    case "$var" in
      ARGOCD_INGRESS_HOST) service=argocd ;;
      LONGHORN_INGRESS_HOST) service=longhorn ;;
      GRAFANA_INGRESS_HOST) service=grafana ;;
      ARGOWF_INGRESS_HOST) service=argowf ;;
      MCP_K8S_INGRESS_HOST) service=mcp-k8s ;;
      MCP_ARGOCD_INGRESS_HOST) service=mcp-argocd ;;
      MCP_GRAFANA_INGRESS_HOST) service=mcp-grafana ;;
    esac
    export "${var}=$(platform_ingress_host "$service")"
  done
  ensure_env ARGOCD_INGRESS_HOST LONGHORN_INGRESS_HOST GRAFANA_INGRESS_HOST ARGOWF_INGRESS_HOST \
    MCP_K8S_INGRESS_HOST MCP_ARGOCD_INGRESS_HOST MCP_GRAFANA_INGRESS_HOST
}
