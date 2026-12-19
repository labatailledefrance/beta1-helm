# Observabilité : SigNoz

Un exemple de destination pour la télémétrie du serveur (`server.otel` du chart `game`) : [SigNoz](https://signoz.io), installé par son propre chart dans son namespace, à côté des mondes du jeu. Le chart `game` ne dépend de rien ici. Un autre collecteur OpenTelemetry (OTLP HTTP) convient aussi.

```
signoz-values.yaml     valeurs du chart signoz : images par digest, rien envoyé à l'éditeur
entree-signoz.yaml     NetworkPolicies du namespace signoz : seuls les serveurs des mondes joignent le collecteur
sortie-otel.yaml       NetworkPolicy d'un monde : sortie du serveur vers le collecteur
tableaux/              tableaux de bord SigNoz (JSON, format v6)
```

## Installer

```
kubectl create namespace signoz
kubectl apply -n signoz -f observabilite/entree-signoz.yaml
helm install signoz signoz --repo https://charts.signoz.io --version 1.1.2 \
  -n signoz -f observabilite/signoz-values.yaml --wait --timeout 15m
```

SigNoz ne configure son collecteur qu'après la création du premier compte (son organisation) : se connecter une première fois (ci-dessous) et créer le compte d'administration.

Puis, pour chaque monde dont la télémétrie est allumée :

```
kubectl apply -n labatailledefrance -f observabilite/sortie-otel.yaml
helm upgrade game … --reuse-values --set server.otel.actif=true \
  --set-string server.otel.env.OTEL_EXPORTER_OTLP_ENDPOINT=http://signoz-otel-collector.signoz:4318 \
  --set-string server.otel.env.OTEL_RESOURCE_ATTRIBUTES=deployment.environment.name=prod
```

`entree-signoz.yaml` liste les namespaces des mondes (`labatailledefrance`, `labatailledefrance-preprod`) : l'adapter pour un autre.

## Se connecter

SigNoz n'est pas exposé. Avec l'API Kubernetes jointe par un tunnel SSH (`ssh -L 6443:127.0.0.1:6443 …`) :

```
kubectl -n signoz port-forward svc/signoz 8080
```

puis http://127.0.0.1:8080.

## Tableaux de bord

Les fichiers de `tableaux/` sont au format v6 de SigNoz, celui de son API v2 (et de l'outil `signoz_create_dashboard` de son serveur MCP). Avec une clé d'API d'un compte de service de rôle *signoz-editor* (*Settings*, *Service Accounts*) :

```
curl -X POST http://127.0.0.1:8080/api/v2/dashboards -H "SIGNOZ-API-KEY: $(cat cle-signoz)" \
  -H 'Content-Type: application/json' --data-binary @observabilite/tableaux/sante-du-serveur.json
```

Le choix *environnement* en tête filtre sur `deployment.environment.name`. Les panneaux des joueurs et du débit restent vides tant que personne ne s'est connecté.

- `sante-du-serveur.json` : cadence du temps, durée du tick (p50, p99, max) face au budget de 50 ms, retard du monde, phases (durée, cœurs), attente des tâches de fond, joueurs, débit par type de message et par client face à l'objectif de 60 ko/s, pertes, départs, entités, tiles actives, processus, instantanés.

## Rétention

À régler dans SigNoz (*Settings*, *General*) : métriques un an, journaux 30 jours, traces 7 jours.
