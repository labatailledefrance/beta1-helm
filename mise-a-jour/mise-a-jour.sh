#!/usr/bin/env bash
# Met le serveur de jeu à jour sur la dernière image signée de `main`, en gardant la partie en cours.
#
#   mise-a-jour.sh            met à jour s'il y a une nouvelle version
#   mise-a-jour.sh --essai    vérifie tout, dit ce qu'il ferait, ne redémarre rien
#
# Il renonce, sans rien changer, si la nouvelle version :
#   - n'est pas signée par la CI de beta1-server, au commit de tête de `main` ;
#   - parle un autre protocole que la dernière release du client : plus personne ne pourrait jouer ;
#   - remettrait la partie à zéro (`beta1-server --partie-gardee`).
# Il renonce aussi si le serveur a été réglé à la main, hors de Helm : la bascule effacerait ces réglages.
# Il attend que plus personne ne joue. Réglages : variables d'environnement ci-dessous.
set -euo pipefail

export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"
NAMESPACE="${NAMESPACE:-labatailledefrance}"
RELEASE="${RELEASE:-game}"
HOTE="${HOTE:-srv.labatailledefrance.fr}"
COSIGN="${COSIGN:-cosign}"
# Attente au plus que les joueurs partent (min) ; au-delà, ce sera pour la nuit suivante.
PATIENCE="${PATIENCE:-120}"
# Copie du dernier instantané avant chaque mise à jour ; les plus récentes sont gardées.
COPIES="${COPIES:-/var/lib/labatailledefrance/copies}"
GARDEES="${GARDEES:-14}"
# Webhook Discord où dire ce qui s'est passé ; vide : le journal seulement.
WEBHOOK="${WEBHOOK:-}"

ORG=labatailledefrance
IMAGE=ghcr.io/$ORG/beta1-server
CHART=oci://ghcr.io/$ORG/charts/game
essai=false
[ "${1:-}" = --essai ] && essai=true

dire() { echo "$*"; }
annoncer() {
  dire "$*"
  if [ -n "$WEBHOOK" ] && ! $essai; then
    python3 -c 'import json, sys; print(json.dumps({"content": sys.argv[1], "allowed_mentions": {"parse": []}}))' \
      "Mise à jour de nuit : $*" |
      curl -fsS -m 20 -H 'Content-Type: application/json' -d @- "$WEBHOOK" > /dev/null || dire "annonce non envoyée"
  fi
}
renoncer() {
  annoncer "pas de mise à jour : $*"
  exit 1
}
k() { kubectl -n "$NAMESPACE" "$@"; }
# Champ d'un objet JSON lu sur l'entrée, par son chemin : champ partie zombies elimines
champ() { python3 -c 'import functools, json, sys; print(functools.reduce(lambda o, c: o[c], sys.argv[1:], json.load(sys.stdin)))' "$@"; }
# Tag de beta1-common qu'un dépôt épingle à une version : le protocole en dépend.
commun() {
  curl -fsS -m 30 "https://raw.githubusercontent.com/$ORG/$1/$2/Cargo.toml" |
    sed -n 's/^beta1-common = .*tag = "\([^"]*\)".*/\1/p'
}
joueurs() { curl -fsS -m 10 "https://$HOTE/etat" | champ joueurs; }

# 1. La dernière version : l'image du commit de tête de main, signée par la CI pour ce commit.
commit=$(curl -fsS -m 30 -H 'Accept: application/vnd.github.sha' "https://api.github.com/repos/$ORG/beta1-server/commits/main")
[[ $commit =~ ^[0-9a-f]{40}$ ]] || renoncer "commit de tête illisible"
jeton=$(curl -fsS -m 30 "https://ghcr.io/token?scope=repository:$ORG/beta1-server:pull" | champ token)
nouvelle=$(curl -fsSI -m 30 -H "Authorization: Bearer $jeton" -H 'Accept: application/vnd.oci.image.index.v1+json' \
  "https://ghcr.io/v2/$ORG/beta1-server/manifests/sha-$commit" 2> /dev/null |
  tr -d '\r' | sed -n 's/^docker-content-digest: //Ip') || true
[[ $nouvelle =~ ^sha256:[0-9a-f]{64}$ ]] || renoncer "l'image de ${commit:0:7} n'est pas publiée (CI en cours ou en échec)"
actuelle=$(k get statefulset server -o jsonpath='{.spec.template.spec.containers[0].image}')
if [ "$actuelle" = "$IMAGE@$nouvelle" ]; then
  dire "déjà à jour (${commit:0:7})"
  exit 0
fi
"$COSIGN" verify "$IMAGE@$nouvelle" --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity-regexp "^https://github\.com/$ORG/\.github/\.github/workflows/image\.yml@.+\$" \
  --certificate-github-workflow-repository "$ORG/beta1-server" --certificate-github-workflow-ref refs/heads/main \
  --certificate-github-workflow-sha "$commit" > /dev/null 2>&1 || renoncer "signature de ${commit:0:7} refusée"
dire "nouvelle version : ${commit:0:7}, $nouvelle, signature bonne"

# Le serveur qui tourne est-il celui que Helm décrit ? Un réglage posé à la main (`kubectl set env`…) disparaîtrait à la
# bascule : la saison, par exemple, et la partie avec elle.
reglages() {
  python3 -c '
import json, sys
c = json.load(sys.stdin)["spec"]["template"]["spec"]["containers"][0]
print(*sorted("option " + x for x in c.get("args", [])), sep="\n")
print(*sorted("variable " + e["name"] + "=" + str(e.get("value", "")) for e in c["env"]), sep="\n")
print(*sorted("montage " + m["mountPath"] for m in c["volumeMounts"]), sep="\n")'
}
de_helm=$(helm get manifest "$RELEASE" -n "$NAMESPACE" | python3 -c '
import re, sys
for objet in re.split(r"^---$", sys.stdin.read(), flags=re.M):
    if re.search(r"^kind: StatefulSet$", objet, re.M) and re.search(r"^  name: server$", objet, re.M):
        print(objet)' | kubectl create --dry-run=client -o json -f - | reglages)
en_place=$(k get statefulset server -o json | reglages)
[ -n "$de_helm" ] || renoncer "réglages du serveur illisibles dans la release Helm $RELEASE"
a_la_main=$(diff <(echo "$de_helm") <(echo "$en_place") | sed -n 's/^[<>] //p' | cut -d= -f1 | sort -u | paste -sd, || true)
[ -z "$a_la_main" ] || renoncer "serveur réglé à la main, hors de Helm ($a_la_main) : à reprendre d'abord dans les valeurs du chart"

# 2. Les joueurs pourront-ils encore se connecter ?
client=$(curl -fsSL -m 30 -o /dev/null -w '%{url_effective}' "https://github.com/$ORG/beta1-client/releases/latest")
client=${client##*/}
du_serveur=$(commun beta1-server "$commit")
du_client=$(commun beta1-client "$client")
[ -n "$du_serveur" ] && [ -n "$du_client" ] || renoncer "protocole illisible"
[ "$du_serveur" = "$du_client" ] ||
  renoncer "${commit:0:7} parle le protocole $du_serveur, le client $client le $du_client : il faut d'abord une release du client"
dire "protocole $du_serveur, celui du client $client"

# 3. La partie serait-elle gardée ? Demandé à la nouvelle version, sur les vrais instantanés, en lecture seule. Son image
# est tirée du même coup : la coupure n'attendra pas le téléchargement.
job="partie-gardee-${nouvelle:7:8}"
k delete job "$job" --ignore-not-found > /dev/null
k get statefulset server -o json | python3 -c '
import json, sys
nom, image = sys.argv[1:]
pod = json.load(sys.stdin)["spec"]["template"]["spec"]
c = pod["containers"][0]
# Les réglages du serveur (tiles, saison, scénario), sans son réseau, ses secrets ni son droit d écrire.
gardes = ("TILES", "SAUVEGARDES", "LBDF_SAISON", "MODS")
options = c.get("args", [])
scenario = [x for a, b in zip(options, options[1:]) if a in ("--scenario", "--mod") for x in (a, b)]
montages = [dict(m, readOnly=True) for m in c["volumeMounts"]]
json.dump({
    "apiVersion": "batch/v1", "kind": "Job", "metadata": {"name": nom},
    "spec": {"backoffLimit": 0, "activeDeadlineSeconds": 600, "ttlSecondsAfterFinished": 86400, "template": {"spec": {
        "restartPolicy": "Never", "automountServiceAccountToken": False, "enableServiceLinks": False,
        "securityContext": pod.get("securityContext", {}),
        # Le volume du serveur vient du StatefulSet, pas du gabarit du pod.
        "volumes": pod["volumes"] + [{"name": "state", "persistentVolumeClaim": {"claimName": "state-server-0", "readOnly": True}}],
        "containers": [{
            "name": "essai", "image": image, "args": ["--partie-gardee", *scenario],
            "env": [e for e in c["env"] if e["name"] in gardes], "volumeMounts": montages,
            "securityContext": c["securityContext"],
            "resources": {"requests": {"cpu": "1", "memory": "2Gi"}, "limits": {"cpu": "8", "memory": "12Gi"}},
        }]}}}}, sys.stdout)' "$job" "$IMAGE@$nouvelle" | k apply -f - > /dev/null
etat=""
for _ in $(seq 120); do
  etat=$(k get job "$job" -o jsonpath='{.status.succeeded}/{.status.failed}')
  [ "$etat" != / ] && break
  sleep 5
done
reponse=$(k logs "job/$job" --tail=1 2> /dev/null || true)
[ "$etat" = 1/ ] || renoncer "${reponse:-la nouvelle version ne répond pas}"
dire "$reponse"

if $essai; then
  dire "essai : tout est prêt, $(joueurs) joueur(s) connecté(s) ; rien n'est changé"
  exit 0
fi

# 4. Personne ne doit jouer.
for ((minute = 0; ; minute++)); do
  # Un serveur qui ne répond pas n'a personne non plus : la mise à jour le relance.
  n=$(joueurs || echo 0)
  [ "$n" = 0 ] && break
  [ "$minute" -lt "$PATIENCE" ] || renoncer "encore $n joueur(s) après $PATIENCE min ; nouvel essai la nuit prochaine"
  sleep 60
done

# 5. Une copie de la partie, hors du volume du serveur.
volume=$(k get pvc state-server-0 -o jsonpath='{.spec.volumeName}')
dossier=$(kubectl get pv "$volume" -o jsonpath='{.spec.hostPath.path}{.spec.local.path}')/instantanes
dernier=$(find "$dossier" -maxdepth 1 -name 'monde-*.lbdf' | sort | tail -n 1)
if [ -n "$dernier" ]; then
  install -d -m 700 "$COPIES"
  cp -p "$dernier" "$COPIES/$(date +%F)-$(basename "$dernier")"
  find "$COPIES" -maxdepth 1 -name '*-monde-*.lbdf' | sort | head -n "-$GARDEES" | xargs -r rm --
fi

# 6. La bascule. Le serveur écrit un dernier instantané en s'arrêtant ; en cas d'échec, Helm remet l'ancienne version, qui
# reprend la même partie.
version=$(helm list -n "$NAMESPACE" -f "^$RELEASE\$" -o json | python3 -c 'import json, sys; print(json.load(sys.stdin)[0]["chart"].removeprefix("game-"))')
debut=$SECONDS
helm upgrade "$RELEASE" "$CHART" --version "$version" -n "$NAMESPACE" --reuse-values \
  --set server.image.digest="$nouvelle" --rollback-on-failure --wait --timeout 10m > /dev/null ||
  renoncer "bascule en échec, ancienne version remise"
until joueurs > /dev/null 2>&1; do
  if [ $((SECONDS - debut)) -ge 600 ]; then
    helm rollback "$RELEASE" -n "$NAMESPACE" --wait --timeout 10m > /dev/null || true
    renoncer "${commit:0:7} ne répond pas après 10 min, ancienne version remise : à regarder"
  fi
  sleep 3
done
# Lu en entier avant de chercher : `grep -q` fermerait le tube au premier trouvé.
journal=$(k logs server-0 -c server)
reprise=$(grep -o 'reprise du tick [0-9]*' <<< "$journal" | head -n 1 || true)
[ -n "$reprise" ] || renoncer "le serveur ${commit:0:7} tourne, mais n'a pas repris la partie : sa copie est dans $COPIES"
annoncer "serveur ${commit:0:7} en ligne, partie gardée ($reprise), $((SECONDS - debut)) s de coupure"
