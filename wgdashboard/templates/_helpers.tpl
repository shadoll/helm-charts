{{- define "wgdashboard.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "wgdashboard.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "wgdashboard.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "wgdashboard.labels" -}}
helm.sh/chart: {{ include "wgdashboard.chart" . }}
{{ include "wgdashboard.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "wgdashboard.selectorLabels" -}}
app.kubernetes.io/name: {{ include "wgdashboard.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "wgdashboard.image" -}}
{{- printf "%s:%s" .Values.image.repository (default .Chart.AppVersion .Values.image.tag) }}
{{- end }}

{{/* The volume source of a persistence entry. Argument: dict "root" . "key" "data" "suffix" "data" */}}
{{- define "wgdashboard.volumeSource" -}}
{{- $p := index .root.Values.persistence .key -}}
{{- if eq $p.type "hostPath" }}
hostPath:
  path: {{ $p.hostPath }}
  type: DirectoryOrCreate
{{- else }}
persistentVolumeClaim:
  claimName: {{ default (printf "%s-%s" (include "wgdashboard.fullname" .root) .suffix) $p.existingClaim }}
{{- end }}
{{- end }}
