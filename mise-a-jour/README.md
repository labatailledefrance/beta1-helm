# Mise à jour de nuit

Un exemple pour l'administrateur d'un monde : chaque nuit, le serveur de jeu passe sur la dernière version de [beta1-server](https://github.com/labatailledefrance/beta1-server), **en gardant la partie en cours**. Le chart `game` ne dépend de rien ici.

```
mise-a-jour.sh            vérifie, attend que plus personne ne joue, copie la partie, bascule
mise-a-jour-jeu.service   le lance, sur le nœud du cluster
mise-a-jour-jeu.timer     chaque nuit à minuit
```

Rien n'est installé dans le cluster : une tâche qui y changerait le serveur aurait besoin de droits et d'une sortie vers Internet que les NetworkPolicies ferment.

## Ce qu'il vérifie

Sans nouvelle version, il ne fait rien : pas de redémarrage pour rien. Il renonce, sans rien toucher, si la nouvelle version :

- n'est pas l'image du dernier commit de `main`, signée par la CI pour ce commit (cosign) ;
- parle un autre protocole que la dernière release du [client](https://github.com/labatailledefrance/beta1-client) : les joueurs ne pourraient plus se connecter ;
- remettrait la partie à zéro : autre format d'instantané ou autre contenu du jeu. Il le demande à la nouvelle version elle-même (`--partie-gardee`), sur les instantanés de la partie, en lecture seule.

Ces deux derniers cas restent une décision de l'administrateur : `helm upgrade`, à la main.

Il renonce aussi si le serveur a été réglé à la main, hors de Helm (`kubectl set env`, un montage ajouté) : la bascule effacerait ces réglages, et peut-être la partie, si c'est la saison. Les reprendre d'abord dans les valeurs du chart.

Il attend ensuite que plus personne ne joue (deux heures au plus, sinon ce sera la nuit suivante), copie le dernier instantané hors du volume du serveur, et bascule. Si le nouveau serveur ne démarre pas, l'ancien est remis.

## Installer

Sur le nœud, avec `helm`, `kubectl`, `python3`, `curl` et [cosign ≥ 3](https://github.com/sigstore/cosign/releases) :

```
install -m 755 mise-a-jour/mise-a-jour.sh /usr/local/sbin/mise-a-jour-jeu
install -m 644 mise-a-jour/mise-a-jour-jeu.{service,timer} /etc/systemd/system/
mise-a-jour-jeu --essai
systemctl daemon-reload
systemctl enable --now mise-a-jour-jeu.timer
```

`--essai` fait toutes les vérifications et dit ce qui se passerait, sans rien redémarrer. `systemctl start mise-a-jour-jeu` met à jour tout de suite ; `journalctl -u mise-a-jour-jeu` dit ce qu'il a fait.

Réglages facultatifs, dans `/etc/labatailledefrance/mise-a-jour.env` (droits 600) :

| Variable | Rôle | Défaut |
|---|---|---|
| `WEBHOOK` | webhook Discord où dire ce qui s'est passé | aucun |
| `PATIENCE` | attente au plus que les joueurs partent, en minutes | `120` |
| `COPIES`, `GARDEES` | dossier des copies de la partie, et nombre gardé | `/var/lib/labatailledefrance/copies`, `14` |
| `HOTE`, `NAMESPACE`, `RELEASE` | nom d'hôte, namespace et release du monde | `srv.labatailledefrance.fr`, `labatailledefrance`, `game` |
| `COSIGN` | chemin de cosign | `cosign` |
