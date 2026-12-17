#!/usr/bin/env bash
# Cozystack bootstrap (PLATFORM_FLAVOR=cozystack): runs after `talosctl bootstrap`, before ArgoCD.
#
# Talos is installed with cni=none, so no pod can run until Cozystack installs its CNI
# (Cilium + Kube-OVN). ArgoCD therefore cannot be the first installer: we install the
# operator and apply the Platform Package by hand, wait for the nodes to become Ready, then
# hand over to GitOps:
#   COZY_GITOPS=argocd (default) : bootstrap-argocd.sh installs ArgoCD, which adopts both from Git.
#   COZY_GITOPS=flux             : this script applies a GitRepository + Kustomizations to the Flux
#                                  that the Cozystack operator installs (no extra component).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
. "${SCRIPT_DIR}/lib.sh"

[[ "${PLATFORM_FLAVOR}" == "cozystack" ]] || die "PLATFORM_FLAVOR is not cozystack for cluster ${CLUSTER}"
require_cmd helm
require_cmd kubectl
ensure_env COZYSTACK_VERSION

export KUBECONFIG="${KUBECONFIG_PATH}"
if [[ "${COZY_GITOPS}" == "flux" ]]; then
  ensure_env GITOPS_GIT_REVISION
  PACKAGE="${GITOPS_DIR}/platform/package.yaml"
else
  PACKAGE="${GITOPS_DIR}/cozystack-platform/package.yaml"
fi
[[ -f "${PACKAGE}" ]] ||
  die "gitops not rendered for cluster ${CLUSTER}. Run 'make CLUSTER=${CLUSTER} gitops-render' first."

log "installing cozy-installer ${COZYSTACK_VERSION} (operator, CRDs)"
helm upgrade --install cozystack oci://ghcr.io/cozystack/cozystack/cozy-installer \
  --version "${COZYSTACK_VERSION}" \
  --namespace cozy-system \
  --create-namespace

log "waiting for the Cozystack operator"
for _ in $(seq 1 60); do
  kubectl -n cozy-system get deploy/cozystack-operator >/dev/null 2>&1 && break
  sleep 5
done
kubectl -n cozy-system rollout status deploy/cozystack-operator --timeout=10m

log "waiting for the PackageSource created by the installer"
for _ in $(seq 1 60); do
  kubectl get packagesource cozystack.cozystack-platform >/dev/null 2>&1 && break
  sleep 5
done
kubectl get packagesource cozystack.cozystack-platform >/dev/null ||
  die "PackageSource cozystack.cozystack-platform not found (kubectl get packagesource)"

log "applying the Platform Package ${PACKAGE}"
if [[ "${COZY_GITOPS}" == "flux" ]]; then
  # Same field manager as Flux's kustomize-controller, so the "platform" Kustomization takes over cleanly.
  kubectl apply --server-side --force-conflicts --field-manager=kustomize-controller -f "${PACKAGE}"
else
  kubectl apply -f "${PACKAGE}"
fi

log "waiting for the nodes to become Ready (Cilium + Kube-OVN come from the Package, timeout 30m)"
kubectl wait --for=condition=Ready nodes --all --timeout=30m

if [[ "${COZY_GITOPS}" == "flux" ]]; then
  FLUX_SYNC="${GITOPS_DIR}/flux/sync.yaml"
  [[ -f "${FLUX_SYNC}" ]] || die "missing ${FLUX_SYNC} — run 'make CLUSTER=${CLUSTER} gitops-render'"

  log "waiting for the Flux controllers installed by the Cozystack operator (cozy-fluxcd)"
  for crd in gitrepositories.source.toolkit.fluxcd.io kustomizations.kustomize.toolkit.fluxcd.io; do
    for _ in $(seq 1 120); do
      kubectl get crd "${crd}" >/dev/null 2>&1 && break
      sleep 5
    done
    kubectl get crd "${crd}" >/dev/null || die "CRD ${crd} not found — is Flux installed by the operator?"
  done
  kubectl -n cozy-fluxcd wait --for=condition=Available deploy --all --timeout=10m

  log "applying the Flux sync ${FLUX_SYNC} (GitRepository + Kustomizations, branch ${GITOPS_GIT_REVISION})"
  kubectl apply --server-side -f "${FLUX_SYNC}"
  log "Flux now reconciles clusters/${CLUSTER}/gitops from Git:  kubectl -n cozy-gitops get gitrepositories,kustomizations"
fi

log "Cozystack CNI is up. Platform HelmReleases keep reconciling in the background:"
log "  KUBECONFIG=${KUBECONFIG_PATH} kubectl get hr -A"
