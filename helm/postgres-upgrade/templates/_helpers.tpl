{{/*
Expand the name of the chart.
*/}}
{{- define "postgres-upgrade.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "postgres-upgrade.fullname" -}}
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

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "postgres-upgrade.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "postgres-upgrade.labels" -}}
helm.sh/chart: {{ include "postgres-upgrade.chart" . }}
{{ include "postgres-upgrade.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "postgres-upgrade.selectorLabels" -}}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Create the name of the service account to use
*/}}
{{- define "postgres-upgrade.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "postgres-upgrade.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/*
Settings of one database: databaseDefaults overridden by databases.<key>, checked, as YAML.
Usage: include "postgres-upgrade.database" (dict "key" $dbKey "root" $) | fromYaml

resourceName ends in a hash of these settings. Changing a database's settings therefore creates a new
Job (a Job can't be changed in place), and a helm upgrade doesn't run the other databases' Jobs again.
*/}}
{{- define "postgres-upgrade.database" -}}
{{- $db := mustMergeOverwrite (deepCopy .root.Values.databaseDefaults) (deepCopy (index .root.Values.databases .key)) -}}
{{- $_ := set $db "scriptsDir" (default .key $db.scriptsDir) -}}
{{- range list "currentVersion" "targetVersion" "repoUrl" "branch" -}}
{{- if not (index $db .) -}}
{{- fail (printf "databases.%s.%s is required when the database is enabled" $.key .) -}}
{{- end -}}
{{- end -}}
{{- $_ := set $db "action" (default "upgrade" $db.action) -}}
{{- if not (has $db.action (list "upgrade" "rollback")) -}}
{{- fail (printf "databases.%s.action must be upgrade or rollback" .key) -}}
{{- end -}}
{{- $_ := set $db "resourceName" (printf "db-%s-upgrade-%s" (.key | replace "_" "-") (toJson $db | sha256sum | trunc 8)) -}}
{{- toYaml $db -}}
{{- end }}
