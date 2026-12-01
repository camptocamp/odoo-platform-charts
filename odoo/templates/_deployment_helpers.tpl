{{- define "odoo.deployment.replicas" -}}
  {{- if .Values.replicaCount -}}
    {{- if eq .pod_type "cron" -}}
{{- .Values.odoo.cron.defaultReplicaCount | default 1 -}}
    {{- else if eq .pod_type "queuejob" -}}
{{- .Values.odoo.queuejob.defaultReplicaCount | default 1 -}}
    {{- else -}}
  {{ .Values.replicaCount }}
    {{- end -}}
  {{- else -}}
0
  {{- end -}}
{{- end -}}

{{- define "odoo.deployment.defaultComponent" -}}
{{- if eq .Values.odoo.mode "workers" -}}
worker
{{- else -}}
thread
{{- end -}}
{{- end -}}

{{- define "odoo.deployment" -}}
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ include "odoo.name" . }}-{{ .pod_type }}
  labels:
    {{- include "odoo.labels" $ | nindent 4 }}
spec:
  replicas: {{ include "odoo.deployment.replicas" . }}
  strategy:
    {{- if or (hasSuffix "-roll" .Values.image.odoo.tag) .Values.rollingupdatechart }}
    type: RollingUpdate
    {{- else }}
    type: Recreate
    {{- end }}
  revisionHistoryLimit: 3
  selector:
    matchLabels:
      {{- include "odoo.selectorLabels" . | nindent 6 }}
      app.kubernetes.io/component: "odoo-{{ .pod_type }}"
  template:
    metadata:
      annotations:
        config-hash-odoo: {{ include (print $.Template.BasePath "/config-odoo.yaml") $ | sha256sum | trunc 63 }}
        config-hash-nginx: {{ include (print $.Template.BasePath "/config-nginx.yaml") $ | sha256sum | trunc 63 }}
        config-hash-secret: {{ include (print $.Template.BasePath "/config-odoo-secret.yaml") $ | sha256sum | trunc 63 }}
        config-hash-healthz: {{ include (print $.Template.BasePath "/config-odoo-healthz.yaml") $ | sha256sum | trunc 63 }}
        {{- with .Values.additionalAnnotations }}
          {{- toYaml . | nindent 8 }}
        {{- end }}
      labels:
        {{- include "odoo.labels" $ | nindent 8 }}
        app: {{ template "odoo.name" . }}
        app.kubernetes.io/component: "odoo-{{ .pod_type }}"
        release: "{{ .Release.Name }}"
        {{- if .Values.odoo.odoo_version }}
        odoo-version: {{ .Values.odoo.odoo_version | quote }}
        {{- end }}
        {{- with .Values.additionalLabels }}
          {{- toYaml . | nindent 8 }}
        {{- end }}
    spec:
      serviceAccountName: {{ .Values.serviceAccountName }}
      {{- with .Values.imagePullSecrets }}
      imagePullSecrets:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with .Values.securityContext.odoo }}
      securityContext:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- if .Values.odoo.marabunta.enabled }}
      initContainers:
        - name: marabunta-setup
          image: "{{ .Values.image.odoo.repository }}:{{ .Values.image.odoo.tag }}"
          imagePullPolicy: {{ .Values.image.pullPolicy }}
          command: ['cp', '/odoo/migration.yml', '/tmp/migration.yml']
          volumeMounts:
            - name: marabunta-tmp
              mountPath: "/tmp"
        - name: preinit-manager
          image: "{{ .Values.image.preinit_manager.repository }}:{{ .Values.image.preinit_manager.tag }}"
          imagePullPolicy: {{ .Values.image.pullPolicy }}
          volumeMounts:
            - name: marabunta-tmp
              mountPath: "/tmp"
          env:
            {{- include "odoo.common-environment" . | nindent 12 }}
            {{- if or (eq .Values.odoo.env "prod") .Values.odoo.marabunta.force_backup }}
              {{- if or (eq .pod_type "cron") (eq .pod_type "worker")}}
            - name: MUST_BACKUP
              value: "true"
              {{- end }}
            {{- end }}
            {{- if or (eq .pod_type "thread") (eq .pod_type "queuejob") }}
            - name: MUST_ONLY_WAIT
              value: "true"
            {{- end }}
          envFrom:
            - configMapRef:
                name: preinit-manager-config{{- include "odoo-cs-suffix" . }}
        {{- if or (eq .pod_type "cron") (eq .pod_type "worker")}}
        - name: marabunta-migration
          image: "{{ .Values.image.odoo.repository }}:{{ .Values.image.odoo.tag }}"
          imagePullPolicy: {{ .Values.image.pullPolicy }}
          command: ['sh', '-c', "docker-entrypoint.sh migrate"]
          env:
            - name: LIMIT_MEMORY_SOFT
              value: "1300234240"
            {{- include "odoo.common-environment" . | nindent 12 }}
          envFrom:
            - configMapRef:
                name: odoo-config{{- include "odoo-cs-suffix" . }}-{{ .pod_type }}
            - secretRef:
                name: odoo-secret{{- include "odoo-cs-suffix" . }}
                optional: true
        {{- end }}
      {{- end }}
      containers:
        - name: odoo
          image: "{{ .Values.image.odoo.repository }}:{{ .Values.image.odoo.tag }}"
          imagePullPolicy: {{ .Values.image.pullPolicy }}
          command: ['sh', '-c', "docker-entrypoint.sh odoo --db-filter='' "]
          env:
            {{- if eq .pod_type "cron" }}
            - name: CRON_POD
              value: "True"
            {{- else if eq .pod_type "thread" }}
            {{- if .Values.odoo.max_http_threads }}
            - name: ODOO_MAX_HTTP_THREADS
              value: {{ .Values.odoo.max_http_threads | quote }}
            {{- else if lt .Values.odoo.odoo_version 20.0 }}
            {{- /* Up to Odoo 19, a non-integer value makes Odoo compute the limit from db_maxconn.
                   Odoo 20 requires an integer and defaults to 2 * CPU count + 1 when unset. */}}
            - name: ODOO_MAX_HTTP_THREADS
              value: "True"
            {{- end }}
            {{- end }}
            {{- include "odoo.common-environment" . | nindent 12 }}
          envFrom:
            - configMapRef:
                name: odoo-config{{- include "odoo-cs-suffix" . }}-{{ .pod_type }}
            - secretRef:
                name: odoo-secret{{- include "odoo-cs-suffix" . }}
                optional: true
          ports:
            - containerPort: 8069
              name: odoo
            - containerPort: 8072
              name: longpolling
          {{- with .Values.odoo.livenessProbe }}
          livenessProbe:
              {{- toYaml . | nindent 14 }}
          {{- end }}
          {{- with .Values.odoo.readinessProbe }}
          readinessProbe:
              {{- toYaml . | nindent 14 }}
          {{- end }}
          {{- with .Values.odoo.startupProbe }}
          startupProbe:
              {{- toYaml . | nindent 14 }}
          {{- end }}
          {{- with .Values.volumeMounts }}
          {{- if .odoo }}
          volumeMounts:
            {{- toYaml .odoo | nindent 12 }}
          {{- end }}
          {{- end }}
          resources:
          {{ if eq .pod_type "cron" }}
            {{- include "odoo.physical-resources-cron" . | nindent 12 }}
          {{- else if eq .pod_type "thread" }}
            {{- include "odoo.physical-resources-thread" . | nindent 12 }}
          {{- else }}
            {{- include "odoo.physical-resources-worker" . | nindent 12 }}
          {{ end }}
          ports:
            - containerPort: 8069
              name: odoocore
        - name: nginx
          image: "{{ .Values.image.nginx.repository }}:{{ .Values.image.nginx.tag }}"
          imagePullPolicy: {{ .Values.image.pullPolicy }}
          envFrom:
            - configMapRef:
                name: nginx-config{{- include "odoo-cs-suffix" . }}
          resources:
            {{- toYaml .Values.resources.nginx | nindent 12 }}
          ports:
            - containerPort: 80
              name: http
        - name: odoohealthz
          image: "{{ .Values.image.odoohealthz.repository }}:{{ .Values.image.odoohealthz.tag }}"
          imagePullPolicy: {{ .Values.image.pullPolicy }}
          env:
            {{- include "odoo.common-environment" . | nindent 12 }}
          envFrom:
            - configMapRef:
                name: odoo-config{{- include "odoo-cs-suffix" . }}-{{ .pod_type }}
            - configMapRef:
                name: odoohealthz-config{{- include "odoo-cs-suffix" . }}
          resources:
            {{- toYaml .Values.resources.odoohealthz | nindent 12 }}
          {{- with .Values.volumeMounts }}
          {{- if .odoo }}
          volumeMounts:
            {{- toYaml .odoo | nindent 12 }}
          {{- end }}
          {{- end }}
          ports:
            - containerPort: 8080
              name: odoohealthz
      volumes:
        - name: marabunta-tmp
          emptyDir: {}
        {{- with .Values.volumes }}
        {{- if .odoo }}
        {{- toYaml .odoo | nindent 8 }}
        {{- end }}
        {{- end }}
      {{- $componentNodeSelector := get (.Values.componentNodeSelector | default dict) .pod_type }}
      {{- if or (and (eq .Values.odoo.mode "hybrid") .Values.separateOdooComponents) .Values.nodeSelector $componentNodeSelector }}
      nodeSelector:
        {{- if and (eq .Values.odoo.mode "hybrid") .Values.separateOdooComponents }}
          {{- if eq .pod_type "cron" }}
        odoo.camptocamp.com/component-cron: "true"
          {{- else if eq .pod_type "thread" }}
        odoo.camptocamp.com/component-thread: "true"
          {{- end }}
        {{- end }}
        {{- with $componentNodeSelector }}
          {{- toYaml . | nindent 8 }}
        {{- end }}
        {{- if .Values.nodeSelector }}
          {{- toYaml .Values.nodeSelector | nindent 8 }}
        {{- end }}
      {{- end }}
      {{- with .Values.affinity }}
      affinity:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with .Values.tolerations }}
      tolerations:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- if .Values.spreadOdooPodsOverNodes.enabled }}
      topologySpreadConstraints:
        - labelSelector:
            matchLabels:
              app: {{ template "odoo.name" . }}
              release: "{{ .Release.Name }}"
          maxSkew: {{ .Values.spreadOdooPodsOverNodes.maxSkew }}
          topologyKey: {{ .Values.spreadOdooPodsOverNodes.topologyKey }}
          whenUnsatisfiable: {{ .Values.spreadOdooPodsOverNodes.whenUnsatisfiable }}
      {{- end }}
---
apiVersion: v1
kind: Service
metadata:
  name: {{ include "odoo.fullname" . }}-{{ .pod_type }}
  labels:
    {{- include "odoo.labels" $ | nindent 4 }}
spec:
  ports:
    - port: 80
      targetPort: http
  selector:
    {{- include "odoo.selectorLabels" . | nindent 4 }}
    app.kubernetes.io/component: "odoo-{{ .pod_type }}"
---
{{- end -}}
