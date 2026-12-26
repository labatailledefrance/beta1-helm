# Observabilité : SigNoz

Un exemple de destination pour la télémétrie du serveur (`server.otel` du chart `game`) : [SigNoz](https://signoz.io), installé par son propre chart dans son namespace, à côté des mondes du jeu. Le chart `game` ne dépend de rien ici. Un autre collecteur OpenTelemetry (OTLP HTTP) convient aussi.

```
signoz-values.yaml     valeurs du chart signoz : images par digest, rien envoyé à l'éditeur
entree-signoz.yaml     NetworkPolicies du namespace signoz : seuls les serveurs des mondes joignent le collecteur
exposition-signoz.yaml Traefik : interface en HTTPS (Let's Encrypt), débit limité, collecteur fermé
sortie-otel.yaml       NetworkPolicy d'un monde : sortie du serveur vers le collecteur
tableaux/              tableaux de bord SigNoz (JSON, format v6)
```

## Installer

Le compte d'administration (root) est tenu par la configuration de SigNoz, réappliquée à chaque démarrage : son adresse, son organisation (identifiant et nom) sont dans `signoz-values.yaml`, à adapter ; son mot de passe dans un Secret créé à la main (12 caractères au moins, majuscule, minuscule, chiffre et symbole) :

```
kubectl create namespace signoz
kubectl -n signoz create secret generic signoz-root --from-file=SIGNOZ_USER_ROOT_PASSWORD=mot-de-passe
kubectl apply -n signoz -f observabilite/entree-signoz.yaml
helm install signoz signoz --repo https://charts.signoz.io --version 1.1.2 \
  -n signoz -f observabilite/signoz-values.yaml --wait --timeout 15m
kubectl apply -n signoz -f observabilite/exposition-signoz.yaml
```

Changer le mot de passe : remplacer le Secret, puis `kubectl -n signoz rollout restart statefulset signoz`. SigNoz refuse de le changer par son interface ou son API.

Puis, pour chaque monde dont la télémétrie est allumée :

```
kubectl apply -n labatailledefrance -f observabilite/sortie-otel.yaml
helm upgrade game … --reuse-values --set server.otel.actif=true \
  --set-string server.otel.env.OTEL_EXPORTER_OTLP_ENDPOINT=http://signoz-otel-collector.signoz:4318 \
  --set-string server.otel.env.OTEL_RESOURCE_ATTRIBUTES=deployment.environment.name=prod
```

`entree-signoz.yaml` liste les namespaces des mondes (`labatailledefrance`) : l'adapter pour un autre.

## Se connecter

https://signoz.labatailledefrance.fr (l'hôte est dans `exposition-signoz.yaml` et `signoz-values.yaml`). Seule l'interface est exposée : Traefik limite le débit par adresse IP, plus serré sur la connexion. Sans exposition, `kubectl -n signoz port-forward svc/signoz 8080`, puis http://127.0.0.1:8080.

## Tableaux de bord

Les fichiers de `tableaux/` sont au format v6 de SigNoz, celui de son API v2 (et de l'outil `signoz_create_dashboard` de son serveur MCP). Avec une clé d'API d'un compte de service de rôle *signoz-editor* (*Settings*, *Service Accounts*) :

```
for t in sante-du-serveur monde economie; do
  curl -X POST https://signoz.labatailledefrance.fr/api/v2/dashboards -H "SIGNOZ-API-KEY: $(cat cle-signoz)" \
    -H 'Content-Type: application/json' --data-binary @observabilite/tableaux/$t.json
done
```

Le choix *environnement* en tête filtre sur `deployment.environment.name`. Les panneaux des joueurs et du débit restent vides tant que personne ne s'est connecté.

- `sante-du-serveur.json` : cadence du temps, durée du tick (p50, p99, max) face au budget de 50 ms, retard du monde, phases (durée, cœurs), attente des tâches de fond, joueurs, débit par type de message et par client face à l'objectif de 60 ko/s, pertes, départs, entités, tiles actives, processus, instantanés.
- `monde.json` : zombies par état, éliminés, communes, corps, unités, colons, alertes, feu.
- `economie.json` : stocks des dépôts, constructions, usines, centrales, calculs de fond en cours, âge des prévisions météo.

## Chercher dans le journal

Chaque ligne porte le tick (`lbdf.tick`). Le numéro de l'entité dont elle parle est dans le champ `numero` : `numero = 1234` donne la vie d'une unité, d'un aéronef, d'un navire, d'un train ou d'une construction. Un joueur y a un pseudonyme (`joueur`), différent chaque jour ; jamais une adresse. Le domaine est dans `scope_name` (`beta1_server::sante`). Pour en dire plus sur l'un d'eux, sans redémarrer : `server.journal.filtre` ([README du chart](../README.md#journal)).

## Rétention

À régler dans SigNoz (*Settings*, *General*) : métriques un an, journaux 30 jours, traces 7 jours.
