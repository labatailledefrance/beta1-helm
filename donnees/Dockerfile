# Serveur de données (H-06) : nginx durci de dhi.io (non root, port 8080),
# sans contenu ni configuration propres : le chart `game` monte la
# configuration (ConfigMap `donnees-nginx`) et les publications (PVC).
# Image republiée sur ghcr.io : le cluster ne s'authentifie pas à dhi.io.
FROM dhi.io/nginx:1.31.10-debian13@sha256:bbef6bfb08a559d6ccfa10a37e107204a6c8d21517c06ea07bdf7aefebde0aa8
USER 65532:65532
EXPOSE 8080
