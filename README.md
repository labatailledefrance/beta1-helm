# beta1-helm

Charts Helm de la beta 1 de **La Bataille de France**, publiés en OCI sur `ghcr.io/labatailledefrance/charts` et signés par la CI (cosign sans clé).

| Chart | Contenu |
|---|---|
| `game` | Un monde : serveur (StatefulSet à une réplique, volume local, mods de l'opérateur sur une PVC), données (Jobs `datachain` et `assets`, PVC gardées, serveur de données nginx), météo réelle (CronJob `meteo`), IngressRoute Traefik (TLS Let's Encrypt, rate limits par adresse IP), débit par adresse IP sur les données (nginx), NetworkPolicies (tout fermé sauf depuis Traefik ; seuls les Jobs et la météo sortent, en 443). Images **par digest** uniquement |

Une version du chart `game` épingle les images par digest : la monter, c'est remettre le monde à zéro (H-01, H-07).

Instantanés du monde (A-13) : le serveur en écrit un toutes les 5 min dans `/state/instantanes` (volume du StatefulSet, `SAUVEGARDES`), les 3 derniers gardés, et reprend au démarrage le plus récent qui soit de ce monde (même catalogue, mêmes tiles, même version du serveur). Un pod redémarré (plantage, nœud redémarré) reprend donc la partie, à 5 min près ; une nouvelle version du serveur repart de zéro.

## Données (H-06)

Les tiles et les assets sont des **publications adressées par leurs entrées** ([H-06](https://github.com/labatailledefrance/documentation/blob/main/OPEN-PROBLEMS.md#h-06--diffusion-des-tiles)) : leur identifiant est un hash du digest de l'image qui les produit (et des zones, pour les tiles). Le chart connaît donc le dossier à servir avant qu'il existe.

| Ressource | Rôle |
|---|---|
| PVC `sources`, `tiles`, `assets`, `meteo` | gardées à la désinstallation (`helm.sh/resource-policy: keep`) : régénérer ne retélécharge rien |
| Job `datachain-…` | `datachain` : sources IGN et INSEE → `tiles/<id>/` ; reprise après interruption |
| Job `assets-…` | `assets publier` : téléchargement et conversion (Blender) → `assets/publications/<id>/` |
| CronJob `meteo` | toutes les heures, `chaine meteo` (image de la chaîne) : dernier run d'ARPEGE de Météo-France (données ouvertes, sans jeton) → `meteo/meteo.bin`, relu par le serveur (A-11) ; `meteo.actif=false` : météo calme |
| Deployment `donnees` | nginx (image `donnees` de ce dépôt : nginx durci de dhi.io republié sur ghcr.io, le cluster ne s'authentifiant pas à dhi.io ; configuration montée) : `/tiles/<id>/` et `/assets/<id>/` en lecture seule, immuables (`Cache-Control: immutable`, plages HTTP) ; `/publications.json` donne les deux identifiants au client |

Les Jobs ne sont pas des hooks Helm : ils tournent à chaque installation ou mise à jour et sortent aussitôt si leur publication est complète. Le serveur de données et le serveur de jeu attendent, dans un `initContainer`, le marqueur `COMPLET` de leurs publications : à la première installation, le jeu n'est joignable qu'une fois les tiles produites. Seuls les Jobs `datachain` et `assets` et le CronJob `meteo` sortent du cluster : DNS, puis 443 vers Internet (réseaux privés exclus). kube-router, qui applique les NetworkPolicies dans k3s, ne filtre un pod neuf qu'après un court délai (0,1 à 0,5 s mesurées sur srv le 2026-12-03) : ces trois pods commencent donc par un `initContainer` `attente-filtrage` (image `filtrage` de ce dépôt, busybox de dhi.io), qui attend que l'API Kubernetes, interdite aux Jobs, cesse de répondre, et sort en erreur après `filtrage.delai` secondes ; `filtrage.actif=false` le retire (H-06).

`datachain.zones` limite la chaîne à quelques départements (`[D029, FRANCE]`) ; vide, c'est la France entière.

## Mods (F-03)

`mods.liste` donne les mods que charge le serveur, dans l'ordre déclaré (le serveur fait passer les dépendances avant) ; défaut : `[base]`, la partie officielle ([F-03](https://github.com/labatailledefrance/documentation/blob/main/OPEN-PROBLEMS.md#f-03--modding)). `base` est dans l'image du serveur (`/mods/base`). Les autres mods d'un opérateur sont des dossiers de la PVC `mods` (gardée à la désinstallation), créée dès qu'un mod autre que `base` est listé ; chacun est monté en lecture seule à côté de `base` (`/mods/<id>`, `subPath`). Le chart refuse un identifiant invalide (minuscules ASCII, chiffres et tirets, celui du dossier du mod) ou listé deux fois ; le serveur valide le reste au démarrage et ne démarre pas sur une erreur.

Changer la liste change le catalogue : le serveur redémarre et le monde repart de zéro (H-01). Avec la liste par défaut, le gabarit du serveur est celui des versions précédentes du chart : monter le chart ne le redémarre pas.

Ajouter un mod :

1. Même commande d'installation, avec `--set 'mods.liste={base,mon-mod}'`. Le serveur attend, dans un `initContainer` par mod, le `mod.toml` de chaque mod listé ; local-path crée la PVC à ce moment (ou dès l'installation avec `stockage.noeud`).
2. Copier le dossier du mod sous un autre nom, le donner à l'utilisateur 65532, puis le renommer : il apparaît complet, et le serveur démarre.

   ```
   d="$(pv mods)"                                 # pv() : voir « Première installation »
   sudo cp -a mon-mod "$d/mon-mod.copie" && sudo chown -R 65532:65532 "$d/mon-mod.copie"
   sudo mv "$d/mon-mod.copie" "$d/mon-mod"
   ```

Un mod n'est pas vérifié au-delà de la validation du catalogue : pas de sandbox (F-03). Ses assets (`assets.toml`) ne sont pas encore publiés : le Job `assets` lira les mods chargés plus tard.

## Limites par adresse IP (C-04, H-05, H-06)

Traefik voit l'adresse réelle des clients (hostPort) et compte les requêtes ; au-delà, 429.

| Route | Limite |
|---|---|
| `/ws` | 1 ouverture de WebSocket par seconde (rafale de 5), 4 WebSockets simultanés ; les messages sont bornés par le serveur de jeu |
| `/tiles/`, `/assets/`, `/publications.json` | 20 requêtes par seconde (rafale de 120) |
| le reste (renvoyé au site, `site`) | 50 requêtes par seconde (rafale de 100) |

Traefik ne limite pas les octets : le nginx du serveur de données le fait, sur l'adresse du client qu'il lit dans le `X-Forwarded-For` de Traefik (seul à le joindre, NetworkPolicy ; `donnees.reseauPods`). 16 requêtes simultanées par adresse IP (429 au-delà), 1 Mo/s chacune : 16 Mo/s au plus par adresse IP (`donnees.limites`). Le client garde 16 requêtes en vol au plus et se met en repli sur un 429 (beta1-client).

Les labels des pods ne portent pas la version du chart : monter le chart ne redémarre le serveur, donc ne remet le monde à zéro (H-01), que si son image ou sa configuration change.

## Installer

Le cluster n'a pas de contrôle d'admission : la signature du chart et des images se vérifie **avant** l'installation, avec **cosign ≥ 3** ([releases](https://github.com/sigstore/cosign/releases)) : celui des distributions (2.x) ne lit pas les signatures en bundle OCI que produit la CI.

```
ISSUER=https://token.actions.githubusercontent.com
CHART_ID='^https://github\.com/labatailledefrance/\.github/\.github/workflows/chart\.yml@.+$'
IMAGE_ID='^https://github\.com/labatailledefrance/\.github/\.github/workflows/image\.yml@.+$'
VERSION=0.8.0
SERVER=sha256:…      # digests publiés par la CI de chaque dépôt
DONNEES=sha256:…
DATACHAIN=sha256:…
ASSETS=sha256:…
FILTRAGE=sha256:…    # image filtrage de ce dépôt

cosign verify ghcr.io/labatailledefrance/charts/game:$VERSION --certificate-identity-regexp "$CHART_ID" --certificate-oidc-issuer "$ISSUER"
for i in beta1-server@$SERVER donnees@$DONNEES beta1-datachain@$DATACHAIN beta1-assets@$ASSETS filtrage@$FILTRAGE; do
  cosign verify ghcr.io/labatailledefrance/$i --certificate-identity-regexp "$IMAGE_ID" --certificate-oidc-issuer "$ISSUER"
done

helm upgrade --install game oci://ghcr.io/labatailledefrance/charts/game --version $VERSION \
  -n labatailledefrance --create-namespace \
  --set server.image.digest=$SERVER --set donnees.image.digest=$DONNEES \
  --set datachain.image.digest=$DATACHAIN --set assets.image.digest=$ASSETS \
  --set filtrage.image.digest=$FILTRAGE
```

Sur srv, `KUBECONFIG=/etc/rancher/k3s/k3s.yaml`. Une mise à jour remet le monde à zéro.

Si le protocole change (fingerprint de `beta1-common`), publier en même temps une **release du client** (tag `v*` de [beta1-client](https://github.com/labatailledefrance/beta1-client)) : les anciens clients affichent « Nouvelle version du jeu ».

Chart et images sont publics sur ghcr.io : ni connexion ni secret de tirage.

### Première installation : copier les sources avant de télécharger

Les 669 Go de sources de P-26 sont déjà sur srv, et Poly Pizza refuse les IP de datacenter (les 8 modèles Quaternius se téléchargent depuis une machine personnelle). On crée donc les PVC sans lancer les Jobs, on les remplit, puis on lance les Jobs :

1. Même commande que ci-dessus, avec `--set stockage.noeud=srv --set datachain.suspendu=true --set assets.suspendu=true`. Avec `stockage.noeud`, local-path crée les PVC tout de suite, au lieu d'attendre le premier pod qui les monte.
2. Copier les fichiers dans les dossiers des PVC, puis les donner à l'utilisateur 65532 :

   ```
   pv() { kubectl get pv "$(kubectl -n labatailledefrance get pvc "$1" -o jsonpath='{.spec.volumeName}')" -o jsonpath='{.spec.hostPath.path}{.spec.local.path}'; }
   sudo cp -a --reflink=auto /srv/zombie-p26/sources/. "$(pv sources)/"   # 669 Go, par reflink sur XFS : instantané, P-26 intact
   sudo mkdir -p "$(pv assets)/sources"                          # depuis la machine personnelle : rsync de data/sources/assets/
   sudo chown -R 65532:65532 "$(pv sources)" "$(pv assets)"
   ```

3. Relancer la même commande sans les `suspendu` (`spec.suspend` se modifie sans recréer les Jobs). Chaque Job vérifie les fichiers présents (taille, empreintes) et ne télécharge que les autres.

Jeton Sketchfab (facultatif si les quatre modèles ont été copiés) : `kubectl -n labatailledefrance create secret generic sketchfab --from-literal=token=…`, puis `--set assets.sketchfabSecret=sketchfab`.

## Vérifier en local

```
helm lint --strict charts/game -f charts/game/ci/test-values.yaml
helm template game charts/game -f charts/game/ci/test-values.yaml | kubeconform -strict -ignore-missing-schemas
```

Contribution : [CONTRIBUTING.md](https://github.com/labatailledefrance/.github/blob/main/CONTRIBUTING.md). Licence : AGPL-3.0-or-later.
