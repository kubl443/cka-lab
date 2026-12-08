# CKA mock exam 1: solutions

One way to solve each task, the way it's usually taught. Other ways are fine too, the grader
checks the result. Everything runs on cp1 as `ubuntu` unless it says otherwise.

---

## 1. Control plane

`kubectl` hangs, so look at the control plane directly on cp1:

```bash
sudo -i
crictl ps -a | grep -E 'kube-apiserver|etcd|kube-scheduler'
crictl logs <id of the newest kube-apiserver container> 2>&1 | tail
```

The API server can't reach etcd (`connection refused` / TLS errors to `127.0.0.1:2380`).
2380 is the etcd **peer** port, clients use 2379. Compare with the etcd manifest:

```bash
grep -E 'listen-client-urls|advertise-client' /etc/kubernetes/manifests/etcd.yaml
vim /etc/kubernetes/manifests/kube-apiserver.yaml
#   - --etcd-servers=https://127.0.0.1:2379
```

The kubelet restarts the static pod by itself, give it a minute. `kubectl get nodes` works again.

New pods still stay `Pending`, so there is a second problem: the scheduler.

```bash
kubectl -n kube-system get pods
kubectl -n kube-system logs kube-scheduler-cp1      # or crictl logs
#   ... /etc/kubernetes/scheduler.config: no such file or directory
ls /etc/kubernetes/*.conf
vim /etc/kubernetes/manifests/kube-scheduler.yaml
#   - --kubeconfig=/etc/kubernetes/scheduler.conf
```

Tip: make a copy before you edit a manifest, but not inside `/etc/kubernetes/manifests/`,
the kubelet would start the copy as well.

## 2. Node worker2

```bash
kubectl get nodes
ssh worker2
sudo -i
systemctl status kubelet          # inactive (dead), disabled
systemctl enable --now kubelet
systemctl status kubelet          # fails: /usr/local/bin/kubelet not found
journalctl -u kubelet -n 20
systemctl cat kubelet             # shows the drop-in 10-kubeadm.conf
which kubelet                     # /usr/bin/kubelet
```

Fix the path in the drop-in (the file `systemctl cat` shows), then:

```bash
vim /usr/lib/systemd/system/kubelet.service.d/10-kubeadm.conf
#   ExecStart=/usr/bin/kubelet $KUBELET_KUBECONFIG_ARGS ...
systemctl daemon-reload
systemctl restart kubelet
systemctl is-enabled kubelet      # enabled, so it survives a reboot
```

Back on cp1, `kubectl get nodes` shows worker2 `Ready` after a few seconds.

## 3. Pending pods

```bash
kubectl -n shop get pods
kubectl -n shop describe pod <a pending pod>     # Insufficient cpu / memory
kubectl describe node worker1                    # Allocatable and "Allocated resources"
```

worker1 has about 2 CPUs and 1.9 GiB allocatable, and other pods already request some of it.
Three pods with 800m / 1Gi can't fit. Split it so that three pods fit and something stays free,
e.g. `300m` CPU and `350Mi` memory for each pod. A pod requests the larger of its init container
and the sum of its app containers, so both get the same values.

Scale to 0 first. Otherwise the rolling update gets stuck: the old pod keeps its 1Gi and the
new pods don't fit next to it.

```bash
kubectl -n shop scale deployment shop-web --replicas=0
kubectl -n shop edit deployment shop-web
#   initContainers[0] and containers[0]:
#     resources:
#       requests:
#         cpu: 300m
#         memory: 350Mi
kubectl -n shop scale deployment shop-web --replicas=3
kubectl -n shop get pods -o wide        # 3 Running on worker1
```

## 4. Service without endpoints

```bash
kubectl -n api get endpointslices -l kubernetes.io/service-name=api-svc    # no endpoints
kubectl -n api get pods --show-labels                                      # app=api,tier=backend
kubectl -n api describe svc api-svc                                        # selector app=api-server, targetPort 8080
kubectl -n api get deploy api -o jsonpath='{.spec.template.spec.containers[0].ports}'   # containerPort 80
```

Two mistakes: the selector and the target port.

```bash
kubectl -n api edit svc api-svc
#   selector:
#     app: api
#     tier: backend
#   ports:
#   - port: 80
#     targetPort: 80
kubectl -n api get endpointslices -l kubernetes.io/service-name=api-svc
kubectl run tmp --rm -it --restart=Never --image=busybox:1.37 -- wget -qO- http://api-svc.api
```

## 5. Helm

The chart only installs the CRDs if `crds.enabled=true`, so the default is already right. Check it:

```bash
helm show values oci://quay.io/jetstack/charts/cert-manager --version v1.21.3 | grep -A3 '^crds:'

helm template cert-manager oci://quay.io/jetstack/charts/cert-manager --version v1.21.3 \
  --namespace cert-manager --set crds.enabled=false > /opt/course/5/cert-manager.yaml
grep -c 'kind: CustomResourceDefinition' /opt/course/5/cert-manager.yaml      # 0

helm install cert-manager oci://quay.io/jetstack/charts/cert-manager --version v1.21.3 \
  --namespace cert-manager --create-namespace --set crds.enabled=false
kubectl -n cert-manager get pods
```

For charts that keep their CRDs in the `crds/` folder (like many others), the option is
`--skip-crds`, for `helm template` and `helm install`.

## 6. CRDs

```bash
kubectl get crd | grep cert-manager.io
kubectl get crd -o name | grep cert-manager.io | cut -d/ -f2 > /opt/course/6/crds.txt
cat /opt/course/6/crds.txt

kubectl explain certificate.spec.subject > /opt/course/6/subject.txt
```

`kubectl explain certificates.spec.subject` (plural) works as well.

## 7. Kustomize

```bash
cat /opt/course/7/base/*.yaml
vim /opt/course/7/overlays/prod/kustomization.yaml
```

```yaml
resources:
- ../../base
namespace: shop-prod
images:
- name: nginx
  newTag: stable-alpine
replicas:
- name: shop-frontend
  count: 2
```

```bash
kubectl kustomize /opt/course/7/overlays/prod      # look at the result first
kubectl apply -k /opt/course/7/overlays/prod
kubectl -n shop-prod get deploy,svc
```

A patch file that sets `replicas: 2` works as well, `replicas:` in the kustomization is shorter.

## 8. Prepare worker1 for Docker

```bash
ssh worker1
sudo -i
dpkg -i /opt/packages/cri-dockerd.deb
systemctl enable --now cri-docker.service
systemctl status cri-docker.service
ls -l /run/cri-dockerd.sock
```

Kernel parameters: a file in `/etc/sysctl.d/` makes them permanent, `sysctl --system` loads them now.

```bash
cat > /etc/sysctl.d/k8s.conf <<'EOF'
net.bridge.bridge-nf-call-iptables = 1
net.ipv6.conf.all.forwarding = 1
net.ipv4.ip_forward = 1
net.netfilter.nf_conntrack_max = 131072
EOF
sysctl --system
sysctl net.ipv4.ip_forward net.netfilter.nf_conntrack_max
```

`net.bridge.*` only exists when the module `br_netfilter` is loaded (`lsmod | grep br_netfilter`,
here it is). Normally it's loaded at boot from `/etc/modules-load.d/`.

## 9. Autoscaling

`kubectl autoscale` can't set the scale-down window, so write the YAML (copy from the HPA page
in the docs):

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: api-hpa
  namespace: autoscale
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: api-server
  minReplicas: 1
  maxReplicas: 4
  metrics:
  - type: Resource
    resource:
      name: cpu
      target:
        type: Utilization
        averageUtilization: 50
  behavior:
    scaleDown:
      stabilizationWindowSeconds: 60
```

```bash
kubectl apply -f hpa.yaml
kubectl -n autoscale get hpa        # TARGETS shows cpu: x%/50% after a minute
```

Or: `kubectl -n autoscale autoscale deployment api-server --name=api-hpa --min=1 --max=4 --cpu=50%`
and then add `behavior` with `kubectl edit hpa`.

## 10. PriorityClass

```bash
kubectl get priorityclass
#   system-cluster-critical 2000000000, system-node-critical 2000001000,
#   ops-critical 50000, ops-normal 10000, batch 100
kubectl create priorityclass high-priority --value=49999 --description="user workloads"

kubectl -n priority patch deployment busybox-logger \
  -p '{"spec":{"template":{"spec":{"priorityClassName":"high-priority"}}}}'
kubectl -n priority get pods -o custom-columns=NAME:.metadata.name,PRIORITY:.spec.priority
```

The patch changes the pod template, so the Deployment rolls out new pods with the new priority.

## 11. Sidecar

```bash
kubectl -n logging edit deployment log-app
```

Add a shared `emptyDir` volume, mount it in the app and in the new container:

```yaml
    spec:
      containers:
      - name: app
        image: busybox:1.37
        command: [...]                 # unchanged
        volumeMounts:
        - name: logs
          mountPath: /var/log/app
      - name: log-sidecar
        image: busybox:1.37
        command: ["sh", "-c", "tail -f /var/log/app/app.log"]
        volumeMounts:
        - name: logs
          mountPath: /var/log/app
      volumes:
      - name: logs
        emptyDir: {}
```

```bash
kubectl -n logging logs deploy/log-app -c log-sidecar
```

Since Kubernetes 1.29 you can also make it a native sidecar: put it under `initContainers`
with `restartPolicy: Always`. Both count here.

## 12. Ingress to Gateway API

```bash
kubectl -n web get ingress web -o yaml        # host, path, backend, TLS secret
kubectl get gatewayclass                      # nginx
```

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: web-gateway
  namespace: web
spec:
  gatewayClassName: nginx
  listeners:
  - name: https
    protocol: HTTPS
    port: 443
    hostname: web.kubl.lab
    tls:
      mode: Terminate
      certificateRefs:
      - name: web-tls
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: web-route
  namespace: web
spec:
  parentRefs:
  - name: web-gateway
  hostnames:
  - web.kubl.lab
  rules:
  - matches:
    - path:
        type: PathPrefix
        value: /
    backendRefs:
    - name: web-svc
      port: 80
```

```bash
kubectl apply -f gateway.yaml
kubectl -n web get gateway,httproute         # PROGRAMMED True
kubectl -n web get svc web-gateway-nginx     # the controller created this service for the gateway
curl -k --resolve web.kubl.lab:443:<cluster IP of web-gateway-nginx> https://web.kubl.lab/
kubectl -n web delete ingress web
```

Ingress `pathType: Prefix` becomes `PathPrefix` in the HTTPRoute.

## 13. NetworkPolicy

```bash
kubectl -n payments get netpol
cat /opt/course/13/policy-*.yaml
```

- **a** allows every pod in the namespace `webapp`, not only the frontend. Too much.
- **b** allows pods with `role=frontend` **in** `webapp` (namespaceSelector and podSelector
  in the same `from` entry means AND), only on port 80. That's the one.
- **c** allows `role=frontend` pods from **all** namespaces and on all ports. Too much.

```bash
kubectl apply -f /opt/course/13/policy-b.yaml
kubectl -n webapp exec frontend -- wget -qO- -T 3 http://backend.payments     # works
kubectl -n webapp exec reporting -- wget -qO- -T 3 http://backend.payments    # times out
```

## 14. TLS

An immutable ConfigMap can't be edited, only deleted and created again:

```bash
kubectl -n nginx-static get configmap nginx-config -o yaml > nginx-config.yaml
vim nginx-config.yaml
#   ssl_protocols       TLSv1.3;
#   (delete resourceVersion, uid and creationTimestamp, keep immutable: true)
kubectl -n nginx-static delete configmap nginx-config
kubectl apply -f nginx-config.yaml
kubectl -n nginx-static rollout restart deployment nginx-static
```

Test it from a pod:

```bash
kubectl run tmp --rm -it --restart=Never --image=curlimages/curl -- \
  curl -vk --tls-max 1.2 https://nginx-static.nginx-static     # handshake fails
kubectl run tmp --rm -it --restart=Never --image=curlimages/curl -- \
  curl -k --tlsv1.3 https://nginx-static.nginx-static          # kubl nginx-static
```

The running pods would not see a changed ConfigMap on their own in time (and nginx only reads
its config at start), that's why the rollout restart.

## 15. NodePort

```bash
kubectl -n production edit deployment web-server
#   containers:
#   - name: nginx
#     image: nginx:alpine
#     ports:
#     - name: http
#       containerPort: 80
#       protocol: TCP
```

```yaml
apiVersion: v1
kind: Service
metadata:
  name: web-server-svc
  namespace: production
spec:
  type: NodePort
  selector:
    app: web-server
  ports:
  - port: 80
    targetPort: http
    nodePort: 30080
```

```bash
kubectl apply -f svc.yaml
curl http://worker1:30080
```

`kubectl expose deployment web-server --name=web-server-svc --type=NodePort --port=80 --target-port=http`
creates it as well, then set `nodePort: 30080` with `kubectl edit`.

## 16. StorageClass

```bash
kubectl get storageclass            # local-path is the default right now
```

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: fast-local
  annotations:
    storageclass.kubernetes.io/is-default-class: "true"
provisioner: rancher.io/local-path
volumeBindingMode: WaitForFirstConsumer
reclaimPolicy: Delete
```

```bash
kubectl apply -f sc.yaml
kubectl patch storageclass local-path \
  -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"false"}}}'
kubectl get storageclass            # only fast-local shows (default)
```

## 17. PersistentVolume

```bash
kubectl get pv inventory-pv -o yaml   # 1Gi, ReadWriteOnce, no storageClassName, Available
```

The PV has no StorageClass. A PVC without `storageClassName` would get the default class
(task 16!) and never bind to it, so set it to `""` on purpose:

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: inventory-pvc
  namespace: inventory
spec:
  storageClassName: ""
  volumeName: inventory-pv
  accessModes:
  - ReadWriteOnce
  resources:
    requests:
      storage: 1Gi
```

```bash
kubectl apply -f pvc.yaml
kubectl -n inventory get pvc          # Bound
vim /opt/course/17/inventory-deploy.yaml
#   volumes:
#   - name: data
#     persistentVolumeClaim:
#       claimName: inventory-pvc
kubectl apply -f /opt/course/17/inventory-deploy.yaml
kubectl -n inventory exec deploy/inventory -- cat /usr/share/nginx/html/index.html
```
