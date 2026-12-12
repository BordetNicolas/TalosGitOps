# Backstage talos-02 — prérequis Doppler, GitHub et GHCR

## 1. OAuth App GitHub

Créer une OAuth App sur <https://github.com/settings/applications/new> :

| Champ | Valeur |
|---|---|
| Application name | `Homelab Backstage` |
| Homepage URL | `https://backstage-qa.alexetnico.com` |
| Authorization callback URL | `https://backstage-qa.alexetnico.com/api/auth/github/handler/frame` |

Conserver le **Client ID** et générer un **Client Secret**.

Créer aussi un **PAT classic** permettant de lire les dépôts de `BordetNicolas`, avec le scope **`repo`**. La découverte Backstage interroge l’API GraphQL de GitHub et lit ensuite les descripteurs privés comme publics.

## 2. Secrets Doppler

Projet **`k8s-talos-pve1`**, config **`prd`** :

| Variable Doppler | Clé du Secret Kubernetes | Contenu |
|---|---|---|
| `BACKSTAGE_BACKEND_SECRET` | `BACKEND_SECRET` | Chaîne aléatoire longue pour les clés d’authentification du backend |
| `BACKSTAGE_POSTGRES_PASSWORD` | `POSTGRES_PASSWORD` | Mot de passe de l’utilisateur `backstage`, par exemple `openssl rand -base64 36` |
| `BACKSTAGE_POSTGRES_ADMIN_PASSWORD` | `admin-password` | Mot de passe distinct du superutilisateur PostgreSQL |
| `BACKSTAGE_GITHUB_TOKEN` | `GITHUB_TOKEN` | PAT classic GitHub avec scope `repo` |
| `BACKSTAGE_AUTH_GITHUB_CLIENT_ID` | `AUTH_GITHUB_CLIENT_ID` | Client ID de l’OAuth App |
| `BACKSTAGE_AUTH_GITHUB_CLIENT_SECRET` | `AUTH_GITHUB_CLIENT_SECRET` | Client Secret de l’OAuth App |

Aucune de ces valeurs ne doit être ajoutée à Git. Le `DopplerSecret` crée `backstage/backstage-credentials`, consommé à la fois par PostgreSQL et par Backstage.

## 3. Image GHCR

Le workflow `.github/workflows/backstage.yaml` construit l’application Backstage 1.57.0 et publie :

- `ghcr.io/bordetnicolas/homelab-apps:backstage-1.57.0` ;
- `ghcr.io/bordetnicolas/homelab-apps:backstage-<commit-sha>` (tag immuable).

Après un build réussi, le workflow met automatiquement à jour `values.yaml` avec le tag du commit et pousse ce changement GitOps sur `main`. Le tag de version sert uniquement à l’amorçage initial.

Après la première publication, rendre le package **public** depuis les paramètres du package GHCR `homelab-apps`, ou configurer un `imagePullSecret`. Sans cela, le pod restera en `ImagePullBackOff`.

## 4. Ordre GitOps

```text
sync-wave -1  backstage-doppler  → Namespace backstage + DopplerSecret
sync-wave  0  backstage          → chart officiel 2.12.0 + PostgreSQL/Longhorn
```

L’Application principale peut démarrer avant la fin du build GHCR ou la création du Secret ; Kubernetes réessaie automatiquement. Les six variables Doppler et l’image doivent néanmoins être prêtes pour obtenir un portail sain.

## 5. Catalogue et authentification

- Connexion exclusivement par GitHub ; aucun accès invité en production.
- `BordetNicolas` est associé à l’utilisateur Backstage via son node ID GitHub immuable dans `backstage/examples/org.yaml`.
- La découverte recherche `/catalog-info.yaml` à la racine des dépôts de `BordetNicolas`, toutes les 30 minutes.
- Le dépôt `homelab-apps` possède déjà son descripteur racine. Ajouter un `catalog-info.yaml` aux autres dépôts pour les faire apparaître.
- `backstage/catalog/root.yaml` charge les entités déclaratives complémentaires ; `catalog.readonly` interdit leur enregistrement manuel.

## 6. TechDocs

L’image contient `mkdocs-techdocs-core==2.0.0`. Le backend génère la documentation localement, sans socket Docker, puis la stocke dans `/techdocs` sur le PVC Longhorn `backstage-techdocs` de 5 Gi.

L’entité `repo-talosgitops` référence les sources `mkdocs.yml` et `docs/` du dépôt `TalosGitOps`. Le guide complet est dans [`docs/backstage.md`](https://github.com/BordetNicolas/TalosGitOps/blob/main/docs/backstage.md).

## 7. Vérifications

```bash
export KUBECONFIG=clusters/talos-02/kubeconfig   # depuis le repo TalosGitOps

kubectl -n argocd get application backstage-doppler backstage
kubectl -n backstage get secret backstage-credentials -o json \
  | jq -r '.data | keys[]' | grep -v DOPPLER
kubectl -n backstage get pods,pvc,ingress,certificate
curl -sI https://backstage-qa.alexetnico.com | head -1
```

Clés attendues du Secret : `AUTH_GITHUB_CLIENT_ID`, `AUTH_GITHUB_CLIENT_SECRET`, `BACKEND_SECRET`, `GITHUB_TOKEN`, `POSTGRES_PASSWORD`, `admin-password`.

En cas d’échec de connexion avec `unable to resolve user identity`, vérifier que le catalogue contient `User/default/bordetnicolas` et l’annotation `github.com/user-id`.
