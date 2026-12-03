# Attente du filtrage (H-06) : initContainer des Jobs qui sortent du cluster.
# kube-router ne filtre un pod neuf qu'après quelques dixièmes de seconde
# (mesuré sur srv le 2026-12-03 : 0,1 à 0,5 s) ; pendant ce délai, sa sortie
# est libre. Le script attend que la connexion vers une destination interdite
# soit bloquée, puis rend la main au conteneur du Job.
# busybox durcie de dhi.io, republiée sur ghcr.io : le cluster ne s'authentifie
# pas à dhi.io.
FROM dhi.io/busybox:1.37@sha256:1177ea69ce5fc40f12756366235ded4c3a69d4d9629d73512e5136c9b1b6bd89
COPY --chmod=0555 attendre-filtrage.sh /usr/local/bin/attendre-filtrage
USER 65532:65532
ENTRYPOINT ["/usr/local/bin/attendre-filtrage"]
