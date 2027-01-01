# beta1-helm

Chart Helm `game` de [La Bataille de France](https://labatailledefrance.fr) : il installe un monde complet du jeu sur Kubernetes. Il déploie le serveur de jeu, le serveur de données (nginx) qui sert les tiles et les assets au client, les Jobs qui les produisent, la météo réelle et l'ingress Traefik, derrière des NetworkPolicies fermées par défaut. Le chart est publié en OCI sur `ghcr.io/labatailledefrance/charts/game` ; le chart et les images sont signés par cosign.

## Structure

```
charts/game/
  Chart.yaml               nom et version du chart
  values.yaml              valeurs par défaut (voir « Valeurs »)
  ci/test-values.yaml      valeurs de la CI (digests factices)
  templates/
    server.yaml            serveur de jeu (StatefulSet à une réplique, Service)
    donnees.yaml           serveur de données nginx : /tiles/, /assets/, /publications.json
    datachain.yaml         Job qui produit les tiles depuis les données de l'IGN, de l'INSEE et de FES2022
    assets.yaml            Job qui fait les assets du jeu et publie ceux des mods
    meteo.yaml             CronJob de la météo réelle (Météo-France)
    stockage.yaml          volumes des données, gardés à la désinstallation
    ingress.yaml           IngressRoute Traefik : TLS, limites par adresse IP, renvoi vers le site
    preuve-proxy.yaml      secret que Traefik joint aux connexions : l'adresse des joueurs n'est crue que de lui
    network-policies.yaml  tout fermé, sauf l'entrée depuis Traefik et la sortie des Jobs en 443
    _helpers.tpl           labels, images par digest, identifiants des publications
donnees/                   image `donnees` : nginx durci, non root
mise-a-jour/               exemple de redémarrage et de mise à jour de nuit du serveur, partie gardée
observabilite/             exemple de destination de la télémétrie : SigNoz, ses NetworkPolicies, tableaux
filtrage/                  image `filtrage` : attend que les NetworkPolicies s'appliquent avant un Job
.github/workflows/ci.yml   vérification du chart ; après fusion, publication et signature
```

## Valeurs

| Clé | Rôle | Défaut |
|---|---|---|
| `host` | nom d'hôte public du jeu | `srv.labatailledefrance.fr` |
| `site` | adresse vers laquelle renvoie le reste de l'hôte | `https://labatailledefrance.fr/` |
| `server.image.digest`, `donnees.image.digest`, `datachain.image.digest`, `assets.image.digest`, `filtrage.image.digest` | digests des images (`sha256:…`), obligatoires : jamais de tag | `""` |
| `attente.image.digest` | image des assets qui attend les publications au démarrage des pods ; lui laisser l'ancien digest quand `assets.image.digest` change évite de redémarrer le serveur ; vide : celle des assets | `""` |
| `server.threads` | threads de la simulation | `16` |
| `server.persistence.size` | volume du serveur (instantanés du monde ; archives des mondes finis et parties enregistrées, à vider par l'opérateur) | `20Gi` |
| `server.otel.actif`, `server.otel.env` | télémétrie du serveur (journaux, métriques et traces des ticks lents en OpenTelemetry) et ses variables `OTEL_*` (destination, attributs…) ; la sortie du pod vers la destination s'ouvre par une NetworkPolicy à part (voir « Télémétrie ») | `false`, `{}` |
| `server.journal.filtre` | filtre du journal du serveur, à la syntaxe de `RUST_LOG` ; le changer ne redémarre pas le serveur (voir « Journal ») ; vide : `info` | `""` |
| `server.journal.suivi` | numéros des entités dont le journal dit chaque changement, séparés par des espaces ; ne redémarre pas le serveur non plus (voir « Journal ») | `""` |
| `server.profilage` | chronomètre chaque système du serveur (bilan du journal, métriques, traces) ; le changer redémarre le serveur sans remettre le monde à zéro | `false` |
| `server.joueursMax` | joueurs connectés au plus ; au-delà, « serveur plein » ; `0` : sans limite | `1000` |
| `server.debitClient` | débit visé par client (octets/s, de 10 000 à 1 000 000) : les budgets d'envoi de chaque message en suivent | `60000` |
| `server.instantanes.periode`, `server.instantanes.gardes` | un instantané du monde toutes les N minutes ; les N plus récents gardés (l'archive d'une partie finie ne s'efface jamais) | `5`, `3` |
| `server.scenario` | scénario joué, parmi ceux des mods chargés (`officiel` pour `base`) ; le changer demande une autre `server.saison` | `officiel` |
| `server.saison` | saison de la partie, un nom au choix ; la changer (`--set server.saison=2`) remet le monde à zéro sans rien changer d'autre, la partie finie archivée sur le volume du serveur | `"1"` |
| `mods.liste` | mods chargés, dans l'ordre ; `base` est dans l'image du serveur, les autres sont des dossiers de la PVC `mods` ([Mods](#mods)) | `[base]` |
| `mods.revision` | texte à changer quand les assets d'un mod changent : ils sont alors publiés à nouveau | `""` |
| `datachain.zones` | départements à produire (`D029`, `D974`…) et `FRANCE` (sources nationales) ; vide : France entière | `[]` |
| `datachain.marees` | marées calculées depuis FES2022, à déposer dans la PVC `sources` (voir « Marées ») ; `false` : mer à son niveau moyen | `true` |
| `datachain.suspendu`, `assets.suspendu` | Job créé à l'arrêt, par exemple pour copier des sources déjà téléchargées dans sa PVC | `false` |
| `meteo.actif` | météo réelle ; `false` : météo calme | `true` |
| `meteo.horaire` | horaire du CronJob météo | `"17 * * * *"` |
| `donnees.limites.requetes`, `donnees.limites.debit` | requêtes simultanées par adresse IP et débit de chacune | `16`, `1m` |
| `donnees.reseauPods` | réseau des pods, d'où nginx accepte le `X-Forwarded-For` de Traefik | `10.42.0.0/16` |
| `filtrage.actif`, `filtrage.delai` | attente des NetworkPolicies avant les Jobs, et son délai maximal en secondes | `true`, `60` |
| `stockage.storageClass`, `stockage.noeud` | classe de stockage des PVC ; nœud où les créer dès l'installation (vide : au premier pod) | `local-path`, `""` |
| `stockage.sources`, `.tiles`, `.assets`, `.meteo`, `.mods` | tailles des PVC | `800Gi`, `200Gi`, `5Gi`, `1Gi`, `1Gi` |
| `traefik.entryPoint`, `traefik.certResolver`, `traefik.namespace` | point d'entrée, résolveur de certificats et namespace de Traefik | `websecure`, `letsencrypt`, `traefik` |
| `traefik.rateLimit`, `traefik.rateLimitWs`, `traefik.rateLimitEtat`, `traefik.rateLimitDonnees` | requêtes par adresse IP : reste de l'hôte, `/ws`, `/etat` et `/catalogue`, données | voir `values.yaml` |
| `*.resources` | CPU et mémoire de chaque composant | voir `values.yaml` |

## Installer

Prérequis : un cluster Kubernetes qui applique les NetworkPolicies, Traefik (CRD `traefik.io`) avec un résolveur de certificats ACME, et la classe de stockage `local-path`. Les valeurs par défaut correspondent à k3s, avec Traefik dans le namespace `traefik`.

Vérifier la signature du chart et des images **avant** l'installation, avec **cosign ≥ 3** ([releases](https://github.com/sigstore/cosign/releases)) : celui des distributions (2.x) ne lit pas les signatures en bundle OCI que produit la CI. Les digests sont publiés par la CI de [beta1-server](https://github.com/labatailledefrance/beta1-server), [beta1-datachain](https://github.com/labatailledefrance/beta1-datachain), [beta1-assets](https://github.com/labatailledefrance/beta1-assets) et de ce dépôt (`donnees`, `filtrage`). Chart et images sont publics sur ghcr.io : ni connexion ni secret de tirage.

```
ISSUER=https://token.actions.githubusercontent.com
CHART_ID='^https://github\.com/labatailledefrance/\.github/\.github/workflows/chart\.yml@.+$'
IMAGE_ID='^https://github\.com/labatailledefrance/\.github/\.github/workflows/image\.yml@.+$'
VERSION=0.22.0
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

À la première installation, le Job `datachain` télécharge les sources et produit les tiles : le jeu n'est joignable qu'une fois les tiles prêtes. Pour essayer, `--set 'datachain.zones={D029,FRANCE}'` limite la chaîne au Finistère et aux sources nationales. Un serveur redémarré reprend le monde à son dernier instantané, une nouvelle image aussi, même après un changement du contenu du jeu ; `beta1-server --partie-gardee` le vérifie d'avance. S'il ne sait pas le reprendre (d'autres tiles, un autre `server.scenario`, un mod retiré), il refuse de démarrer plutôt que de le remplacer. Une autre `server.saison` commence un monde neuf ; le dernier instantané du monde fini reste archivé sur le volume du serveur (`archives/`), jamais repris. Pour le tenir à jour chaque nuit sans perdre la partie : [mise-a-jour/](mise-a-jour/README.md).

### Mods

Un mod est un dossier de la PVC `mods`, du nom de son identifiant : son `mod.toml`, ses fichiers TOML et ses assets ([format](https://github.com/labatailledefrance/beta1-assets#assets-dun-mod)). Le copier à côté sous un autre nom puis le renommer : le serveur et le Job `assets` attendent son `mod.toml`, et ne doivent pas en lire une moitié. Puis `--set 'mods.liste={base,mon-mod}'` : le Job `assets` publie ses modèles, icônes, sons et textures avec ceux du jeu, et le monde repart de zéro.

Changer un mod installé : remplacer son dossier, puis `--set mods.revision=2` (ou tout autre texte) si ses assets ont changé, et redémarrer le serveur si ses données ont changé (le monde repart alors de zéro).

### Adresse des joueurs

Une voix par adresse aux votes : le serveur lit celle du joueur dans l'en-tête `X-Real-Ip` de Traefik, et ne le croit que si la connexion porte aussi le secret du chart (Secret et Middleware `preuve-proxy`, tiré à la première installation, relu ensuite). Pour le changer : supprimer le Secret, relancer `helm upgrade`, puis redémarrer le serveur (`kubectl -n labatailledefrance rollout restart statefulset server`), qui reprend le monde à son dernier instantané. Le Middleware le porte en clair, Traefik ne sachant pas lire un Secret pour un en-tête : qui lit les objets du namespace le connaît.

### Marées

Les constantes de marée de FES2022 ne se téléchargent qu'avec un compte AVISO+ : le Job `datachain` ne les télécharge pas, il les vérifie (taille, SHA-256) dans la PVC `sources`, sous `FES2022B_OCEAN_TIDE_EXTRAPOLATED/`, fichiers `.nc.xz` tels que servis par AVISO+ ([beta1-datachain](https://github.com/labatailledefrance/beta1-datachain)). Les y déposer une fois, avant la publication ; sans eux, `--set datachain.marees=false`. Avec `local-path`, depuis le nœud qui porte la PVC (`lftp` ouvre huit connexions : AVISO+ limite le débit de chacune) :

```
PV=$(kubectl -n labatailledefrance get pvc sources -o jsonpath='{.spec.volumeName}')
DIR=$(kubectl get pv "$PV" -o jsonpath='{.spec.hostPath.path}{.spec.local.path}')/FES2022B_OCEAN_TIDE_EXTRAPOLATED
sudo lftp -u 'adresse@du.compte' sftp://ftp-access.aviso.altimetry.fr:2221 -e "mirror --parallel=8 --continue \
  --include-glob '*_fes2022.nc.xz' /auxiliary/tide_model/fes2022b/ocean_tide_extrapolated $DIR; bye"
sudo chown -R 65532:65532 "$DIR"
```

### Télémétrie

Le serveur exporte ses journaux, ses métriques et les traces de ses ticks lents en OTLP HTTP quand `server.otel.actif` est vrai, vers la destination choisie par les variables standard d'OpenTelemetry de `server.otel.env` ([README du serveur](https://github.com/labatailledefrance/beta1-server/blob/main/README.md#télémétrie)). Le chart ajoute `k8s.namespace.name` et `k8s.pod.name` aux attributs. Comme toutes les sorties sont fermées, ouvrir celle vers la destination par une NetworkPolicy dans le namespace du monde. [observabilite/](observabilite/README.md) décrit un exemple complet : SigNoz dans son namespace, ses NetworkPolicies, ses tableaux de bord et ses alertes.

```
helm upgrade game … --reuse-values --set server.otel.actif=true \
  --set-string server.otel.env.OTEL_EXPORTER_OTLP_ENDPOINT=http://signoz-otel-collector.signoz:4318 \
  --set-string server.otel.env.OTEL_RESOURCE_ATTRIBUTES=deployment.environment.name=prod
```

### Journal

`server.journal.filtre` règle ce que dit le journal du serveur, domaine par domaine, sans le redémarrer : le chart le met dans la ConfigMap `journal`, montée dans le pod, que le serveur relit. Le changement prend une à deux minutes ; le serveur le dit au journal. Pour suivre la santé de près, puis revenir au filtre par défaut :

```
helm upgrade game … --reuse-values --set-string 'server.journal.filtre=info\,beta1_server::sante=debug'
helm upgrade game … --reuse-values --set-string server.journal.filtre=
```

`server.journal.suivi` marche de même, pour des entités précises : unités, aéronefs, navires, trains ou constructions, par leur numéro. Le journal dit alors chaque changement de chacune (ordre, trajet, cible, santé, carburant…), avec le tick :

```
helm upgrade game … --reuse-values --set-string 'server.journal.suivi=1234 5678'
helm upgrade game … --reuse-values --set-string server.journal.suivi=
```

## Compilation

La CI ([ci.yml](.github/workflows/ci.yml), qui appelle le workflow [chart.yml](https://github.com/labatailledefrance/.github/blob/main/.github/workflows/chart.yml) de l'organisation) vérifie le chart à chaque PR : `helm lint --strict` et `helm template` avec `ci/test-values.yaml`, puis kubeconform et kube-linter sur le rendu. Après fusion dans `main` ou sur un tag `v*`, elle publie et signe le chart sur ghcr.io, et construit et signe les images `donnees` et `filtrage`. En local, avec Helm 4 et kubeconform :

```
helm lint --strict charts/game -f charts/game/ci/test-values.yaml
helm template game charts/game -f charts/game/ci/test-values.yaml | kubeconform -strict -ignore-missing-schemas
```

## Licence

[AGPL-3.0-or-later](LICENSE). Contribuer : [CONTRIBUTING.md](https://github.com/labatailledefrance/.github/blob/main/CONTRIBUTING.md).
