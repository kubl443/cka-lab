# shellcheck shell=bash
# CKA mock exam 1: brings the cluster into the starting state.
# Spoilers: don't read this before you did the exam.
#
# Order matters: first everything that needs the API, then worker2 breaks, the control plane last.

CERT_MANAGER=v1.21.3
GATEWAY_API=v1.7.0
NGF=v2.9.0
CRI_DOCKERD=0.4.11

run cp1 <<EOF
install -d -o ubuntu -g ubuntu /opt/course /opt/course/5 /opt/course/6 /opt/course/7 /opt/course/13 /opt/course/17
# the grader's probe pod (curl), always on worker1
kubectl create namespace kubl-probe
kubectl -n kubl-probe run probe --image=curlimages/curl:8.23.0 --restart=Never \
  --overrides='{"spec":{"nodeSelector":{"kubernetes.io/hostname":"worker1"}}}' --command -- sh -c "while true; do sleep 3600; done"

# task 5/6: cert-manager CRDs, without cert-manager itself
kubectl apply --server-side -f https://github.com/cert-manager/cert-manager/releases/download/$CERT_MANAGER/cert-manager.crds.yaml >/dev/null

# task 12: Gateway API and NGINX Gateway Fabric (GatewayClass "nginx", NodePort services)
kubectl apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/$GATEWAY_API/standard-install.yaml >/dev/null
kubectl apply --server-side -f https://raw.githubusercontent.com/nginx/nginx-gateway-fabric/$NGF/deploy/crds.yaml >/dev/null
kubectl apply -f https://raw.githubusercontent.com/nginx/nginx-gateway-fabric/$NGF/deploy/nodeport/deploy.yaml >/dev/null
EOF

run cp1 <<'EOF'
apply() { kubectl apply -f - >/dev/null; }

# ---- task 3: three replicas that don't fit ------------------------------------
kubectl create namespace shop
apply <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: shop-web, namespace: shop}
spec:
  replicas: 3
  selector: {matchLabels: {app: shop-web}}
  template:
    metadata: {labels: {app: shop-web}}
    spec:
      nodeSelector: {kubernetes.io/hostname: worker1}
      initContainers:
      - name: init-config
        image: busybox:1.37
        command: ["sh", "-c", "echo config ready"]
        resources:
          requests: {cpu: 800m, memory: 1Gi}
      containers:
      - name: web
        image: nginx:alpine
        resources:
          requests: {cpu: 800m, memory: 1Gi}
YAML

# ---- task 4: a Service without endpoints --------------------------------------
kubectl create namespace api
apply <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: api, namespace: api}
spec:
  replicas: 2
  selector: {matchLabels: {app: api, tier: backend}}
  template:
    metadata: {labels: {app: api, tier: backend}}
    spec:
      containers:
      - name: api
        image: nginx:alpine
        ports: [{containerPort: 80}]
---
apiVersion: v1
kind: Service
metadata: {name: api-svc, namespace: api}
spec:
  selector: {app: api-server, tier: backend}
  ports: [{port: 80, targetPort: 8080}]
YAML

# ---- task 7: kustomize base ---------------------------------------------------
kubectl create namespace shop-prod
mkdir -p /opt/course/7/base /opt/course/7/overlays/prod
cat >/opt/course/7/base/kustomization.yaml <<'YAML'
resources:
- deployment.yaml
- service.yaml
YAML
cat >/opt/course/7/base/deployment.yaml <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: shop-frontend
spec:
  replicas: 1
  selector:
    matchLabels:
      app: shop-frontend
  template:
    metadata:
      labels:
        app: shop-frontend
    spec:
      containers:
      - name: nginx
        image: nginx:alpine
        ports:
        - containerPort: 80
YAML
cat >/opt/course/7/base/service.yaml <<'YAML'
apiVersion: v1
kind: Service
metadata:
  name: shop-frontend
spec:
  selector:
    app: shop-frontend
  ports:
  - port: 80
YAML

# ---- task 9: deployment for the HPA -------------------------------------------
kubectl create namespace autoscale
apply <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: api-server, namespace: autoscale}
spec:
  replicas: 1
  selector: {matchLabels: {app: api-server}}
  template:
    metadata: {labels: {app: api-server}}
    spec:
      containers:
      - name: api
        image: nginx:alpine
        resources:
          requests: {cpu: 50m, memory: 32Mi}
          limits: {cpu: 200m, memory: 64Mi}
YAML

# ---- task 10: existing PriorityClasses ----------------------------------------
kubectl create namespace priority
apply <<'YAML'
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata: {name: ops-critical}
value: 50000
description: "operations tools"
---
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata: {name: ops-normal}
value: 10000
description: "normal workloads"
---
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata: {name: batch}
value: 100
description: "batch jobs"
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: busybox-logger, namespace: priority}
spec:
  replicas: 1
  selector: {matchLabels: {app: busybox-logger}}
  template:
    metadata: {labels: {app: busybox-logger}}
    spec:
      containers:
      - name: logger
        image: busybox:1.37
        command: ["sh", "-c", "while true; do echo logging; sleep 30; done"]
YAML

# ---- task 11: app that writes a log file --------------------------------------
kubectl create namespace logging
apply <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: log-app, namespace: logging}
spec:
  replicas: 1
  selector: {matchLabels: {app: log-app}}
  template:
    metadata: {labels: {app: log-app}}
    spec:
      containers:
      - name: app
        image: busybox:1.37
        command: ["sh", "-c", "mkdir -p /var/log/app; while true; do echo \"$(date) order processed\" >>/var/log/app/app.log; sleep 5; done"]
YAML

# ---- task 12: web app behind an Ingress (no Ingress controller on purpose) -----
kubectl create namespace web
openssl req -x509 -nodes -newkey rsa:2048 -days 365 -subj "/CN=web.kubl.lab" \
  -addext "subjectAltName=DNS:web.kubl.lab" -keyout /tmp/web.key -out /tmp/web.crt 2>/dev/null
kubectl -n web create secret tls web-tls --cert=/tmp/web.crt --key=/tmp/web.key >/dev/null
rm -f /tmp/web.key /tmp/web.crt
kubectl -n web create configmap web-content --from-literal=index.html='kubl web: served through the gateway' >/dev/null
apply <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: web, namespace: web}
spec:
  replicas: 1
  selector: {matchLabels: {app: web}}
  template:
    metadata: {labels: {app: web}}
    spec:
      containers:
      - name: nginx
        image: nginx:alpine
        ports: [{containerPort: 80}]
        volumeMounts: [{name: content, mountPath: /usr/share/nginx/html}]
      volumes:
      - name: content
        configMap: {name: web-content}
---
apiVersion: v1
kind: Service
metadata: {name: web-svc, namespace: web}
spec:
  selector: {app: web}
  ports: [{port: 80, targetPort: 80}]
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata: {name: web, namespace: web}
spec:
  ingressClassName: nginx
  tls:
  - hosts: [web.kubl.lab]
    secretName: web-tls
  rules:
  - host: web.kubl.lab
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service: {name: web-svc, port: {number: 80}}
YAML

# ---- task 13: frontend, backend, default deny and three candidate policies ----
kubectl create namespace payments
kubectl create namespace webapp
apply <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: backend, namespace: payments}
spec:
  replicas: 1
  selector: {matchLabels: {role: backend}}
  template:
    metadata: {labels: {role: backend}}
    spec:
      containers:
      - name: nginx
        image: nginx:alpine
        ports: [{containerPort: 80}]
---
apiVersion: v1
kind: Service
metadata: {name: backend, namespace: payments}
spec:
  selector: {role: backend}
  ports: [{port: 80}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: default-deny-ingress, namespace: payments}
spec:
  podSelector: {}
  policyTypes: [Ingress]
---
apiVersion: v1
kind: Pod
metadata: {name: frontend, namespace: webapp, labels: {role: frontend}}
spec:
  containers:
  - name: shell
    image: busybox:1.37
    command: ["sh", "-c", "while true; do sleep 3600; done"]
---
apiVersion: v1
kind: Pod
metadata: {name: reporting, namespace: webapp, labels: {role: reporting}}
spec:
  containers:
  - name: shell
    image: busybox:1.37
    command: ["sh", "-c", "while true; do sleep 3600; done"]
YAML
cat >/opt/course/13/policy-a.yaml <<'YAML'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-webapp
  namespace: payments
spec:
  podSelector:
    matchLabels:
      role: backend
  policyTypes:
  - Ingress
  ingress:
  - from:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: webapp
    ports:
    - protocol: TCP
      port: 80
YAML
cat >/opt/course/13/policy-b.yaml <<'YAML'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-frontend
  namespace: payments
spec:
  podSelector:
    matchLabels:
      role: backend
  policyTypes:
  - Ingress
  ingress:
  - from:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: webapp
      podSelector:
        matchLabels:
          role: frontend
    ports:
    - protocol: TCP
      port: 80
YAML
cat >/opt/course/13/policy-c.yaml <<'YAML'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-frontend-all
  namespace: payments
spec:
  podSelector:
    matchLabels:
      role: backend
  policyTypes:
  - Ingress
  ingress:
  - from:
    - namespaceSelector: {}
      podSelector:
        matchLabels:
          role: frontend
YAML

# ---- task 14: nginx with TLS 1.2 and 1.3, immutable ConfigMap -----------------
kubectl create namespace nginx-static
openssl req -x509 -nodes -newkey rsa:2048 -days 365 -subj "/CN=nginx-static" \
  -keyout /tmp/ns.key -out /tmp/ns.crt 2>/dev/null
kubectl -n nginx-static create secret tls nginx-static-tls --cert=/tmp/ns.crt --key=/tmp/ns.key >/dev/null
rm -f /tmp/ns.key /tmp/ns.crt
apply <<'YAML'
apiVersion: v1
kind: ConfigMap
metadata: {name: nginx-config, namespace: nginx-static}
immutable: true
data:
  default.conf: |
    server {
        listen 443 ssl;
        server_name _;
        ssl_certificate     /etc/nginx/tls/tls.crt;
        ssl_certificate_key /etc/nginx/tls/tls.key;
        ssl_protocols       TLSv1.2 TLSv1.3;
        location / {
            return 200 "kubl nginx-static\n";
        }
    }
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: nginx-static, namespace: nginx-static}
spec:
  replicas: 1
  selector: {matchLabels: {app: nginx-static}}
  template:
    metadata: {labels: {app: nginx-static}}
    spec:
      containers:
      - name: nginx
        image: nginx:stable-alpine
        ports: [{containerPort: 443}]
        volumeMounts:
        - {name: config, mountPath: /etc/nginx/conf.d}
        - {name: tls, mountPath: /etc/nginx/tls, readOnly: true}
      volumes:
      - name: config
        configMap: {name: nginx-config}
      - name: tls
        secret: {secretName: nginx-static-tls}
---
apiVersion: v1
kind: Service
metadata: {name: nginx-static, namespace: nginx-static}
spec:
  selector: {app: nginx-static}
  ports: [{port: 443, targetPort: 443}]
YAML

# ---- task 15: deployment without a declared port ------------------------------
kubectl create namespace production
apply <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: web-server, namespace: production}
spec:
  replicas: 2
  selector: {matchLabels: {app: web-server}}
  template:
    metadata: {labels: {app: web-server}}
    spec:
      containers:
      - name: nginx
        image: nginx:alpine
YAML

# ---- task 17: retained data on worker1, the PV, and the deployment file -------
kubectl create namespace inventory
apply <<'YAML'
apiVersion: v1
kind: PersistentVolume
metadata: {name: inventory-pv}
spec:
  capacity: {storage: 1Gi}
  accessModes: [ReadWriteOnce]
  persistentVolumeReclaimPolicy: Retain
  local: {path: /srv/inventory}
  nodeAffinity:
    required:
      nodeSelectorTerms:
      - matchExpressions:
        - {key: kubernetes.io/hostname, operator: In, values: [worker1]}
YAML
cat >/opt/course/17/inventory-deploy.yaml <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: inventory
  namespace: inventory
spec:
  replicas: 1
  selector:
    matchLabels:
      app: inventory
  template:
    metadata:
      labels:
        app: inventory
    spec:
      containers:
      - name: inventory
        image: nginx:alpine
        ports:
        - containerPort: 80
        volumeMounts:
        - name: data
          mountPath: /usr/share/nginx/html
      volumes:
      - name: data
        emptyDir: {}
YAML
chown -R ubuntu:ubuntu /opt/course

# everything that should run has to run before things break
for ns in api autoscale priority logging web payments nginx-static production; do
  kubectl -n "$ns" wait --for=condition=Available deployment --all --timeout=300s >/dev/null
done
kubectl -n nginx-gateway wait --for=condition=Available deployment/nginx-gateway --timeout=300s >/dev/null
kubectl wait --for=condition=Ready -n webapp pod/frontend pod/reporting --timeout=300s >/dev/null
kubectl wait --for=condition=Ready -n kubl-probe pod/probe --timeout=300s >/dev/null
EOF

# ---- task 8 and 17 on worker1 -------------------------------------------------
run worker1 <<EOF
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1
# Docker for cri-dockerd, without its own networking (Calico does that here)
mkdir -p /etc/docker
echo '{"iptables": false, "ip6tables": false, "bridge": "none"}' >/etc/docker/daemon.json
apt-get -y -q -o DPkg::Lock::Timeout=300 update >/dev/null
apt-get -y -q -o DPkg::Lock::Timeout=300 install --no-install-recommends docker.io >/dev/null
systemctl enable --now docker >/dev/null 2>&1
mkdir -p /opt/packages
curl -fsSL -o /opt/packages/cri-dockerd.deb \
  "https://github.com/Mirantis/cri-dockerd/releases/download/v$CRI_DOCKERD/cri-dockerd_$CRI_DOCKERD.3-0.ubuntu-noble_amd64.deb"
# the Kubernetes sysctl file is gone; the values stay active until the next boot
rm -f /etc/sysctl.d/k8s.conf

# task 17: the data that survived on the old volume
mkdir -p /srv/inventory
echo 'inventory data: 4711 items (restored from the retained volume)' >/srv/inventory/index.html
EOF

# ---- task 2: worker2 breaks -----------------------------------------------------
run worker2 <<'EOF'
dropin="$(systemctl show kubelet -p DropInPaths --value | tr ' ' '\n' | grep 10-kubeadm.conf)"
sed -i 's|^ExecStart=/usr/bin/kubelet|ExecStart=/usr/local/bin/kubelet|' "$dropin"
grep -q '^ExecStart=/usr/local/bin/kubelet' "$dropin"
systemctl daemon-reload
systemctl disable --now kubelet 2>/dev/null
EOF

# ---- task 1: the control plane breaks (last, kubectl stops working here) -------
run cp1 <<'EOF'
m=/etc/kubernetes/manifests
sed -i 's|--etcd-servers=https://127.0.0.1:2379|--etcd-servers=https://127.0.0.1:2380|' $m/kube-apiserver.yaml
grep -q -- '--etcd-servers=https://127.0.0.1:2380' $m/kube-apiserver.yaml
sed -i 's|--kubeconfig=/etc/kubernetes/scheduler.conf|--kubeconfig=/etc/kubernetes/scheduler.config|' $m/kube-scheduler.yaml
grep -q -- '--kubeconfig=/etc/kubernetes/scheduler.config' $m/kube-scheduler.yaml
EOF
