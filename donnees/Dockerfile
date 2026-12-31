# Serveur de données (H-06) : nginx durci de dhi.io (non root, port 8080),
# sans contenu ni configuration propres : le chart `game` monte la
# configuration (ConfigMap `donnees-nginx`) et les publications (PVC).
# Image republiée sur ghcr.io : le cluster ne s'authentifie pas à dhi.io.
FROM dhi.io/nginx:1.31.11-debian13@sha256:f235566d2eb6003eb7f9bc127330d2b552b04ece8a2de01e1b00e48ade9c20eb
USER 65532:65532
EXPOSE 8080
