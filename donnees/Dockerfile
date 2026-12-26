# Serveur de données (H-06) : nginx durci de dhi.io (non root, port 8080),
# sans contenu ni configuration propres : le chart `game` monte la
# configuration (ConfigMap `donnees-nginx`) et les publications (PVC).
# Image republiée sur ghcr.io : le cluster ne s'authentifie pas à dhi.io.
FROM dhi.io/nginx:1.31.11-debian13@sha256:d2c845c6a67a4e9f6b9953d36b39dcdd1bd12d8ca91ab1f416d0e7354341f42e
USER 65532:65532
EXPOSE 8080
