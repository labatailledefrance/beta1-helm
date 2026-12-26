# Attente du filtrage (H-06) : initContainer des Jobs qui sortent du cluster.
# kube-router ne filtre un pod neuf qu'après quelques dixièmes de seconde
# (mesuré sur srv le 2026-12-03 : 0,1 à 0,5 s) ; pendant ce délai, sa sortie
# est libre. Le script attend que la connexion vers une destination interdite
# soit bloquée, puis rend la main au conteneur du Job.
# busybox durcie de dhi.io, republiée sur ghcr.io : le cluster ne s'authentifie
# pas à dhi.io.
FROM dhi.io/busybox:1.37@sha256:b20f1a068c4134ec2358701edb122e6634a452883acd11ebaf71c40714e966d6
COPY --chmod=0555 attendre-filtrage.sh /usr/local/bin/attendre-filtrage
USER 65532:65532
ENTRYPOINT ["/usr/local/bin/attendre-filtrage"]
