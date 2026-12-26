{{- define "workload-policies.labels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end }}

{{/* Name of a policy. Arguments: root, name. */}}
{{- define "workload-policies.name" -}}
{{- $suffix := .root.Values.nameSuffix -}}
{{- printf "%s%s" .name (ternary (printf "-%s" $suffix) "" (ne $suffix "")) -}}
{{- end }}

{{/* The same rules for whatever creates the pods, so that `kubectl apply` already
fails. ReplicaSets are left out: they are made from a Deployment that was
checked, and old ones would stay in the reports. */}}
{{- define "workload-policies.controllers" -}}
autogen:
  podControllers:
    controllers: [daemonsets, deployments, statefulsets, jobs, cronjobs]
{{- end }}

{{/* What to do with a violation. Arguments: mode. */}}
{{- define "workload-policies.actions" -}}
{{- if eq .mode "block" -}}
validationActions: [Deny]
# If Kyverno does not answer, no new pods can start in the checked namespaces.
failurePolicy: Fail
{{- else -}}
validationActions: [Audit, Warn]
# If Kyverno does not answer, everything can start.
failurePolicy: Ignore
{{- end -}}
{{- end }}

{{/* The pods that a policy looks at. Arguments: root. */}}
{{- define "workload-policies.match" -}}
matchConstraints:
  {{- $v := .root.Values }}
  {{- if $v.namespaceSelector }}
  {{- if $v.namespaces }}
  {{- fail "set either namespaces or namespaceSelector, not both" }}
  {{- end }}
  namespaceSelector:
    {{- toYaml $v.namespaceSelector | nindent 4 }}
  {{- else if or $v.namespaces $v.excludedNamespaces }}
  # Select namespaces here and not with a condition on the namespace of the pod:
  # Kyverno would look for it in the pod template of a Deployment, which has none.
  namespaceSelector:
    matchExpressions:
      - key: kubernetes.io/metadata.name
        operator: {{ ternary "In" "NotIn" (gt (len $v.namespaces) 0) }}
        values:
          {{- toYaml (default $v.excludedNamespaces $v.namespaces) | nindent 10 }}
  {{- end }}
  resourceRules:
    - apiGroups: [""]
      apiVersions: ["v1"]
      operations: ["CREATE", "UPDATE"]
      # The second one is for debug containers in a running pod (`kubectl debug`).
      resources: ["pods", "pods/ephemeralcontainers"]
matchConditions:
  # What was there before the policy can still get new labels, be repaired and be
  # deleted. For something new, Kyverno 1.20 sometimes passes an empty old object, not null.
  - name: pod-is-new-or-changed
    expression: "oldObject == null || !has(oldObject.kind) || object.spec != oldObject.spec"
{{- end }}
