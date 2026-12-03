#!/bin/sh
# Attend que la NetworkPolicy du pod soit appliquée : l'API Kubernetes
# (adresse de service privée, interdite aux Jobs) doit cesser de répondre.
# Sort en erreur si le filtrage n'arrive pas avant le délai : le Job ne tourne
# jamais sans filtrage (il est relancé par son backoffLimit).
set -eu
cible="${CIBLE_HOTE:-${KUBERNETES_SERVICE_HOST:?}}"
port="${CIBLE_PORT:-${KUBERNETES_SERVICE_PORT:-443}}"
delai="${DELAI:-60}"
debut=$(cut -d' ' -f1 /proc/uptime)
while :; do
  if ! nc -w 1 "$cible" "$port" </dev/null >/dev/null 2>&1; then
    fin=$(cut -d' ' -f1 /proc/uptime)
    echo "filtrage appliqué ($cible:$port bloqué) après $(awk "BEGIN { printf \"%.2f\", $fin - $debut }") s"
    exit 0
  fi
  maintenant=$(cut -d' ' -f1 /proc/uptime)
  if awk "BEGIN { exit !($maintenant - $debut > $delai) }"; then
    echo "pas de filtrage après $delai s : $cible:$port toujours joignable" >&2
    exit 1
  fi
  sleep 0.05
done
