#!/usr/bin/env bash
# Redémarre le serveur de jeu en gardant la partie en cours, et le met à jour au passage s'il y a une nouvelle version :
# la dernière image signée de `main`.
#
#   mise-a-jour.sh              redémarre tout de suite
#   mise-a-jour.sh --a 00:00    prépare tout, puis coupe à cette heure
#   mise-a-jour.sh --essai      vérifie tout, dit ce qu'il ferait, ne redémarre rien
#
# Le serveur redémarre toujours, joueurs connectés ou non. Il garde sa version si la nouvelle :
#   - n'est pas signée par la CI de beta1-server, au commit de tête de `main` ;
#   - effacerait des réglages posés à la main, hors de Helm ;
#   - parle un autre protocole que la dernière release du client : plus personne ne pourrait jouer ;
#   - remettrait la partie à zéro (`beta1-server --partie-gardee`).
# Réglages : variables d'environnement ci-dessous.
set -euo pipefail

export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"
NAMESPACE="${NAMESPACE:-labatailledefrance}"
RELEASE="${RELEASE:-game}"
HOTE="${HOTE:-srv.labatailledefrance.fr}"
COSIGN="${COSIGN:-cosign}"
# Copie du dernier instantané avant chaque coupure ; les plus récentes sont gardées.
COPIES="${COPIES:-/var/lib/labatailledefrance/copies}"
GARDEES="${GARDEES:-14}"
# Webhook Discord où dire ce qui s'est passé ; vide : le journal seulement.
WEBHOOK="${WEBHOOK:-}"

ORG=labatailledefrance
IMAGE=ghcr.io/$ORG/beta1-server
CHART=oci://ghcr.io/$ORG/charts/game

dire() { echo "$*" >&2; }
annoncer() {
  dire "$*"
  if [ -n "$WEBHOOK" ]; then
    python3 -c 'import json, sys; print(json.dumps({"content": sys.argv[1], "allowed_mentions": {"parse": []}}))' \
      "Serveur de jeu : $*" |
      curl -fsS -m 20 -H 'Content-Type: application/json' -d @- "$WEBHOOK" > /dev/null || dire "annonce non envoyée"
  fi
}
k() { kubectl -n "$NAMESPACE" "$@"; }
# Champ d'un objet JSON lu sur l'entrée, par son chemin : champ partie zombies elimines
champ() { python3 -c 'import functools, json, sys; print(functools.reduce(lambda o, c: o[c], sys.argv[1:], json.load(sys.stdin)))' "$@"; }
joueurs() { curl -fsS -m 10 "https://$HOTE/etat" | champ joueurs; }
# Tag de beta1-common qu'un dépôt épingle à une version : le protocole en dépend.
commun() {
  curl -fsS -m 30 "https://raw.githubusercontent.com/$ORG/$1/$2/Cargo.toml" |
    sed -n 's/^beta1-common = .*tag = "\([^"]*\)".*/\1/p'
}
# StatefulSet du serveur tel que la release Helm le décrit, et réglages d'un StatefulSet lu sur l'entrée, un par ligne.
selon_helm() {
  helm get manifest "$RELEASE" -n "$NAMESPACE" | python3 -c '
import re, sys
for objet in re.split(r"^---$", sys.stdin.read(), flags=re.M):
    if re.search(r"^kind: StatefulSet$", objet, re.M) and re.search(r"^  name: server$", objet, re.M):
        print(objet)' | kubectl create --dry-run=client -o json -f -
}
reglages() {
  python3 -c '
import json, sys
c = json.load(sys.stdin)["spec"]["template"]["spec"]["containers"][0]
print(*sorted("option " + x for x in c.get("args", [])), sep="\n")
print(*sorted("variable " + e["name"] + "=" + str(e.get("value", "")) for e in c["env"]), sep="\n")
print(*sorted("montage " + m["mountPath"] for m in c["volumeMounts"]), sep="\n")'
}
# Job qui demande à une image si elle garderait la partie, d'après le StatefulSet du serveur lu sur l'entrée.
job_partie_gardee() {
  python3 -c '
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
        }]}}}}, sys.stdout)' "$@"
}

# Cherche la version à installer. Seule réponse sur la sortie standard : « <digest> <commit> », ou « - <raison> » s'il faut
# garder celle qui tourne.
garder() {
  echo "- $*"
  exit 0
}
chercher() {
  local commit jeton nouvelle actuelle de_helm en_place a_la_main client du_serveur du_client job etat reponse
  # 1. La dernière version : l'image du commit de tête de main, signée par la CI pour ce commit.
  commit=$(curl -fsS -m 30 -H 'Accept: application/vnd.github.sha' "https://api.github.com/repos/$ORG/beta1-server/commits/main")
  [[ $commit =~ ^[0-9a-f]{40}$ ]] || garder "commit de tête illisible"
  jeton=$(curl -fsS -m 30 "https://ghcr.io/token?scope=repository:$ORG/beta1-server:pull" | champ token)
  nouvelle=$(curl -fsSI -m 30 -H "Authorization: Bearer $jeton" -H 'Accept: application/vnd.oci.image.index.v1+json' \
    "https://ghcr.io/v2/$ORG/beta1-server/manifests/sha-$commit" 2> /dev/null |
    tr -d '\r' | sed -n 's/^docker-content-digest: //Ip') || true
  [[ $nouvelle =~ ^sha256:[0-9a-f]{64}$ ]] || garder "l'image de ${commit:0:7} n'est pas publiée (CI en cours ou en échec)"
  actuelle=$(k get statefulset server -o jsonpath='{.spec.template.spec.containers[0].image}')
  [ "$actuelle" != "$IMAGE@$nouvelle" ] || garder "${commit:0:7} est déjà la dernière"
  "$COSIGN" verify "$IMAGE@$nouvelle" --certificate-oidc-issuer https://token.actions.githubusercontent.com \
    --certificate-identity-regexp "^https://github\.com/$ORG/\.github/\.github/workflows/image\.yml@.+\$" \
    --certificate-github-workflow-repository "$ORG/beta1-server" --certificate-github-workflow-ref refs/heads/main \
    --certificate-github-workflow-sha "$commit" > /dev/null 2>&1 || garder "signature de ${commit:0:7} refusée"
  dire "nouvelle version : ${commit:0:7}, $nouvelle, signature bonne"

  # 2. Le serveur qui tourne est-il celui que Helm décrit ? Un réglage posé à la main (`kubectl set env`…) disparaîtrait à
  # la mise à jour : la saison, par exemple, et la partie avec elle.
  de_helm=$(selon_helm | reglages)
  en_place=$(k get statefulset server -o json | reglages)
  a_la_main=$(diff <(echo "$de_helm") <(echo "$en_place") | sed -n 's/^[<>] //p' | cut -d= -f1 | sort -u | paste -sd, || true)
  [ -z "$a_la_main" ] || garder "serveur réglé à la main, hors de Helm ($a_la_main) : à reprendre d'abord dans les valeurs du chart"

  # 3. Les joueurs pourront-ils encore se connecter ?
  client=$(curl -fsSL -m 30 -o /dev/null -w '%{url_effective}' "https://github.com/$ORG/beta1-client/releases/latest")
  client=${client##*/}
  du_serveur=$(commun beta1-server "$commit")
  du_client=$(commun beta1-client "$client")
  [ -n "$du_serveur" ] && [ -n "$du_client" ] || garder "protocole illisible"
  [ "$du_serveur" = "$du_client" ] ||
    garder "${commit:0:7} parle le protocole $du_serveur, le client $client le $du_client : il faut d'abord une release du client"
  dire "protocole $du_serveur, celui du client $client"

  # 4. La partie serait-elle gardée ? Demandé à la nouvelle version, sur les vrais instantanés, en lecture seule. Son image
  # est tirée du même coup : la coupure n'attendra pas le téléchargement.
  job="partie-gardee-${nouvelle:7:8}"
  k delete job "$job" --ignore-not-found > /dev/null
  k get statefulset server -o json | job_partie_gardee "$job" "$IMAGE@$nouvelle" | k apply -f - > /dev/null
  etat=""
  for _ in $(seq 120); do
    etat=$(k get job "$job" -o jsonpath='{.status.succeeded}/{.status.failed}')
    [ "$etat" != / ] && break
    sleep 5
  done
  reponse=$(k logs "job/$job" --tail=1 2> /dev/null || true)
  [ "$etat" = 1/ ] || garder "${reponse:-${commit:0:7} ne répond pas}"
  dire "$reponse"
  echo "$nouvelle $commit"
}

essai=false heure=""
case "${1:-}" in
  "") ;;
  --essai) essai=true ;;
  --a) heure="${2:?heure attendue, par exemple 00:00}" ;;
  # Interne : la recherche seule, dans son propre processus.
  --chercher)
    chercher
    exit 0
    ;;
  *)
    dire "option inconnue : $1"
    exit 2
    ;;
esac

# L'heure se lit avant de préparer : si elle passe entre-temps, la coupure n'attend pas le lendemain.
if [ -n "$heure" ]; then
  coupure=$(date -d "$heure" +%s)
  [ "$coupure" -ge "$(date +%s)" ] || coupure=$(date -d "tomorrow $heure" +%s)
fi

# Dans un autre processus : quoi qu'il arrive à la recherche, le serveur redémarre.
choix=$(bash "$0" --chercher) || choix="- recherche d'une nouvelle version en échec"
read -r nouvelle suite <<< "$choix"
if [ "$nouvelle" = - ]; then
  nouvelle="" bilan="même version, $suite"
else
  bilan="nouvelle version, ${suite:0:7}"
fi

if $essai; then
  dire "essai : le serveur redémarrerait ($bilan), $(joueurs) joueur(s) connecté(s) ; rien n'est changé"
  exit 0
fi
if [ -n "$heure" ]; then
  attente=$((coupure - $(date +%s)))
  dire "$bilan ; coupure à $heure"
  [ "$attente" -le 0 ] || sleep "$attente"
fi

# Une copie de la partie, hors du volume du serveur. Sans elle, le serveur redémarre quand même : la partie est chez lui.
copier() {
  local volume dossier dernier
  volume=$(k get pvc state-server-0 -o jsonpath='{.spec.volumeName}') &&
    dossier=$(kubectl get pv "$volume" -o jsonpath='{.spec.hostPath.path}{.spec.local.path}')/instantanes &&
    dernier=$(find "$dossier" -maxdepth 1 -name 'monde-*.lbdf' | sort | tail -n 1) && [ -n "$dernier" ] &&
    install -d -m 700 "$COPIES" && cp -p "$dernier" "$COPIES/$(date +%F)-$(basename "$dernier")" &&
    find "$COPIES" -maxdepth 1 -name '*-monde-*.lbdf' | sort | head -n "-$GARDEES" | xargs -r rm --
}
copier || dire "partie non copiée"

# La coupure. Le serveur écrit un dernier instantané en s'arrêtant, que le suivant reprend.
pod() { k get pod server-0 -o jsonpath='{.metadata.uid}' 2> /dev/null || true; }
avant=$(pod)
debut=$SECONDS
# En cas d'échec, Helm remet l'ancienne version, qui reprend la même partie.
mettre_a_jour() {
  local version
  version=$(helm list -n "$NAMESPACE" -f "^$RELEASE\$" -o json | python3 -c 'import json, sys; print(json.load(sys.stdin)[0]["chart"].removeprefix("game-"))') &&
    helm upgrade "$RELEASE" "$CHART" --version "$version" -n "$NAMESPACE" --reuse-values \
      --set server.image.digest="$nouvelle" --rollback-on-failure --wait --timeout 10m > /dev/null
}
if [ -n "$nouvelle" ] && ! mettre_a_jour; then
  bilan="même version, mise à jour vers ${suite:0:7} en échec : à regarder"
fi
# Le pod n'a pas été remplacé : le StatefulSet en refait un aussitôt, de la même version.
if [ -n "$avant" ] && [ "$(pod)" = "$avant" ]; then
  k delete pod server-0 --wait --timeout=180s > /dev/null
fi
until joueurs > /dev/null 2>&1; do
  if [ $((SECONDS - debut)) -ge 900 ]; then
    annoncer "ne répond pas après 15 min ($bilan) : à regarder, la copie de la partie est dans $COPIES"
    exit 1
  fi
  sleep 3
done
# Lu en entier avant de chercher : `grep -q` fermerait le tube au premier trouvé.
journal=$(k logs server-0 -c server)
reprise=$(grep -o 'reprise du tick [0-9]*' <<< "$journal" | head -n 1 || true)
if [ -z "$reprise" ]; then
  annoncer "redémarré ($bilan), mais sans reprendre la partie : sa copie est dans $COPIES"
  exit 1
fi
annoncer "redémarré ($bilan), partie gardée ($reprise), $((SECONDS - debut)) s de coupure"
