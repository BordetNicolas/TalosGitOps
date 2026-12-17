# Cluster Cozystack cozy-02 (Flux, sans ArgoCD)

Cluster Kubernetes Talos (3 CP + 4 workers) sur Proxmox `pve1` avec [Cozystack](https://cozystack.io)
v1.8.0. Même chaîne OpenTofu → Talos → Cozystack que `cozy-01` (voir [cozystack.md](cozystack.md)),
mais **sans ArgoCD** : les objets que le guide d'installation Cozystack demande d'appliquer à la main
sont réconciliés par le **Flux livré avec Cozystack** (namespace `cozy-fluxcd`).

## Différences avec cozy-01

| Sujet | `cozy-01` | `cozy-02` |
|---|---|---|
| GitOps | ArgoCD (+ 15 Applications) | Flux natif Cozystack : 1 `GitRepository` + 5 `Kustomization` (`cozy-gitops`) |
| `cluster.env` | `PLATFORM_FLAVOR=cozystack` | + `COZY_GITOPS=flux`, `GITOPS_GIT_REPO`, `GITOPS_GIT_REVISION` |
| Templates | `gitops-cozystack/` | `gitops-cozystack-flux/` (rendu par `scripts/gitops-render-cozystack-flux.sh`) |
| Cozystack / Talos | 1.7.0 / 1.14.2 | 1.8.0 / 1.14.4 |
| Kubernetes | 1.37.1 | 1.33.12 (version testée par Cozystack v1.8, minimum supporté 1.33) |
| Workers | 5 | 4 |
| Disque de données | 200 Go | 256 Go (minimum « Minimal » de la doc Cozystack) |
| Réseau | VLAN 20, `192.168.20.0/24` | VLAN 21, `192.168.21.0/24` |
| Domaine | `cozy-01.alexetnico.com` | `cozy-02.alexetnico.com` |
| Tenants | `root` + `lab` (VM, Harbor, Airflow…) | `root` seul (`ingress` + `monitoring`, comme le guide §5.1) |
| VMID | 9500-9502 / 9600-9604 | 9200-9202 / 9300-9303 |

Ressources (identiques à cozy-01) : CP 4 vCPU / 12 Go / 50 Go ; workers 8 vCPU / 24 Go / 50 Go (datastore
`cozystack-workers`) + disque de données sur `nvme4t`.

> **Capacité `pve1`** : cozy-01 (156 Go) et cozy-02 (132 Go) ne tiennent pas ensemble dans les 252 Go de
> `pve1`. cozy-01 est **arrêté** (VM éteintes, non détruites) tant que cozy-02 tourne.

## Plan réseau

| Élément | Valeur |
|---|---|
| VLAN / sous-réseau | 21 / `192.168.21.0/24` (passerelle `.1`, DHCP `.100`-`.199`) |
| VIP API Talos | `192.168.21.10` |
| Pool MetalLB | `192.168.21.60`-`.79` (1re IP = ingress `tenant-root`) |
| DNS (UniFi) | `cozy-02.alexetnico.com`, `dashboard.`, `api.`, `grafana.`, `keycloak.` → `192.168.21.60` |

## Ce que Flux gère

Le `GitRepository` `cozy-02` lit `clusters/cozy-02/gitops/` sur la branche `GITOPS_GIT_REVISION`
(dépôt public, pas de secret). Rendu par `make CLUSTER=cozy-02 gitops-render`, **à committer et pousser**.

| Kustomization | Chemin | Contenu | `prune` |
|---|---|---|---|
| `cozystack-gitops` | `gitops/flux` | le sync lui-même (GitRepository + Kustomizations) | oui |
| `platform` | `gitops/platform` | `Package cozystack.cozystack-platform` | non (le supprimer désinstalle Cozystack) |
| `metallb` | `gitops/metallb` | `IPAddressPool` + `L2Advertisement` | oui |
| `storage` | `gitops/storage` | StorageClasses LINSTOR `local` (défaut) et `replicated` | non |
| `tenant-root` | `gitops/tenant` | `Tenant root` : `ingress`, `monitoring` | non |

Tout le reste (Cilium, Kube-OVN, LINSTOR, KubeVirt, monitoring, Keycloak…) est installé par Cozystack
lui-même via ses HelmReleases Flux : ne pas le dupliquer ici.

Le Package est appliqué une première fois par `scripts/bootstrap-cozystack.sh` (Talos est en `cni: none`,
aucun pod ne démarre avant le CNI de Cozystack) avec le field manager `kustomize-controller`, puis repris
par la Kustomization `platform`.

## Mise en place

```bash
# cluster.env, terraform.tfvars (gitignorés) et unifi.tfvars sont dans clusters/cozy-02/
make CLUSTER=cozy-02 gitops-render
git add clusters/cozy-02/gitops && git commit -m "chore(cozy-02): render gitops" && git push -u origin feat/cozy-02
make CLUSTER=cozy-02 unifi-plan
make CLUSTER=cozy-02 up
```

`make up` : `unifi-apply` → `tofu-init` / `tofu-apply` → `talos-config` → `talos-bootstrap` →
`cozystack-bootstrap` (opérateur, Package, attente des nœuds Ready, sync Flux) → `upload-kubeconfig` →
`tofu-publish` → `cozystack-secrets` (jeton Cloudflare DNS-01) → `cozystack-storage` (pools LINSTOR ZFS
`data` sur `/dev/sdb`).

## Vérifications

```bash
export KUBECONFIG=clusters/cozy-02/kubeconfig
make CLUSTER=cozy-02 status
kubectl -n cozy-gitops get gitrepositories,kustomizations
kubectl get hr -A                                  # tout doit passer Ready
kubectl -n tenant-root get svc root-ingress-controller   # EXTERNAL-IP = 192.168.21.60
kubectl get secret -n tenant-root tenant-root -o go-template='{{ printf "%s\n" (index .data "token" | base64decode) }}'
```

Dashboard : `https://dashboard.cozy-02.alexetnico.com` (jeton ci-dessus). Grafana :
`https://grafana.cozy-02.alexetnico.com`.

## Notes v1.8

- Pas de `etcd`/`seaweedfs` sur le tenant `root` : le guide v1.8 n'active que `ingress` et `monitoring`, et
  chaque cluster Kubernetes de tenant embarque son propre etcd. Ajouter `seaweedfs: true` (S3) dans
  `gitops-cozystack-flux/tenant/root.yaml` si besoin.
- Répartition des replicas : v1.8 impose des *hard node spreads* (`DoNotSchedule`) ; avec des volumes
  `local`, un replica ne peut pas partager un nœud avec un autre replica du même workload. Il faut au
  moins autant de workers que de replicas (4 ici).
- OIDC : le patch Talos `KubeAuthenticationConfig` (Keycloak, realm `cozy`) est repris de cozy-01.
