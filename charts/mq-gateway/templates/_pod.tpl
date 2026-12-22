{{/*
The gateway pod, the same in the Deployment and, in pod mode, the
StatefulSet. A spread constraint the chart completes counts only the pods of
the current revision, by the label each controller gives them.
*/}}
{{- define "mq-gateway.podTemplate" -}}
{{- $pod := eq (include "mq-gateway.podMode" .) "true" -}}
metadata:
  labels:
    {{- include "mq-gateway.selectorLabels" . | nindent 4 }}
  {{- if or (not .Values.configSecret.existingSecret) .Values.podAnnotations }}
  annotations:
    {{- if not .Values.configSecret.existingSecret }}
    checksum/config: {{ include (print $.Template.BasePath "/secret.yaml") . | sha256sum }}
    {{- end }}
    {{- with .Values.podAnnotations }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
  {{- end }}
spec:
  serviceAccountName: {{ include "mq-gateway.serviceAccountName" . }}
  automountServiceAccountToken: false
  enableServiceLinks: false
  terminationGracePeriodSeconds: {{ include "mq-gateway.terminationGracePeriodSeconds" . }}
  {{- with .Values.image.pullSecrets }}
  imagePullSecrets:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.podSecurityContext }}
  securityContext:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.topologySpreadConstraints }}
  topologySpreadConstraints:
    {{- range . }}
    {{- $c := deepCopy . }}
    {{- if not (hasKey $c "labelSelector") }}
    {{- $_ := set $c "labelSelector" (dict "matchLabels" (include "mq-gateway.selectorLabels" $ | fromYaml)) }}
    {{- $_ := set $c "matchLabelKeys" (list (ternary "controller-revision-hash" "pod-template-hash" $pod)) }}
    {{- end }}
    - {{- toYaml $c | nindent 6 }}
    {{- end }}
  {{- end }}
  {{- with include "mq-gateway.affinity" . | fromYaml }}
  affinity:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.nodeSelector }}
  nodeSelector:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.tolerations }}
  tolerations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  containers:
    - name: mq-gateway
      image: {{ include "mq-gateway.image" . | quote }}
      imagePullPolicy: {{ .Values.image.pullPolicy }}
      args:
        - --config
        - /etc/mq-gateway/config/config.yaml
      env:
        # Replicas sharing a sessions bucket need distinct ids.
        - name: MQG_ID
          valueFrom:
            fieldRef:
              fieldPath: metadata.name
        {{- if $pod }}
        # After MQG_ID, which Kubernetes expands only in a later variable.
        {{- range include "mq-gateway.kafkaListeners" . | fromYamlArray }}
        {{- if .env }}
        - name: {{ .env }}
          value: {{ printf "$(MQG_ID).%s.%s.svc:%v" (include "mq-gateway.podsServiceName" $) $.Release.Namespace .port | quote }}
        {{- end }}
        {{- end }}
        {{- end }}
        {{- with .Values.extraEnv }}
        {{- include "mq-gateway.env" . | trim | nindent 8 }}
        {{- end }}
      {{- with .Values.securityContext }}
      securityContext:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      ports:
        {{- range include "mq-gateway.listeners" . | fromYamlArray }}
        - name: {{ .name }}
          containerPort: {{ .port }}
          protocol: TCP
        {{- end }}
        - name: monitor
          containerPort: {{ include "mq-gateway.monitorPort" . }}
          protocol: TCP
      {{- with .Values.lifecycle }}
      lifecycle:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with .Values.readinessProbe }}
      readinessProbe:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with .Values.livenessProbe }}
      livenessProbe:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with .Values.resources }}
      resources:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      volumeMounts:
        - name: config
          mountPath: /etc/mq-gateway/config
          readOnly: true
        {{- if .Values.nats.credentials.existingSecret }}
        - name: nats-credentials
          mountPath: /etc/mq-gateway/nats
          readOnly: true
        {{- end }}
        {{- if .Values.nats.tls.existingSecret }}
        - name: nats-tls
          mountPath: /etc/mq-gateway/nats-tls
          readOnly: true
        {{- end }}
        {{- if .Values.tls.existingSecret }}
        - name: tls
          mountPath: /etc/mq-gateway/tls
          readOnly: true
        {{- end }}
        {{- if .Values.license.existingSecret }}
        - name: license
          mountPath: /etc/mq-gateway/license
          readOnly: true
        {{- end }}
        {{- with .Values.extraVolumeMounts }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
  volumes:
    - name: config
      secret:
        secretName: {{ include "mq-gateway.configSecretName" . }}
        defaultMode: 0440
        items:
          - key: {{ .Values.configSecret.key | quote }}
            path: config.yaml
    {{- with .Values.nats.credentials }}
    {{- if .existingSecret }}
    - name: nats-credentials
      secret:
        secretName: {{ .existingSecret }}
        defaultMode: 0440
        items:
          - key: {{ .key | quote }}
            path: nats.creds
    {{- end }}
    {{- end }}
    {{- with .Values.nats.tls }}
    {{- if .existingSecret }}
    - name: nats-tls
      secret:
        secretName: {{ .existingSecret }}
        defaultMode: 0440
        items:
          {{- include "mq-gateway.tlsItems" . | trim | nindent 10 }}
    {{- end }}
    {{- end }}
    {{- with .Values.tls }}
    {{- if .existingSecret }}
    - name: tls
      secret:
        secretName: {{ .existingSecret }}
        defaultMode: 0440
        items:
          {{- include "mq-gateway.tlsItems" . | trim | nindent 10 }}
    {{- end }}
    {{- end }}
    {{- with .Values.license }}
    {{- if .existingSecret }}
    - name: license
      secret:
        secretName: {{ .existingSecret }}
        defaultMode: 0440
        items:
          - key: {{ .key | quote }}
            path: license.jwt
    {{- end }}
    {{- end }}
    {{- with .Values.extraVolumes }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
{{- end }}
