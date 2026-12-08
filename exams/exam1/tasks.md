# CKA mock exam 1 (17 tasks, 2 hours)

One kubeadm cluster, Kubernetes v1.36, Calico as CNI:

| Node | Address | Role |
|---|---|---|
| `cp1` | 10.79.0.11 | control plane, work here: `ssh ubuntu@10.79.0.11` |
| `worker1` | 10.79.0.21 | worker |
| `worker2` | 10.79.0.22 | worker |

Login everywhere: `ubuntu` / `ubuntu`, `sudo -i` for root. From cp1: `ssh worker1`, `ssh worker2`.
`kubectl` (alias `k`), `helm` and `etcdctl` are on cp1. Files for the tasks are in `/opt/course/`.

You need 66 of 100 points. Points are in brackets. The Kubernetes documentation
(kubernetes.io/docs, helm.sh/docs, gateway-api.sigs.k8s.io) is allowed, like in the exam.
Don't change the namespace `kubl-probe`, the grader uses it.

**Start with task 1.** The API server is down, nothing else works before it runs again.
After that the order is up to you.

---

## Troubleshooting

**1. Control plane (9)**
The cluster was moved to new hardware and since then `kubectl` gets no answer. Find out
why and repair the control plane, so that the API server works again and new pods get
scheduled. Fix the cause, don't rebuild the cluster.

**2. Node worker2 (8)**
`worker2` is `NotReady`. Repair it. The fix has to survive a reboot of worker2.

**3. Pending pods (7)**
The Deployment `shop-web` in the namespace `shop` should run 3 replicas on `worker1`, but
only one pod starts. Change the resource requests so that all 3 pods run on worker1:
- the init container and the main container get the same requests
- each container requests at least `100m` CPU and `300Mi` memory
- don't change the replicas, the image or the node selector

You may scale the Deployment down temporarily while you change it.

**4. Service without endpoints (6)**
In the namespace `api`, the Service `api-svc` should send traffic on port 80 to the pods of
the Deployment `api`, but it doesn't work. Repair the Service. Don't change the Deployment.

## Cluster architecture, installation and configuration

**5. Helm (7)**
The CRDs of cert-manager are already installed in the cluster. Use the chart
`oci://quay.io/jetstack/charts/cert-manager` in version `v1.21.3`:
- render its manifests for the release name `cert-manager` and the namespace `cert-manager`
  into the file `/opt/course/5/cert-manager.yaml`. The file must not contain any CRDs.
- install it as the release `cert-manager` in the namespace `cert-manager`, without
  installing the CRDs again. All cert-manager pods have to run.

**6. CRDs (5)**
- Write the names of all CRDs that belong to cert-manager into `/opt/course/6/crds.txt`,
  one per line. No other CRDs.
- Write the documentation of the field `spec.subject` of the cert-manager resource
  `Certificate` into `/opt/course/6/subject.txt`. Use kubectl for that.

**7. Kustomize (6)**
`/opt/course/7/base` contains a kustomization for the app `shop-frontend`. Create an overlay
in `/opt/course/7/overlays/prod` that uses the base and
- puts everything into the namespace `shop-prod` (exists already)
- uses the image `nginx:stable-alpine`
- runs 2 replicas

Apply the overlay with kubectl. Don't change the files in `base`.

**8. Prepare worker1 for Docker (7)**
On `worker1`, Docker is installed. Prepare the node for cri-dockerd:
- install the package `/opt/packages/cri-dockerd.deb` with dpkg
- the service `cri-docker` runs and starts at boot
- set these kernel parameters, now and permanently:
  - `net.bridge.bridge-nf-call-iptables = 1`
  - `net.ipv6.conf.all.forwarding = 1`
  - `net.ipv4.ip_forward = 1`
  - `net.netfilter.nf_conntrack_max = 131072`

## Workloads and scheduling

**9. Autoscaling (5)**
In the namespace `autoscale`, create a HorizontalPodAutoscaler `api-hpa` for the Deployment
`api-server`: between 1 and 4 replicas, 50 % average CPU utilization as target. When the load
goes down, it waits 60 seconds before it scales down.

**10. PriorityClass (5)**
Create a PriorityClass `high-priority` for user workloads. Its value is exactly one less than
the highest existing user-defined PriorityClass (the `system-` classes don't count).
Then change the Deployment `busybox-logger` in the namespace `priority` so that its pods use
`high-priority`. The pods have to run with the new priority.

**11. Sidecar (5)**
The Deployment `log-app` in the namespace `logging` writes its log to
`/var/log/app/app.log` inside the container. Add a sidecar container `log-sidecar` with the
image `busybox:1.37` that runs `tail -f /var/log/app/app.log`, so that the log shows up in
`kubectl logs`. Both containers share the directory `/var/log/app`.

## Services and networking

**12. Ingress to Gateway API (7)**
The app in the namespace `web` is published with the Ingress `web` (HTTPS, host
`web.kubl.lab`). Move it to the Gateway API:
- a Gateway `web-gateway` in the namespace `web` with the GatewayClass `nginx`. It listens
  for HTTPS on port 443 for the host `web.kubl.lab` and uses the same TLS Secret as the Ingress.
- an HTTPRoute `web-route` that sends the same host and path to the same backend as the Ingress
- when it works, delete the Ingress `web`

**13. NetworkPolicy (5)**
In the namespace `payments`, all incoming traffic is denied. The pod `frontend` in the
namespace `webapp` has to reach the backend (`http://backend.payments`) again.
`/opt/course/13/` has three NetworkPolicies. Apply exactly one of them: the one that allows
the least and still works. Don't change or delete the existing policy.

**14. TLS (4)**
The Deployment `nginx-static` in the namespace `nginx-static` serves HTTPS with the
ConfigMap `nginx-config`. From now on, only TLS 1.3 is allowed, TLS 1.2 not anymore.
The running pods have to use the new configuration.

**15. NodePort (4)**
In the namespace `production`, the Deployment `web-server` runs nginx on port 80:
- add the port to the container as `http` (80/TCP)
- create a Service `web-server-svc` of type NodePort that uses the port `http` and is
  reachable on every node on port `30080`

## Storage

**16. StorageClass (4)**
Create a StorageClass `fast-local` with the provisioner `rancher.io/local-path` and the
binding mode `WaitForFirstConsumer`. It becomes the default StorageClass, and the only one.

**17. PersistentVolume (6)**
The app `inventory` was deleted, but its data is still on the PersistentVolume `inventory-pv`.
- create a PVC `inventory-pvc` in the namespace `inventory` that binds exactly this PV
- `/opt/course/17/inventory-deploy.yaml` is the old Deployment. Change it so that the
  container mounts the PVC at `/usr/share/nginx/html`, and apply it. The pod has to run and
  show the old data.
