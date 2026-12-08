#!/usr/bin/env bash
# kubl-labs: CKA practice lab on Proxmox VE (run as root on the Proxmox host)
#
#   bash cka-lab.sh create    cp1 + worker1 + worker2 (Ubuntu 24.04, kubeadm cluster), snapshot "clean"
#   bash cka-lab.sh exam 1    reset and start mock exam 1, then: bash cka-lab.sh grade
#   bash cka-lab.sh reset     back to the snapshot "clean"
#   bash cka-lab.sh destroy   delete the lab
#
# Login on all VMs: ubuntu / ubuntu   (ssh ubuntu@10.79.0.11, kubectl works there)
set -euo pipefail

# ---- settings: change here or set as environment variables -------------------
LAB="cka"
NET="${NET:-10.79.0}"                 # lab network ${NET}.0/24, gateway ${NET}.1
VNET="${VNET:-kublck}"                # Proxmox SDN VNet (max. 8 characters)
CP_MEM="${CP_MEM:-4096}"
WORKER_MEM="${WORKER_MEM:-2048}"
# One minor version below the current exam version, so the upgrade task is a real upgrade.
K8S_VERSION="${K8S_VERSION:-1.36}"
POD_CIDR="${POD_CIDR:-10.244.0.0/16}"   # must not overlap with your home network
CALICO_VERSION="${CALICO_VERSION:-v3.33.1}"
METRICS_VERSION="${METRICS_VERSION:-v0.9.1}"
LOCAL_PATH_VERSION="${LOCAL_PATH_VERSION:-v0.0.37}"
HELM_VERSION="${HELM_VERSION:-v4.3.2}"
CLOUD_USER="ubuntu"                   # your login on all VMs
CLOUD_PASSWORD="ubuntu"
DOMAIN="lab.example"
IMG_URL="${IMG_URL:-https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img}"
BUS="virtio"
VM_OPTS=(--serial0 socket)            # Ubuntu cloud images expect a serial port; the console stays the normal display
GRADE_REBOOT=""                       # the CKA doesn't reboot nodes before grading
REMOTE_ENV="export KUBECONFIG=/etc/kubernetes/admin.conf"

#        name          ip  memory       disk
NODES=("cka-cp1      11  $CP_MEM      20G"
       "cka-worker1  21  $WORKER_MEM  20G"
       "cka-worker2  22  $WORKER_MEM  20G")
# -------------------------------------------------------------------------------

LIB="$(dirname "$0")/lib/lab.sh"
[[ -f "$LIB" ]] || { echo "lib/lab.sh not found: clone the whole repository, not only this script" >&2; exit 1; }
# shellcheck source=lib/lab.sh
source "$LIB"

# ==== inside the VMs (run as root) =============================================

# All three VMs: containerd, kubeadm, kubelet, kubectl and a shell like in the exam.
guest_base() {
  local vm="$1" ip="$2" hosts="$3" k8s="$4" pause
  local apt=(apt-get -y -q -o DPkg::Lock::Timeout=600)
  export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
  cloud-init status --wait >/dev/null 2>&1 || true

  hostnamectl set-hostname "${vm#cka-}"
  sed -i '/^127\.0\.1\.1/d' /etc/hosts
  printf '%s\n' "$hosts" >>/etc/hosts

  # log in with a password, also between the nodes
  printf 'PasswordAuthentication yes\n' >/etc/ssh/sshd_config.d/00-lab.conf
  systemctl restart ssh.service

  # no automatic updates: they would change the lab and lock apt during an exam
  systemctl disable --now unattended-upgrades.service apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true

  # what kubeadm expects from a node
  swapoff -a
  sed -i '/\sswap\s/ s/^#*/#/' /etc/fstab
  printf 'overlay\nbr_netfilter\n' >/etc/modules-load.d/k8s.conf
  modprobe overlay
  modprobe br_netfilter
  printf 'net.bridge.bridge-nf-call-iptables = 1\nnet.bridge.bridge-nf-call-ip6tables = 1\nnet.ipv4.ip_forward = 1\n' >/etc/sysctl.d/k8s.conf
  sysctl -q --system

  # Kubernetes packages from pkgs.k8s.io, containerd from Ubuntu (2.x in noble-updates)
  install -d -m 755 /etc/apt/keyrings
  curl -fsSL "https://pkgs.k8s.io/core:/stable:/v$k8s/deb/Release.key" |
    gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
  echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v$k8s/deb/ /" \
    >/etc/apt/sources.list.d/kubernetes.list
  "${apt[@]}" update
  "${apt[@]}" install containerd kubelet kubeadm kubectl cri-tools bash-completion vim bind9-dnsutils
  apt-mark hold kubelet kubeadm kubectl >/dev/null
  # Kubernetes 1.36 and newer need containerd 2
  [[ "$(containerd --version)" =~ [[:space:]]v?2\. ]] || { echo "containerd 2 is needed, got: $(containerd --version)"; exit 1; }

  # containerd: systemd cgroups and the pause image that kubeadm wants
  pause="$(kubeadm config images list --kubernetes-version "$(kubeadm version -o short)" | grep /pause:)"
  install -d -m 755 /etc/containerd
  containerd config default >/etc/containerd/config.toml
  sed -i -e 's/SystemdCgroup = false/SystemdCgroup = true/' \
    -e "s|^\(\s*sandbox\(_image\)\? = \).*|\1'$pause'|" /etc/containerd/config.toml
  grep -q 'SystemdCgroup = true' /etc/containerd/config.toml || { echo "could not set SystemdCgroup in containerd"; exit 1; }
  systemctl enable containerd
  systemctl restart containerd
  printf 'runtime-endpoint: unix:///run/containerd/containerd.sock\nimage-endpoint: unix:///run/containerd/containerd.sock\n' >/etc/crictl.yaml
  systemctl enable kubelet

  # shell like in the exam: alias k and completion
  cat >>/etc/bash.bashrc <<'EOF'

# kubl-labs: like in the CKA exam
alias k=kubectl
source <(kubectl completion bash)
complete -o default -F __start_kubectl k
EOF

  # from now on cloud-init must not touch the VM anymore
  touch /etc/cloud/cloud-init.disabled
}

# cp1: kubeadm init and Calico.
guest_cp() {
  local vm="$1" ip="$2" pods="$3" calico="$4" ver home
  ver="$(kubeadm version -o short)"
  kubeadm config images pull --kubernetes-version "$ver"
  kubeadm init --kubernetes-version "$ver" --apiserver-advertise-address "$ip" --pod-network-cidr "$pods"

  # kubectl for root and ubuntu
  for home in /root /home/ubuntu; do
    install -d -m 700 "$home/.kube"
    install -m 600 /etc/kubernetes/admin.conf "$home/.kube/config"
  done
  chown -R ubuntu:ubuntu /home/ubuntu/.kube
  export KUBECONFIG=/etc/kubernetes/admin.conf

  # Calico (supports NetworkPolicies), with our pod network
  curl -fsSL -o /tmp/calico.yaml "https://raw.githubusercontent.com/projectcalico/calico/$calico/manifests/calico.yaml"
  sed -i -e 's|# - name: CALICO_IPV4POOL_CIDR|- name: CALICO_IPV4POOL_CIDR|' \
    -e "s|#   value: \"192.168.0.0/16\"|  value: \"$pods\"|" /tmp/calico.yaml
  grep -q "value: \"$pods\"" /tmp/calico.yaml || { echo "could not set the pod network in calico.yaml"; exit 1; }
  kubectl create -f /tmp/calico.yaml >/dev/null   # create, not apply: the CRDs are too big for apply
  rm -f /tmp/calico.yaml
}

# worker1 and worker2: join the cluster (the join command comes as arguments).
guest_worker() {
  shift 2
  "$@"
}

# cp1: the add-ons that most tasks need, then a check that the cluster really works.
guest_addons() {
  local vm="$1" ip="$2" metrics="$3" localpath="$4" helm="$5" etcd dns i
  export KUBECONFIG=/etc/kubernetes/admin.conf
  kubectl wait --for=condition=Ready node --all --timeout=600s

  # metrics-server (kubectl top); the kubelets have self-signed certificates
  kubectl apply -f "https://github.com/kubernetes-sigs/metrics-server/releases/download/$metrics/components.yaml"
  kubectl -n kube-system patch deployment metrics-server --type=json \
    -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'

  # local-path StorageClass (default), for PVC tasks
  kubectl apply -f "https://raw.githubusercontent.com/rancher/local-path-provisioner/$localpath/deploy/local-path-storage.yaml"
  kubectl patch storageclass local-path -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'

  # Helm
  curl -fsSL "https://get.helm.sh/helm-$helm-linux-amd64.tar.gz" | tar -xz -C /tmp linux-amd64/helm
  install /tmp/linux-amd64/helm /usr/local/bin/helm
  rm -rf /tmp/linux-amd64

  # etcdctl and etcdutl, the same version as the cluster's etcd
  etcd="$(kubeadm config images list --kubernetes-version "$(kubeadm version -o short)" | sed -n 's|.*/etcd:v\{0,1\}\([0-9.]*\).*|\1|p')"
  curl -fsSL "https://github.com/etcd-io/etcd/releases/download/v$etcd/etcd-v$etcd-linux-amd64.tar.gz" | tar -xz -C /tmp
  install "/tmp/etcd-v$etcd-linux-amd64/etcdctl" "/tmp/etcd-v$etcd-linux-amd64/etcdutl" /usr/local/bin/
  rm -rf "/tmp/etcd-v$etcd-linux-amd64"

  # everything has to run
  kubectl -n kube-system rollout status daemonset/calico-node --timeout=600s
  for i in calico-kube-controllers coredns metrics-server; do
    kubectl -n kube-system rollout status "deployment/$i" --timeout=600s
  done
  kubectl -n local-path-storage rollout status deployment/local-path-provisioner --timeout=300s

  # cluster DNS works (pod network, CoreDNS and its way to the internet)
  dns="$(kubectl -n kube-system get service kube-dns -o jsonpath='{.spec.clusterIP}')"
  for ((i = 0; i < 30; i++)); do
    [[ -n "$(dig +short +time=2 @"$dns" kubernetes.default.svc.cluster.local)" ]] &&
      [[ -n "$(dig +short +time=2 @"$dns" kubernetes.io)" ]] && break
    sleep 5
  done
  ((i < 30)) || { echo "cluster DNS doesn't work"; exit 1; }

  # kubectl top works
  for ((i = 0; i < 30; i++)); do kubectl top nodes >/dev/null 2>&1 && break; sleep 10; done
  kubectl top nodes
}

# ==== hooks for lib/lab.sh =====================================================

lab_options() { [[ $# -eq 0 ]] || die "unknown option $1"; }

lab_build() {
  local n ip hosts="" join
  for n in "${NODES[@]}"; do
    read -r n ip _ <<<"$n"; n="${n#cka-}"
    hosts+="$NET.$ip $n.$DOMAIN $n"$'\n'
  done

  say "Preparing the nodes (containerd, kubeadm, kubelet, kubectl v$K8S_VERSION)"
  on_all guest_base "${hosts%$'\n'}" "$K8S_VERSION"
  say "Creating the cluster on cp1 (kubeadm init, Calico)"
  on_nodes cp1 guest_cp "$POD_CIDR" "$CALICO_VERSION"
  say "Joining worker1 and worker2"
  join="$(remote_script "$(node_ip cp1)" 'kubeadm token create --print-join-command' 2>>"$LOG/cka-cp1.log")" ||
    die "could not create a join token on cp1 (log: $LOG/cka-cp1.log)"
  # shellcheck disable=SC2086  # the join command is split into its words on purpose
  on_nodes "worker1 worker2" guest_worker $join
  say "Installing metrics-server, local-path storage, Helm and etcdctl"
  on_nodes cp1 guest_addons "$METRICS_VERSION" "$LOCAL_PATH_VERSION" "$HELM_VERSION"
}

# After every boot: wait until all nodes are Ready and the system pods run.
lab_wait() {
  say "Waiting for Kubernetes"
  remote_script "$(node_ip cp1)" "$REMOTE_ENV
set -e
for i in \$(seq 60); do kubectl get --raw=/readyz >/dev/null 2>&1 && break; sleep 5; done
# right after a boot the API still shows the old status from before the shutdown
sleep 30
kubectl wait --for=condition=Ready node --all --timeout=300s
kubectl -n kube-system wait --for=condition=Ready pod --all --timeout=300s" >>"$LOG/cka-cp1.log" 2>&1 ||
    die "the cluster did not come up (log: $LOG/cka-cp1.log). Look at it on cp1: kubectl get nodes,pods -A"
  ok "all nodes are Ready"
}

lab_summary() {
  cat <<EOF

  Lab is ready.

    cp1.$DOMAIN       $NET.11   control plane (kubectl, helm and etcdctl are here)
    worker1.$DOMAIN   $NET.21   worker
    worker2.$DOMAIN   $NET.22   worker

    Login:    ubuntu / ubuntu      e.g.  ssh ubuntu@$NET.11   (from this Proxmox host)
              sudo -i for root, the nodes reach each other by name: ssh worker1
    Practice: bash $SCRIPT exam
    Reset:    bash $SCRIPT reset
    Delete:   bash $SCRIPT destroy

EOF
}

lab_main "$@"
