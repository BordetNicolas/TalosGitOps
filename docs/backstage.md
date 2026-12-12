# Backstage — portail, catalogue et TechDocs

Le déploiement sur `talos-02` utilise l’application Backstage personnalisée **1.57.0** du dépôt `BordetNicolas/homelab-apps` avec :

- le chart officiel `backstage/backstage` **2.12.0** ;
- PostgreSQL et les sites TechDocs sur des PVC Longhorn sauvegardés ;
- les secrets synchronisés depuis Doppler ;
- une authentification **GitHub OAuth**, sans accès invité ;
- un catalogue Git en lecture seule dans l’interface ;
- TechDocs généré localement dans le pod, sans Docker-in-Docker ;
- une URL `https://backstage-qa.alexetnico.com` publiée uniquement dans le DNS UniFi.

> Les fichiers de `examples/homelab-apps/` sont le modèle versionné dans **TalosGitOps**. Le déploiement actif est celui du dépôt séparé **homelab-apps**, surveillé par `workloads-root`.

## 1. Architecture GitOps

```text
homelab-apps (Git)
├── backstage/
│   ├── application TypeScript Backstage 1.57.0
│   ├── catalog-info.yaml
│   └── catalog/root.yaml -> entités déclaratives
├── .github/workflows/backstage.yaml
│   └── tests + build AMD64 + publication GHCR + mise à jour du tag GitOps
└── clusters/talos-02/
    ├── apps/40-backstage-doppler.yaml
    │   └── Namespace + DopplerSecret (sync-wave -1)
    ├── apps/41-backstage.yaml
    │   ├── chart officiel 2.12.0
    │   ├── manifests/backstage/values.yaml
    │   └── manifests/backstage/storage/ (PVC TechDocs)
    └── manifests/backstage/secrets/

TalosGitOps (Git)
├── mkdocs.yml
└── docs/ -> sources TechDocs
```

`workloads-root` découvre les deux Applications dans `clusters/talos-02/apps/`. La première prépare le namespace et le Secret Doppler ; la seconde déploie le chart et le PVC TechDocs. Aucun `kubectl apply` n’est nécessaire.

Le cycle de modification est toujours :

1. modifier les fichiers dans Git ;
2. faire valider les changements et les fusionner sur `main` ;
3. laisser GitHub Actions publier l’image si `backstage/**` a changé ;
4. laisser ArgoCD synchroniser le tag d’image et les manifests ;
5. laisser le processeur de catalogue importer les entités.

Il ne faut ni enregistrer une entité depuis l’UI, ni créer manuellement un Secret Kubernetes.

## 2. Image Backstage et build GHCR

L’image est construite depuis `backstage/packages/backend/Dockerfile`. Elle contient l’application personnalisée, ses plugins et un environnement virtuel Python avec `mkdocs-techdocs-core==2.0.0` pour TechDocs.

Le workflow `.github/workflows/backstage.yaml` exécute notamment :

- la vérification stricte de la configuration ;
- Prettier, TypeScript et les tests ;
- le build du backend ;
- un build Docker `linux/amd64` ;
- la publication de `ghcr.io/bordetnicolas/homelab-apps` avec un tag immuable `backstage-<commit-sha>` ;
- la mise à jour automatique de `clusters/talos-02/manifests/backstage/values.yaml` avec ce tag.

Le workflow possède les permissions `contents: write` et `packages: write` : aucun PAT GHCR n’est nécessaire sur la machine de l’opérateur pour un build normal.

Le package GHCR doit être lisible par le cluster. Le MVP utilise un package **public**. S’il devient privé, ajouter un `imagePullSecret` via Doppler et le référencer dans les values du chart.

## 3. Secrets Doppler

Les manifests utilisent le projet `k8s-talos-pve1` et la config `prd`. Le `DopplerSecret` `backstage-credentials` attend six clés :

| Clé Doppler | Clé du Secret Kubernetes | Usage |
|---|---|---|
| `BACKSTAGE_BACKEND_SECRET` | `BACKEND_SECRET` | Clés d’authentification du backend |
| `BACKSTAGE_POSTGRES_PASSWORD` | `POSTGRES_PASSWORD` | Utilisateur PostgreSQL `backstage` |
| `BACKSTAGE_POSTGRES_ADMIN_PASSWORD` | `admin-password` | Superutilisateur PostgreSQL |
| `BACKSTAGE_GITHUB_TOKEN` | `GITHUB_TOKEN` | Lecture GitHub et découverte du catalogue |
| `BACKSTAGE_AUTH_GITHUB_CLIENT_ID` | `AUTH_GITHUB_CLIENT_ID` | OAuth GitHub |
| `BACKSTAGE_AUTH_GITHUB_CLIENT_SECRET` | `AUTH_GITHUB_CLIENT_SECRET` | OAuth GitHub |

Le Secret Kubernetes `backstage/backstage-credentials` est partagé entre Backstage et le chart PostgreSQL. Seules les références aux clés sont versionnées ; aucune valeur secrète ne se trouve dans Git.

Conserver les mêmes mots de passe PostgreSQL lors d’une restauration : le volume et son Secret doivent rester cohérents. Ne pas régénérer ces valeurs simplement parce qu’un déploiement est rejoué.

L’OAuth App GitHub utilise :

- Homepage URL : `https://backstage-qa.alexetnico.com` ;
- callback : `https://backstage-qa.alexetnico.com/api/auth/github/handler/frame`.

L’utilisateur `user:default/bordetnicolas` est associé à GitHub par son node ID immuable dans `backstage/examples/org.yaml`. Son groupe est `group:default/homelab-admins`.

## 4. Catalogue Git

La configuration de production charge trois sources :

1. `backstage/catalog-info.yaml`, l’entité du portail ;
2. `backstage/examples/org.yaml`, l’utilisateur OAuth et son groupe ;
3. `backstage/catalog/root.yaml`, le catalogue déclaratif du homelab.

Le provider GitHub existant découvre également les `catalog-info.yaml` à la racine des dépôts de `BordetNicolas`.

`catalog.readonly: true` interdit l’enregistrement manuel dans l’interface. Le catalogue statique est chargé depuis :

```yaml
- type: url
  target: https://github.com/BordetNicolas/homelab-apps/blob/main/backstage/catalog/root.yaml
```

`root.yaml` référence les fichiers suivants :

| Fichier | Contenu |
|---|---|
| `systems.yaml` | Domaine et systèmes |
| `infrastructure.yaml` | Clusters, hyperviseur, stockage et bases |
| `platform.yaml` | Services de plateforme |
| `workloads.yaml` | Argo Workflows et Airflow |
| `repositories.yaml` | Dépôts et documentation associée |

Les propriétaires utilisent `group:default/homelab-admins`, déjà employé par l’identité OAuth. Les entités `backstage` et `homelab-apps` restent définies dans leurs `catalog-info.yaml` respectifs afin d’éviter les doublons.

### Ajouter ou modifier une entité

1. Modifier le descripteur concerné, ou créer un nouveau fichier YAML.
2. Si un fichier est ajouté, le référencer dans `backstage/catalog/root.yaml`.
3. Publier le changement sur `main`.
4. Contrôler les erreurs du processeur de catalogue et attendre son prochain passage.

Exemple minimal :

```yaml
apiVersion: backstage.io/v1alpha1
kind: Component
metadata:
  name: mon-application
  description: Application déployée sur talos-02.
  annotations:
    backstage.io/source-location: url=https://github.com/BordetNicolas/homelab-apps/tree/main/clusters/talos-02/manifests/mon-application
spec:
  type: service
  lifecycle: experimental
  owner: group:default/homelab-admins
  system: platform-standard
  dependsOn:
    - resource:default/talos-02
```

## 5. TechDocs

Trois éléments sont nécessaires pour documenter une entité :

1. l’annotation `backstage.io/techdocs-ref` ;
2. un `mkdocs.yml` et un `docs/index.md` dans la source documentée ;
3. un générateur et un stockage accessibles au backend.

L’entité `repo-talosgitops` utilise :

```yaml
backstage.io/techdocs-ref: url:https://github.com/BordetNicolas/TalosGitOps/tree/main
```

Le préfixe `url:` est nécessaire parce que l’entité est stockée dans `homelab-apps`, alors que la documentation se trouve dans `TalosGitOps`.

À la première ouverture de l’onglet **Docs**, Backstage :

1. télécharge les sources depuis GitHub ;
2. exécute `mkdocs` avec le plugin `techdocs-core` ;
3. écrit le site dans `/techdocs` ;
4. le publie dans l’interface.

Le PVC `backstage-techdocs` demande **5 Gi** sur Longhorn. Il est monté dans `/techdocs`, exclu du prune ArgoCD et rattaché aux sauvegardes Longhorn. Une seule réplique Backstage est utilisée, ce qui est compatible avec son accès `ReadWriteOnce` et évite les migrations concurrentes.

Pour un déploiement plus important, l’étape suivante consiste à générer les sites en CI (`builder: external`) et à les publier dans un stockage objet.

## 6. Persistance et sauvegarde

Deux volumes sont rattachés aux tâches Longhorn existantes :

- `data-backstage-postgresql-0`, taille demandée de **10 Gi** ;
- `backstage-techdocs`, taille demandée de **5 Gi**.

Les labels `recurring-job.longhorn.io/source` et `recurring-job-group.longhorn.io/*` permettent l’héritage des groupes de sauvegarde. Le PVC TechDocs est exclu du prune ArgoCD.

Les Secrets ne sont pas dans ces volumes : Doppler permet de les reconstruire. Le catalogue et la configuration sont reconstruits depuis Git.

## 7. Vérifications

L’API `talos-02` doit être joignable depuis la machine qui exécute ces commandes.

```bash
argocd app get backstage-doppler
argocd app get backstage

kubectl -n doppler-operator-system get dopplersecret backstage-credentials
kubectl -n backstage get secret backstage-credentials -o json \
  | jq -r '.data | keys[]' | grep -v DOPPLER
kubectl -n backstage get pods,pvc,ingress,certificate
kubectl -n backstage logs deploy/backstage --tail=200
```

Clés attendues du Secret :

```text
AUTH_GITHUB_CLIENT_ID
AUTH_GITHUB_CLIENT_SECRET
BACKEND_SECRET
GITHUB_TOKEN
POSTGRES_PASSWORD
admin-password
```

Vérifier ensuite :

- le build GitHub Actions et le tag immuable dans `values.yaml` ;
- l’état `Synced` / `Healthy` des deux Applications ;
- la connexion OAuth GitHub ;
- l’absence d’erreurs de références ou de doublons dans le catalogue ;
- la génération de la documentation de `repo-talosgitops` ;
- les volumes et leurs sauvegardes dans Longhorn.

## 8. Limites volontaires

- L’accès se fait exclusivement par GitHub OAuth ; aucun fournisseur invité n’est activé en production.
- L’Ingress reste en DNS UniFi. Ne pas ajouter d’enregistrement Cloudflare sans réévaluer l’exposition.
- Les liens ArgoCD, Grafana et Longhorn du catalogue ne signifient pas que leurs plugins Backstage sont installés.
- TechDocs local convient à ce MVP mono-réplique ; un stockage externe sera préférable pour plusieurs répliques.
- Les pages et données Backstage dépendent de la disponibilité de GitHub, de GHCR, de Doppler et de PostgreSQL.

## Références officielles

- [Chart Backstage](https://github.com/backstage/charts/tree/main/charts/backstage)
- [Catalogue : configuration statique et mode readonly](https://backstage.io/docs/features/software-catalog/configuration)
- [Format des entités](https://backstage.io/docs/features/software-catalog/descriptor-format)
- [Création et publication TechDocs](https://backstage.io/docs/features/techdocs/creating-and-publishing)
- [Configuration TechDocs](https://backstage.io/docs/features/techdocs/configuration)
