{{- define "game.labels" -}}
app.kubernetes.io/part-of: la-bataille-de-france
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end -}}

{{/*
Labels des pods : sans la version du chart. Elle changerait le gabarit du
pod à chaque version, donc redémarrerait le serveur et remettrait le monde à
zéro (H-01) même sans changement de son image.
*/}}
{{- define "game.podLabels" -}}
app.kubernetes.io/part-of: la-bataille-de-france
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "game.image" -}}
{{- $d := required "le digest de l'image est obligatoire (sha256:…)" .image.digest -}}
{{- if not (regexMatch "^sha256:[0-9a-f]{64}$" $d) -}}
{{- fail (printf "digest invalide : %s" $d) -}}
{{- end -}}
{{ .image.repository }}@{{ $d }}
{{- end -}}

{{/* Identifiants des publications, adressées par leurs entrées (H-06) : le
digest de l'image fixe le manifeste et le code ; les zones, l'étendue ; sans
marées, c'est une autre publication. */}}
{{- define "game.publication.tiles" -}}
{{- $d := include "game.image" .Values.datachain -}}
{{- $cle := printf "%s|%s" $d (join "," .Values.datachain.zones) -}}
{{- if not .Values.datachain.marees -}}
{{- $cle = printf "%s|sans-marees" $cle -}}
{{- end -}}
{{- $cle | sha256sum | trunc 16 -}}
{{- end -}}

{{/* Les assets des mods de l'opérateur en font partie : la liste, dans l'ordre, et
la révision que l'opérateur change avec leurs fichiers, que le chart ne lit pas. */}}
{{- define "game.publication.assets" -}}
{{- $cle := include "game.image" .Values.assets -}}
{{- if include "game.mods.operateur" . | fromJsonArray -}}
{{- $cle = printf "%s|%s|%v" $cle (join "," .Values.mods.liste) .Values.mods.revision -}}
{{- end -}}
{{- $cle | sha256sum | trunc 16 -}}
{{- end -}}

{{/* Mods de l'opérateur (F-03) : ceux de mods.liste sauf `base`, livré dans
l'image du serveur ; rendus en JSON (fromJsonArray). La liste est vérifiée
ici (identifiants de beta1-common, doublons) : un identifiant sert de subPath. */}}
{{- define "game.mods.operateur" -}}
{{- $liste := .Values.mods.liste -}}
{{- if not $liste -}}
{{- fail "mods.liste : au moins un mod (base pour la partie officielle)" -}}
{{- end -}}
{{- range $liste -}}
{{- if not (regexMatch "^[a-z][a-z0-9]*(-[a-z0-9]+)*$" .) -}}
{{- fail (printf "mods.liste : identifiant invalide « %s » (minuscules ASCII, chiffres et tirets)" .) -}}
{{- end -}}
{{- end -}}
{{- if ne (len (uniq $liste)) (len $liste) -}}
{{- fail (printf "mods.liste : mod listé deux fois (%s)" (join ", " $liste)) -}}
{{- end -}}
{{- without $liste "base" | toJson -}}
{{- end -}}

{{/* Attente de chaque mod de l'opérateur (initContainers) : son dossier dans la PVC
« mods », copié à part puis renommé (README), contient mod.toml. */}}
{{- define "game.attendreMods" -}}
{{- range $i, $id := include "game.mods.operateur" . | fromJsonArray -}}
{{- if $i }}{{ "\n" }}{{ end -}}
{{- include "game.attendre" (dict "racine" $ "nom" (printf "mod-%d" $i) "volume" "mods" "point" "/operateur" "fichier" (printf "/operateur/%s/mod.toml" $id)) -}}
{{- end -}}
{{- end -}}

{{/* Image des attentes : celle des assets, ou celle d'`attente.image`. Elle est dans le gabarit du pod du serveur : sans
valeur à part, publier d'autres assets le redémarrerait. */}}
{{- define "game.image.attente" -}}
{{- $digest := ((.Values.attente).image).digest | default .Values.assets.image.digest -}}
{{- include "game.image" (dict "image" (dict "repository" .Values.assets.image.repository "digest" $digest)) -}}
{{- end -}}

{{/* Attente d'une publication complète (initContainer) : `assets attendre`. */}}
{{- define "game.attendre" -}}
- name: attendre-{{ .nom }}
  image: {{ include "game.image.attente" .racine }}
  args: ["attendre", "--fichier", {{ .fichier | quote }}]
  securityContext:
    allowPrivilegeEscalation: false
    readOnlyRootFilesystem: true
    capabilities: { drop: [ALL] }
  resources:
    requests: { cpu: 10m, memory: 16Mi }
    limits: { cpu: 100m, memory: 64Mi }
  volumeMounts:
    - { name: {{ .volume }}, mountPath: {{ .point }}, readOnly: true }
{{- end -}}

{{/* Contexte de sécurité commun : non root, sans privilèges, racine en lecture seule. */}}
{{- define "game.podSecurity" -}}
automountServiceAccountToken: false
enableServiceLinks: false
securityContext:
  runAsNonRoot: true
  runAsUser: 65532
  runAsGroup: 65532
  fsGroup: 65532
  seccompProfile: { type: RuntimeDefault }
{{- with .Values.imagePullSecret }}
imagePullSecrets:
  - name: {{ . }}
{{- end }}
{{- end -}}

{{/*
Attente du filtrage (H-06) : initContainer des pods qui sortent du cluster.
kube-router ne filtre un pod neuf qu'après quelques dixièmes de seconde ; le
conteneur du Job ne démarre qu'une fois la NetworkPolicy appliquée.
*/}}
{{- define "game.attenteFiltrage" -}}
{{- if .Values.filtrage.actif -}}
initContainers:
  {{- include "game.attenteFiltrage.conteneur" . | nindent 2 }}
{{- end }}
{{- end -}}

{{- define "game.attenteFiltrage.conteneur" -}}
- name: attente-filtrage
  image: {{ include "game.image" .Values.filtrage }}
  env:
    - { name: DELAI, value: {{ .Values.filtrage.delai | quote }} }
  {{- include "game.containerSecurity" . | nindent 2 }}
  resources:
    requests: { cpu: 10m, memory: 8Mi }
    limits: { cpu: 100m, memory: 32Mi }
{{- end -}}
{{- define "game.containerSecurity" -}}
securityContext:
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: true
  capabilities: { drop: [ALL] }
{{- end -}}
