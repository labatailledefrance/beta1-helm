# Redémarrage et mise à jour de nuit

Un exemple pour l'administrateur d'un monde : chaque nuit à minuit, le serveur de jeu redémarre **en gardant la partie en cours**, et passe au même moment sur la dernière version de [beta1-server](https://github.com/labatailledefrance/beta1-server) s'il y en a une. Le chart `game` ne dépend de rien ici.

```
mise-a-jour.sh            cherche une nouvelle version, copie la partie, redémarre le serveur
mise-a-jour-jeu.service   le lance, sur le nœud du cluster, avec l'heure de la coupure (`--a 00:00`)
mise-a-jour-jeu.timer     chaque nuit à 23 h 45, le temps de tout préparer avant minuit
```

Rien n'est installé dans le cluster : une tâche qui y changerait le serveur aurait besoin de droits et d'une sortie vers Internet que les NetworkPolicies ferment.

## Ce qu'il fait

**Le serveur redémarre toujours**, que des joueurs soient connectés ou non, et qu'il y ait ou non une nouvelle version. La coupure dure le temps du démarrage, environ une minute et demie : tout le reste est fait avant. Il copie d'abord le dernier instantané hors du volume du serveur, et vérifie à la fin que la partie a repris.

Le serveur redémarre sur la **même version** si la nouvelle :

- n'est pas l'image du dernier commit de `main`, signée par la CI pour ce commit (cosign) ;
- effacerait des réglages posés à la main, hors de Helm (`kubectl set env`, un montage ajouté), et peut-être la partie, si c'est la saison : les reprendre d'abord dans les valeurs du chart ;
- parle un autre protocole que la dernière release du [client](https://github.com/labatailledefrance/beta1-client) : les joueurs ne pourraient plus se connecter ;
- remettrait la partie à zéro : autre format d'instantané ou autre contenu du jeu. Il le demande à la nouvelle version elle-même (`--partie-gardee`), sur les instantanés de la partie, en lecture seule.

Ces deux derniers cas restent une décision de l'administrateur : `helm upgrade`, à la main. Si la nouvelle version ne démarre pas, l'ancienne est remise.

## Installer

Sur le nœud, avec `helm`, `kubectl`, `python3`, `curl` et [cosign ≥ 3](https://github.com/sigstore/cosign/releases) :

```
install -m 755 mise-a-jour/mise-a-jour.sh /usr/local/sbin/mise-a-jour-jeu
install -m 644 mise-a-jour/mise-a-jour-jeu.{service,timer} /etc/systemd/system/
mise-a-jour-jeu --essai
systemctl daemon-reload
systemctl enable --now mise-a-jour-jeu.timer
```

`--essai` fait toutes les vérifications et dit ce qui se passerait, sans rien redémarrer. Sans option, `mise-a-jour-jeu` redémarre tout de suite ; `journalctl -u mise-a-jour-jeu` dit ce qu'il a fait.

Réglages facultatifs, dans `/etc/labatailledefrance/mise-a-jour.env` (droits 600) :

| Variable | Rôle | Défaut |
|---|---|---|
| `WEBHOOK` | webhook Discord où dire ce qui s'est passé | aucun |
| `COPIES`, `GARDEES` | dossier des copies de la partie, et nombre gardé | `/var/lib/labatailledefrance/copies`, `14` |
| `HOTE`, `NAMESPACE`, `RELEASE` | nom d'hôte, namespace et release du monde | `srv.labatailledefrance.fr`, `labatailledefrance`, `game` |
| `COSIGN` | chemin de cosign | `cosign` |
