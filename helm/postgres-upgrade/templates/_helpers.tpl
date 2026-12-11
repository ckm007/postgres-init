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
Settings of one database: databaseDefaults overridden by databases.<key>, with its lines of upgradeCsv, as YAML.
Usage: include "postgres-upgrade.database" (dict "key" $dbKey "root" $) | fromYaml

resourceName is db-<database>-<kind>-<hash>, so that the Jobs can be told apart by name. <kind> is plan for a
check-only run (planOnly), and otherwise the action of the database's lines in upgradeCsv: upgrade or rollback. (A
database's lines all have the same action; the Job fails before touching the database if they don't.)
It ends in a hash of these settings. Changing a database's settings therefore creates a new Job (a Job can't be
changed in place), and a helm upgrade doesn't run the other databases' Jobs again.
*/}}
{{- define "postgres-upgrade.database" -}}
{{- $db := mustMergeOverwrite (deepCopy .root.Values.databaseDefaults) (deepCopy (index .root.Values.databases .key)) -}}
{{- $_ := set $db "scriptsDir" (default .key $db.scriptsDir) -}}
{{- if not (hasKey $db "enabled") -}}
{{- $_ := set $db "enabled" true -}}
{{- end -}}
{{- if not $db.repoUrl -}}
{{- fail (printf "databases.%s.repoUrl is required" .key) -}}
{{- end -}}
{{- $lines := list -}}
{{- range splitList "\n" .root.Values.upgradeCsv -}}
{{- $line := . | nospace -}}
{{- if eq (first (splitList "," $line)) $db.scriptsDir -}}
{{- $lines = append $lines $line -}}
{{- end -}}
{{- end -}}
{{- $_ := set $db "upgradeCsv" (join "\n" $lines) -}}
{{- $_ := set $db "planOnly" .root.Values.planOnly -}}
{{- if .root.Values.planRun -}}
{{- $_ := set $db "planRun" (toString .root.Values.planRun) -}}
{{- end -}}
{{- $kind := "upgrade" -}}
{{- if eq (toString $db.planOnly) "true" -}}
{{- $kind = "plan" -}}
{{- else if and $lines (eq (last (splitList "," (first $lines))) "rollback") -}}
{{- $kind = "rollback" -}}
{{- end -}}
{{- $_ := set $db "resourceName" (printf "db-%s-%s-%s" (.key | replace "_" "-") $kind (toJson $db | sha256sum | trunc 8)) -}}
{{- toYaml $db -}}
{{- end }}

{{/*
Fails if upgradeCsv has a line for a database that isn't under databases, so that no line is silently ignored.
*/}}
{{- define "postgres-upgrade.checkCsv" -}}
{{- $known := list -}}
{{- range $key, $db := .Values.databases -}}
{{- $known = append $known (default $key $db.scriptsDir) -}}
{{- end -}}
{{- range splitList "\n" .Values.upgradeCsv -}}
{{- $line := . | nospace -}}
{{- if and $line (not (has (first (splitList "," $line)) $known)) -}}
{{- fail (printf "upgradeCsv: no such database in values.yaml: %s" $line) -}}
{{- end -}}
{{- end -}}
{{- end }}
