#!/usr/bin/env bash
# Render gitops-cozystack-flux/ templates into clusters/${CLUSTER}/gitops/ (COZY_GITOPS=flux).
# Called by gitops-render.sh. No secret is rendered: the Cloudflare token is applied
# at runtime by apply-cozystack-secrets.sh.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
. "${SCRIPT_DIR}/lib.sh"

ensure_env \
  GITOPS_GIT_REPO \
  GITOPS_GIT_REVISION \
  COZY_ROOT_HOST \
  COZY_EXTERNAL_IP_RANGE

[[ "${COZY_EXTERNAL_IP_RANGE}" =~ ^[0-9.]+-[0-9.]+$ ]] ||
  die "COZY_EXTERNAL_IP_RANGE must look like 192.168.21.60-192.168.21.79 (got: ${COZY_EXTERNAL_IP_RANGE})"

log "root host ${COZY_ROOT_HOST}, metallb pool ${COZY_EXTERNAL_IP_RANGE}"
log "git source: ${GITOPS_GIT_REPO}@${GITOPS_GIT_REVISION}"

SRC="${GITOPS_TEMPLATES_DIR}"
DST="${GITOPS_DIR}"

substitute() {
  local src="$1" dst="$2"
  sed \
    -e "s|__GITOPS_GIT_REPO__|${GITOPS_GIT_REPO}|g" \
    -e "s|__GITOPS_GIT_REVISION__|${GITOPS_GIT_REVISION}|g" \
    -e "s|__COZY_ROOT_HOST__|${COZY_ROOT_HOST}|g" \
    -e "s|__COZY_EXTERNAL_IP_RANGE__|${COZY_EXTERNAL_IP_RANGE}|g" \
    -e "s|__CLUSTER__|${CLUSTER}|g" \
    "$src" > "$dst"
  if grep -nE '__[A-Z0-9_]+__' "$dst" >/dev/null; then
    die "unresolved placeholder in ${dst}: $(grep -noE '__[A-Z0-9_]+__' "$dst" | head -3 | tr '\n' ' ')"
  fi
}

# Drop previously rendered files so a template removed from the repo disappears here too.
rm -rf "${DST}"

for d in flux platform metallb storage tenant; do
  [[ -d "${SRC}/${d}" ]] || die "missing template directory ${SRC}/${d}"
  mkdir -p "${DST}/${d}"
  for f in "${SRC}/${d}"/*.yaml; do
    name="$(basename "$f")"
    substitute "$f" "${DST}/${d}/${name}"
    log "rendered clusters/${CLUSTER}/gitops/${d}/${name}"
  done
done

log "done — clusters/${CLUSTER}/gitops/ is ready (Flux reads it from branch ${GITOPS_GIT_REVISION})."
log "  git add clusters/${CLUSTER}/gitops/ && git commit && git push"
