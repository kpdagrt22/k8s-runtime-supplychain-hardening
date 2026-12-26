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

{{/* Is this only about a new debug container? Then Kubernetes does not let anybody
change the rest of the pod. The rest can be older than the policies, and it must
still be possible to debug it. */}}
{{- define "workload-policies.isDebug" -}}
(request != null && request.?subResource.orValue("") == "ephemeralcontainers")
{{- end }}

{{/* The containers to check: all, or only the new debug container. */}}
{{- define "workload-policies.containers" -}}
({{ include "workload-policies.isDebug" . }} ?
  object.spec.?ephemeralContainers.orValue([]).filter(c,
    !oldObject.?spec.?ephemeralContainers.orValue([]).exists(old, old.name == c.name)) :
  object.spec.containers +
  object.spec.?initContainers.orValue([]) +
  object.spec.?ephemeralContainers.orValue([]))
{{- end }}

{{/* The images to check. */}}
{{- define "workload-policies.images" -}}
{{ include "workload-policies.containers" . }}.map(c, c.image) +
{{ include "workload-policies.volumeImages" . }}
{{- end }}

{{/* Kubernetes can also mount an image as a volume. A container can then run
programs from it. */}}
{{- define "workload-policies.volumeImages" -}}
({{ include "workload-policies.isDebug" . }} ? [] : object.spec.?volumes.orValue([]))
  .filter(volume, volume.?image.?reference.orValue("") != "")
  .map(volume, volume.image.reference)
{{- end }}

{{/* Is an image in one of these registries or paths? Kyverno splits the name, so
that all ways to write it count: busybox, docker.io/library/busybox and
index.docker.io/library/busybox are the same. The slash at the end keeps
ghcr.io/acme from matching ghcr.io/acme-fake. Arguments: image, paths. */}}
{{- define "workload-policies.isIn" -}}
{{- $paths := list }}
{{- range .paths }}
{{- $paths = append $paths (regexReplaceAll "^docker\\.io(/|$)" . "index.docker.io$1") }}
{{- end -}}
{{ toJson $paths }}.exists(path,
  (image({{ .image }}).registry() + "/" + image({{ .image }}).repository() + "/").startsWith(path + "/"))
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

{{/* A GitHub workflow as the signer. "*" in the ref matches any text. Kyverno 1.20
refuses every image if a signer has more than one identity, so each ref is a signer
of its own. Arguments: workflow, ref. */}}
{{- define "workload-policies.github" -}}
{{- $identity := dict "issuer" "https://token.actions.githubusercontent.com" }}
{{- $subject := printf "https://github.com/%s@%s" .workflow .ref }}
{{- if contains "*" .ref }}
{{- $_ := set $identity "subjectRegExp" (include "workload-policies.pattern" $subject) }}
{{- else }}
{{- $_ := set $identity "subject" $subject }}
{{- end }}
{{- dict "keyless" (dict "identities" (list $identity)) "ctlog" (dict "url" "https://rekor.sigstore.dev" "insecureIgnoreTlog" false) | toJson }}
{{- end }}

{{/* A text in which "*" matches any text, as a regular expression. */}}
{{- define "workload-policies.pattern" -}}
{{- printf "^%s$" (regexQuoteMeta . | replace "\\*" ".*") }}
{{- end }}

{{/* What all policies that ask a registry about an image have in common.
Arguments: root, mode, images. */}}
{{- define "workload-policies.imageCheck" -}}
{{ include "workload-policies.actions" (dict "mode" .mode) }}
# The first check of an image asks its registry and the public log of
# signatures. That can take longer than the default limit of 10 seconds.
webhookConfiguration:
  timeoutSeconds: 30
validationConfigurations:
  required: true
  # Replace the tag with the digest that was checked. Otherwise somebody could
  # move the tag to another image after the check.
  mutateDigest: {{ eq .mode "block" }}
  # The validations below do this. Kyverno would also ask for a digest in pods
  # that are older than the policy, and not say whether their image is signed.
  verifyDigest: false
{{- include "workload-policies.match" (dict "root" .root) | nindent 0 }}
{{- if eq .mode "block" }}
# Pods only. Otherwise Kyverno would write the digest into the Deployment, and
# Argo CD or Flux would see a difference to Git that never goes away.
autogen:
  podControllers:
    controllers: []
{{- else }}
{{- include "workload-policies.controllers" .root | nindent 0 }}
{{- end }}
matchImageReferences:
  - expression: >-
      {{- include "workload-policies.isIn" (dict "image" "ref" "paths" .images) | nindent 6 }}
# Kyverno has lists with these three names, and every image in any list needs a
# signature. Its lists also have the old images of a pod that gets a debug
# container. So replace them, and use our own.
images:
  {{- range list "containers" "initContainers" "ephemeralContainers" }}
  - name: {{ . }}
    expression: "[]"
  {{- end }}
  - name: all
    expression: >-
      {{- include "workload-policies.images" .root | nindent 6 }}
  - name: volumes
    expression: >-
      {{- include "workload-policies.volumeImages" .root | nindent 6 }}
{{- end }}

{{/* Only a digest makes sure that the image that was checked is the one that
starts. Arguments: mode. */}}
{{- define "workload-policies.digestRules" -}}
# Kyverno 1.20 does not replace the tag of an image volume.
- expression: images.volumes.all(image, image.contains("@"))
  message: An image that is mounted as a volume needs a digest, not only a tag
{{- if eq .mode "block" }}
# The digest was added before this check. It is only missing if something else
# changed the pod after that. Not for the background scan of what already
# runs: there, nobody asks for anything, so the request has no user.
- expression: >-
    request == null || request.?userInfo.?username.orValue("") == "" ||
    images.all.all(image, image.contains("@"))
  message: The digest of the image is missing
{{- end }}
{{- end }}

{{/* The end of an exception, as a time. A day counts until midnight (UTC). */}}
{{- define "workload-policies.until" -}}
{{- $until := .until }}
{{- if not (contains "T" $until) }}
{{- $until = printf "%sT23:59:59Z" $until }}
{{- end }}
{{- (mustToDate "2006-01-02T15:04:05Z" $until).UTC.Format "2006-01-02T15:04:05Z" }}
{{- end }}
