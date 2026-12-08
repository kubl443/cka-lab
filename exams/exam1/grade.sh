# shellcheck shell=bash disable=SC2016,SC2034
# CKA mock exam 1: grading. Checks the result in the cluster, not the commands you used.
# Most checks run on cp1 with the admin kubeconfig. Like the real CKA, nothing is rebooted.
PASS_PERCENT=66

# helpers for the checks (sent along with every check)
probe_curl() { kubectl -n kubl-probe exec probe -- curl -s --max-time 5 "$@"; }
to_m() {   # CPU quantity -> millicores
  case "$1" in *m) echo "${1%m}" ;; *) awk -v v="$1" 'BEGIN { printf "%d", v * 1000 }' ;; esac
}
to_mi() {  # memory quantity -> MiB
  case "$1" in
    *Ki) awk -v v="${1%Ki}" 'BEGIN { printf "%d", v / 1024 }' ;;
    *Mi) echo "${1%Mi}" ;;
    *Gi) awk -v v="${1%Gi}" 'BEGIN { printf "%d", v * 1024 }' ;;
    *k)  awk -v v="${1%k}" 'BEGIN { printf "%d", v * 1000 / 1048576 }' ;;
    *M)  awk -v v="${1%M}" 'BEGIN { printf "%d", v * 1000000 / 1048576 }' ;;
    *G)  awk -v v="${1%G}" 'BEGIN { printf "%d", v * 1000000000 / 1048576 }' ;;
    *)   awk -v v="$1" 'BEGIN { printf "%d", v / 1048576 }' ;;
  esac
}
REMOTE_ENV+=$'\n'"$(declare -f probe_curl to_m to_mi)"

task "1. Control plane"
check 5 cp1 "kube-apiserver uses etcd on port 2379 and answers" <<'EOF'
grep -q -- '--etcd-servers=https://127.0.0.1:2379' /etc/kubernetes/manifests/kube-apiserver.yaml
kubectl get --raw=/readyz >/dev/null
EOF
check 4 cp1 "kube-scheduler runs and schedules new pods" <<'EOF'
kubectl -n kube-system wait --for=condition=Ready pod -l component=kube-scheduler --timeout=20s >/dev/null
kubectl -n kubl-probe delete pod sched-test --ignore-not-found >/dev/null
kubectl -n kubl-probe run sched-test --image=busybox:1.37 --restart=Never --command -- true >/dev/null
node=""
for i in $(seq 30); do
  node="$(kubectl -n kubl-probe get pod sched-test -o jsonpath='{.spec.nodeName}')"
  [[ -n "$node" ]] && break
  sleep 2
done
kubectl -n kubl-probe delete pod sched-test --wait=false >/dev/null
[[ -n "$node" ]]
EOF

task "2. Node worker2"
check 4 cp1 "worker2 is Ready" 'kubectl wait --for=condition=Ready node/worker2 --timeout=30s >/dev/null'
check 4 worker2 "kubelet on worker2 runs and starts at boot" <<'EOF'
systemctl is-enabled --quiet kubelet
systemctl is-active --quiet kubelet
EOF

task "3. Pending pods"
check 4 cp1 "shop-web: 3 replicas run on worker1, image and node selector unchanged" <<'EOF'
kubectl -n shop rollout status deploy/shop-web --timeout=30s >/dev/null
[[ "$(kubectl -n shop get deploy shop-web -o jsonpath='{.spec.replicas} {.status.readyReplicas} {.spec.template.spec.containers[0].image} {.spec.template.spec.nodeSelector.kubernetes\.io/hostname}')" == "3 3 nginx:alpine worker1" ]]
[[ "$(kubectl -n shop get pods -l app=shop-web --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u)" == worker1 ]]
EOF
check 3 cp1 "shop-web: same requests in both containers, at least 100m CPU and 300Mi" <<'EOF'
[[ "$(kubectl -n shop get deploy shop-web -o jsonpath='{.status.readyReplicas}')" == 3 ]]
r() { kubectl -n shop get deploy shop-web -o jsonpath="{.spec.template.spec.$1[0].resources.requests.$2}"; }
ic="$(to_m "$(r initContainers cpu)")"; im="$(to_mi "$(r initContainers memory)")"
mc="$(to_m "$(r containers cpu)")"; mm="$(to_mi "$(r containers memory)")"
[[ "$ic" == "$mc" && "$im" == "$mm" ]]
((mc >= 100 && mm >= 300))
EOF

task "4. Service without endpoints"
check 3 cp1 "api-svc has endpoints" \
  '[[ -n "$(kubectl -n api get endpointslices -l kubernetes.io/service-name=api-svc -o jsonpath="{.items[*].endpoints[*].addresses[*]}")" ]]'
check 3 cp1 "http://api-svc.api answers, the Deployment is unchanged" <<'EOF'
probe_curl http://api-svc.api/ | grep -q 'Welcome to nginx'
[[ "$(kubectl -n api get deploy api -o jsonpath='{.spec.template.metadata.labels.app} {.spec.template.spec.containers[0].ports[0].containerPort}')" == "api 80" ]]
EOF

task "5. Helm"
check 3 cp1 "/opt/course/5/cert-manager.yaml: the cert-manager manifests, no CRDs" <<'EOF'
f=/opt/course/5/cert-manager.yaml
grep -q 'kind: Deployment' "$f"
grep -q 'name: cert-manager-webhook' "$f"
grep -q 'namespace: cert-manager' "$f"
if grep -q 'kind: CustomResourceDefinition' "$f"; then exit 1; fi
EOF
check 4 cp1 "release cert-manager v1.21.3 is deployed, all its pods run" <<'EOF'
helm -n cert-manager list --deployed -o json | grep -q '"chart":"cert-manager-v1.21.3"'
for d in cert-manager cert-manager-cainjector cert-manager-webhook; do
  kubectl -n cert-manager wait --for=condition=Available "deploy/$d" --timeout=60s >/dev/null
done
EOF

task "6. CRDs"
check 2 cp1 "crds.txt: all cert-manager CRDs, no others" <<'EOF'
f=/opt/course/6/crds.txt
[[ -s "$f" ]]
crds="$(kubectl get crd -o name | sed 's|.*/||' | grep 'cert-manager\.io$')"
[[ -n "$crds" ]]
for c in $crds; do grep -qw "$c" "$f"; done
if grep -Eq 'projectcalico|gateway\.networking|gateway\.nginx' "$f"; then exit 1; fi
EOF
check 3 cp1 "subject.txt: the documentation of Certificate spec.subject" <<'EOF'
f=/opt/course/6/subject.txt
grep -q 'organizations' "$f"
grep -qi 'subject' "$f"
EOF

task "7. Kustomize"
check 2 cp1 "the overlay builds from the base: namespace shop-prod, nginx:stable-alpine" <<'EOF'
out="$(kubectl kustomize /opt/course/7/overlays/prod)"
grep -q 'namespace: shop-prod' <<<"$out"
grep -q 'image: nginx:stable-alpine' <<<"$out"
grep -q 'replicas: 2' <<<"$out"
EOF
check 4 cp1 "shop-frontend runs in shop-prod with 2 replicas and nginx:stable-alpine" <<'EOF'
kubectl -n shop-prod rollout status deploy/shop-frontend --timeout=30s >/dev/null
[[ "$(kubectl -n shop-prod get deploy shop-frontend -o jsonpath='{.spec.replicas} {.status.readyReplicas} {.spec.template.spec.containers[0].image}')" == "2 2 nginx:stable-alpine" ]]
kubectl -n shop-prod get service shop-frontend >/dev/null
EOF

task "8. Prepare worker1"
check 2 worker1 "the package cri-dockerd is installed" \
  '[[ "$(dpkg-query -W -f="\${Status}" cri-dockerd 2>/dev/null)" == "install ok installed" ]]'
check 2 worker1 "cri-docker runs and starts at boot" <<'EOF'
systemctl is-enabled --quiet cri-docker
systemctl is-active --quiet cri-docker
EOF
check 3 worker1 "the four kernel parameters are set now and permanently" <<'EOF'
conf="$(cat /etc/sysctl.conf /etc/sysctl.d/*.conf 2>/dev/null | tr -d ' \t')"
for kv in net.bridge.bridge-nf-call-iptables=1 net.ipv6.conf.all.forwarding=1 net.ipv4.ip_forward=1 net.netfilter.nf_conntrack_max=131072; do
  [[ "$(sysctl -n "${kv%=*}")" == "${kv#*=}" ]]
  grep -qx "$kv" <<<"$conf"
done
EOF

task "9. Autoscaling"
check 3 cp1 "api-hpa: api-server, 1 to 4 replicas, 50 % CPU" \
  '[[ "$(kubectl -n autoscale get hpa api-hpa -o jsonpath="{.spec.scaleTargetRef.kind}/{.spec.scaleTargetRef.name} {.spec.minReplicas} {.spec.maxReplicas} {.spec.metrics[0].resource.name} {.spec.metrics[0].resource.target.averageUtilization}")" == "Deployment/api-server 1 4 cpu 50" ]]'
check 2 cp1 "api-hpa waits 60 seconds before scaling down" \
  '[[ "$(kubectl -n autoscale get hpa api-hpa -o jsonpath="{.spec.behavior.scaleDown.stabilizationWindowSeconds}")" == 60 ]]'

task "10. PriorityClass"
check 2 cp1 "PriorityClass high-priority has the value 49999" \
  '[[ "$(kubectl get priorityclass high-priority -o jsonpath="{.value}")" == 49999 ]]'
check 3 cp1 "the pods of busybox-logger run with high-priority" <<'EOF'
kubectl -n priority rollout status deploy/busybox-logger --timeout=30s >/dev/null
[[ "$(kubectl -n priority get deploy busybox-logger -o jsonpath='{.spec.template.spec.priorityClassName}')" == high-priority ]]
p="$(kubectl -n priority get pods -l app=busybox-logger --field-selector=status.phase=Running -o jsonpath='{.items[*].spec.priority}')"
[[ -n "$p" ]]
for v in $p; do [[ "$v" == 49999 ]]; done
EOF

task "11. Sidecar"
check 3 cp1 "log-app has the sidecar log-sidecar (busybox:1.37), both share /var/log/app" <<'EOF'
kubectl -n logging get deploy log-app -o json | python3 -c '
import json, sys
spec = json.load(sys.stdin)["spec"]["template"]["spec"]
cs = spec.get("containers", []) + [c for c in spec.get("initContainers", []) if c.get("restartPolicy") == "Always"]
def vol(c):
    return {m["name"] for m in c.get("volumeMounts", []) if m["mountPath"].rstrip("/") == "/var/log/app"}
side = [c for c in cs if c["name"] == "log-sidecar"]
app = [c for c in spec["containers"] if c["name"] == "app"]
ok = side and app and side[0]["image"] == "busybox:1.37" and vol(side[0]) & vol(app[0])
sys.exit(0 if ok else 1)'
EOF
check 2 cp1 "the log of the app shows up in kubectl logs" <<'EOF'
kubectl -n logging rollout status deploy/log-app --timeout=30s >/dev/null
kubectl -n logging logs deploy/log-app -c log-sidecar --tail=20 | grep -q 'order processed'
EOF

task "12. Ingress to Gateway API"
check 2 cp1 "web-gateway: class nginx, HTTPS on 443 for web.kubl.lab with web-tls, programmed" <<'EOF'
kubectl -n web get gateway web-gateway -o json | python3 -c '
import json, sys
g = json.load(sys.stdin)["spec"]
ok = g.get("gatewayClassName") == "nginx" and any(
    l.get("protocol") == "HTTPS" and l.get("port") == 443 and l.get("hostname") == "web.kubl.lab"
    and any(r.get("name") == "web-tls" for r in l.get("tls", {}).get("certificateRefs", []))
    for l in g.get("listeners", []))
sys.exit(0 if ok else 1)'
kubectl -n web wait --for=condition=Programmed gateway/web-gateway --timeout=30s >/dev/null
EOF
check 3 cp1 "https://web.kubl.lab through the gateway shows the app (HTTPRoute web-route)" <<'EOF'
kubectl -n web get httproute web-route >/dev/null
ip="$(kubectl -n web get service web-gateway-nginx -o jsonpath='{.spec.clusterIP}')"
probe_curl -k --resolve "web.kubl.lab:443:$ip" https://web.kubl.lab/ | grep -q 'served through the gateway'
EOF
check 2 cp1 "the Ingress web is deleted, the HTTPRoute exists" <<'EOF'
kubectl -n web get httproute web-route >/dev/null
if kubectl -n web get ingress web >/dev/null 2>&1; then exit 1; fi
EOF

task "13. NetworkPolicy"
check 4 cp1 "frontend reaches the backend, other pods in webapp don't" <<'EOF'
kubectl -n webapp exec frontend -- wget -q -O /dev/null -T 3 http://backend.payments
if kubectl -n webapp exec reporting -- wget -q -O /dev/null -T 3 http://backend.payments; then exit 1; fi
EOF
check 1 cp1 "exactly policy b (allow-frontend) is applied, default-deny-ingress is unchanged" <<'EOF'
[[ "$(kubectl -n payments get networkpolicy -o jsonpath='{.items[*].metadata.name}' | tr ' ' '\n' | sort | xargs)" == "allow-frontend default-deny-ingress" ]]
[[ "$(kubectl -n payments get networkpolicy default-deny-ingress -o jsonpath='{.spec.podSelector} {.spec.policyTypes}')" == '{} ["Ingress"]' ]]
EOF

task "14. TLS"
check 4 cp1 "nginx-static answers with TLS 1.3 and refuses TLS 1.2" <<'EOF'
probe_curl -k --tlsv1.3 https://nginx-static.nginx-static/ | grep -q 'kubl nginx-static'
if probe_curl -k --tlsv1.2 --tls-max 1.2 https://nginx-static.nginx-static/ >/dev/null 2>&1; then exit 1; fi
EOF

task "15. NodePort"
check 1 cp1 "web-server: the container has the port http (80/TCP)" \
  '[[ "$(kubectl -n production get deploy web-server -o jsonpath="{.spec.template.spec.containers[0].ports[?(@.name==\"http\")].containerPort}")" == 80 ]]'
check 1 cp1 "web-server-svc: NodePort 30080 to the port http" \
  '[[ "$(kubectl -n production get service web-server-svc -o jsonpath="{.spec.type} {.spec.ports[0].nodePort} {.spec.ports[0].targetPort}")" == "NodePort 30080 http" ]]'
check 2 cp1 "nginx answers on port 30080 of the nodes" <<'EOF'
kubectl -n production rollout status deploy/web-server --timeout=30s >/dev/null
curl -s --max-time 5 "http://$LAB_NET.11:30080/" | grep -q 'Welcome to nginx'
curl -s --max-time 5 "http://$LAB_NET.21:30080/" | grep -q 'Welcome to nginx'
EOF

task "16. StorageClass"
check 2 cp1 "fast-local: rancher.io/local-path, WaitForFirstConsumer" \
  '[[ "$(kubectl get storageclass fast-local -o jsonpath="{.provisioner} {.volumeBindingMode}")" == "rancher.io/local-path WaitForFirstConsumer" ]]'
check 2 cp1 "fast-local is the only default StorageClass" <<'EOF'
defaults=""
for sc in $(kubectl get storageclass -o name); do
  [[ "$(kubectl get "$sc" -o jsonpath='{.metadata.annotations.storageclass\.kubernetes\.io/is-default-class}')" == true ]] &&
    defaults+="${sc#*/} "
done
[[ "$defaults" == "fast-local " ]]
EOF

task "17. PersistentVolume"
check 3 cp1 "inventory-pvc is bound to inventory-pv" \
  '[[ "$(kubectl -n inventory get pvc inventory-pvc -o jsonpath="{.status.phase} {.spec.volumeName}")" == "Bound inventory-pv" ]]'
check 3 cp1 "inventory runs with the PVC and shows the old data" <<'EOF'
kubectl -n inventory rollout status deploy/inventory --timeout=30s >/dev/null
[[ "$(kubectl -n inventory get deploy inventory -o jsonpath='{.spec.template.spec.volumes[*].persistentVolumeClaim.claimName}')" == inventory-pvc ]]
kubectl -n inventory exec deploy/inventory -- cat /usr/share/nginx/html/index.html | grep -q '4711 items'
EOF
