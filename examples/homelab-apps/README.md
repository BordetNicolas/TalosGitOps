# homelab-apps — repo applications (workloads)

Dépôt Git **séparé** du repo plateforme TalosGitOps. ArgoCD y accède via l’Application `workloads-root` (`clusters/<CLUSTER>/apps/`).

## Structure

```text
homelab-apps/
  catalog-info.yaml        # entité du dépôt
  backstage/
    catalog-info.yaml      # entité du portail
    catalog/               # catalogue déclaratif complémentaire
  clusters/
    talos-02/
      apps/                # manifests Application ArgoCD
      manifests/           # values, secrets Doppler et stockage associés
```

L’application Backstage personnalisée et son workflow GitHub Actions existent dans le dépôt `homelab-apps` réel. L’exemple versionné ici contient ses descripteurs de catalogue et ses manifests GitOps, sans dupliquer tout le scaffold TypeScript.

## Bootstrap

1. Créer le repo public `homelab-apps` sur GitHub.
2. Copier le contenu de `examples/homelab-apps/` à la racine du nouveau repo.
3. Dans `clusters/<CLUSTER>/cluster.env` (repo plateforme) : `APPS_GIT_REPO` / `APPS_GIT_REVISION`.
4. `make CLUSTER=<name> gitops-render` puis commit/push TalosGitOps.

## Exemples

- `clusters/talos-02/apps/10-whoami.yaml` et les manifests associés ;
- `30-workflows-argo.yaml` pointe vers le repo [WorkflowsArgo](https://github.com/BordetNicolas/WorkflowsArgo.git) ;
- `40-backstage-doppler.yaml` prépare le namespace et les secrets ;
- `41-backstage.yaml` déploie Backstage, PostgreSQL et le stockage TechDocs.

## Backstage

Le guide complet est dans [`docs/backstage.md`](https://github.com/BordetNicolas/TalosGitOps/blob/main/docs/backstage.md) : application 1.57.0, OAuth GitHub, secrets Doppler, build GHCR, catalogue en lecture seule et TechDocs sur Longhorn.

Les fichiers Backstage de cet exemple ne sont actifs que lorsqu’ils sont publiés dans le dépôt `homelab-apps` surveillé par ArgoCD.
