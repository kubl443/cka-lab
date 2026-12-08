# CKA Practice Lab for Proxmox VE

[![ShellCheck](https://github.com/kubl443/cka-lab/actions/workflows/shellcheck.yml/badge.svg)](https://github.com/kubl443/cka-lab/actions/workflows/shellcheck.yml)
![Proxmox VE 8.1+](https://img.shields.io/badge/Proxmox%20VE-8.1%2B-E57000?logo=proxmox&logoColor=white)
![Kubernetes v1.36](https://img.shields.io/badge/Kubernetes-v1.36-326CE5?logo=kubernetes&logoColor=white)
![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)

A hands-on practice lab for the **CKA exam (Certified Kubernetes Administrator)**. One script
builds a 3-node kubeadm cluster on a Proxmox VE host, breaks it on purpose for a mock exam,
grades your work and resets everything to a clean snapshot for the next attempt.

<p align="center">
  <img src="docs/lab-overview.svg" alt="Lab overview: a Proxmox host with cp1, worker1 and worker2 on a NAT network, and the practice cycle create, exam, solve, grade, reset" width="860">
</p>

## Features

- **One command per step:** `create`, `exam`, `grade`, `reset`, `destroy`
- **Exam-like cluster:** kubeadm, containerd, Calico, metrics-server, a local-path
  StorageClass, Helm, etcdctl and crictl, `alias k` with completion, like in the exam
- **Current curriculum:** Gateway API, Helm, Kustomize, CRDs, cri-dockerd, NetworkPolicies,
  HPA, PriorityClasses and broken clusters to repair
- **Automatic grading:** every task is checked in the cluster and scored in points, with real
  connection tests for Services, NetworkPolicies, TLS and the Gateway
- **Clean resets in seconds:** every VM has a snapshot of the clean state
- **Light:** 2 GiB per worker, no tasks that put load on the CPU
- **Safe on your host:** it only touches VMs and network objects it created itself

Tested end to end on Proxmox VE 9: build, unsolved exam (0/100), solved exam (100/100), reset
and cleanup.

## Quick start

On the Proxmox host, as root:

```bash
git clone https://github.com/kubl443/cka-lab.git
cd cka-lab

bash cka-lab.sh create      # build the cluster (about 15 minutes)
bash cka-lab.sh exam 1      # reset, break things, show the tasks (about 5 minutes)
# ... solve the tasks ...
bash cka-lab.sh grade       # check and score
bash cka-lab.sh reset       # back to the clean snapshot
bash cka-lab.sh destroy     # remove the lab completely
```

`bash cka-lab.sh exam` lists all mock exams. The tasks of exam 1 are in
[`exams/exam1/tasks.md`](exams/exam1/tasks.md). Avoid the other files of an exam until you
have done it: they contain the answers.

## The lab

| VM | Address | Role |
|---|---|---|
| `cp1.lab.example` | 10.79.0.11 | control plane: kubectl, helm, etcdctl |
| `worker1.lab.example` | 10.79.0.21 | worker |
| `worker2.lab.example` | 10.79.0.22 | worker |

- Ubuntu 24.04 and Kubernetes v1.36 by default (see [Settings](#settings))
- Login on all VMs: `ubuntu` / `ubuntu`, `sudo -i` for root, the nodes reach each other by name
- Work on cp1: `ssh ubuntu@10.79.0.11` from the Proxmox host

The real exam switches between several clusters. This lab uses one cluster for all tasks,
which is simpler and practices the same skills.

## Mock exam 1

17 tasks, 2 hours, 100 points, 66 to pass, weighted like the
[CKA curriculum](https://github.com/cncf/curriculum):

| Area | Tasks |
|---|---|
| Troubleshooting (30) | API server and scheduler after a migration, a `NotReady` node, `Pending` pods, a Service without endpoints |
| Cluster architecture (25) | Helm with pre-installed CRDs, CRDs and `kubectl explain`, a Kustomize overlay, cri-dockerd and kernel parameters |
| Services and networking (20) | Ingress to Gateway API with TLS, choosing a NetworkPolicy, TLS 1.3 only, NodePort |
| Workloads and scheduling (15) | HPA with a scale-down window, PriorityClass, sidecar container |
| Storage (10) | default StorageClass, binding a PVC to an existing PV |

## Grading

The grader checks the result in the cluster, not the commands you used. Like in the real
exam, nothing is rebooted.

```text
==> Grading exam1, 104 minutes after the start

  12. Ingress to Gateway API
    ✓  2/2   web-gateway: class nginx, HTTPS on 443 for web.kubl.lab with web-tls, programmed
    ✓  3/3   https://web.kubl.lab through the gateway shows the app (HTTPRoute web-route)
    ✗  0/2   the Ingress web is deleted, the HTTPRoute exists

  13. NetworkPolicy
    ✓  4/4   frontend reaches the backend, other pods in webapp don't

  Score: 81 of 100 points (81%), passing needs 66%  ->  PASSED
```

Results are saved in `/root/kubl-labs/cka/results/`.

## Requirements

- Proxmox VE 8.1 or newer (uses Proxmox SDN), run as root on the host
- Storage with snapshot support: LVM-thin, ZFS or a directory storage (qcow2)
- About 9 GB free RAM (the VMs use 8 GB)
- Internet access from the host and the lab network

## Connecting from your PC

The lab network sits behind NAT on the Proxmox host. Add this to `~/.ssh/config` on your PC
(on Windows `C:\Users\<you>\.ssh\config`) and put in the address of your Proxmox host:

```text
Host proxmox
    HostName <proxmox-host>
    User root

Host cp1
    HostName 10.79.0.11
    User ubuntu
    ProxyJump proxmox
```

Then `ssh cp1` works directly.

## Settings

Set them as environment variables, e.g. `STORAGE=local-zfs bash cka-lab.sh create`:

| Variable | Default | Meaning |
|---|---|---|
| `STORAGE` | auto | Proxmox storage for the VM disks |
| `NET` | `10.79.0` | lab network (`/24`) |
| `CP_MEM` / `WORKER_MEM` | `4096` / `2048` | memory per VM in MB |
| `CORES` | `2` | CPU cores per VM |
| `K8S_VERSION` | `1.36` | Kubernetes version. The [CKA page](https://training.linuxfoundation.org/certification/certified-kubernetes-administrator-cka/) names the current exam version, one below it leaves room for an upgrade. |

The versions of Calico, metrics-server, the local-path provisioner and Helm are at the top of
`cka-lab.sh`.

## What it changes on the host

- A Proxmox SDN zone `kubl` (type simple, with NAT) and a VNet `kublck`. If a VNet with that
  name already exists, the script stops instead of using it.
- Three VMs tagged `kubl-labs`. `destroy` only deletes VMs with the lab's names **and** that tag.
- IP forwarding is enabled (`/etc/sysctl.d/99-kubl-labs.conf`)
- `/root/kubl-labs`: the cloud image, an SSH key for the script, logs and grading results
- `destroy` removes the lab addresses from `/root/.ssh/known_hosts`, because a new lab has new
  SSH host keys

If other SDN changes are pending on the host, the script stops instead of applying them.

`destroy` removes everything except `/root/kubl-labs`. To remove that too:
`rm -rf /root/kubl-labs`

The lab uses simple passwords on purpose. The VMs are only reachable through the Proxmox host.

## Troubleshooting

**Something failed:** the script stops and prints the last lines of the log. All logs are in
`/root/kubl-labs/cka/logs/`, the exam setup logs to `exam.log`. To start over: `destroy`,
then `create`.

**The VMs can't reach the internet** (during `create` or an exam setup): a firewall on the
Proxmox host drops forwarded traffic, for example an nftables `forward` chain with
`policy drop`. Allow forwarding for the lab network:

```bash
nft insert rule inet <table> forward iifname "vmbr0" oifname "kublck" ct state established,related accept
nft insert rule inet <table> forward iifname "kublck" oifname "vmbr0" accept
```

**`toomanyrequests` in the exam log:** Docker Hub limits downloads without an account. Wait a
while and start the exam again.

**`REMOTE HOST IDENTIFICATION HAS CHANGED` when you connect:** you connected to an older lab
before. Remove the old key, e.g. `ssh-keygen -R 10.79.0.11`.

**The storage can't take snapshots:** plain LVM doesn't support them. Choose another storage
with `STORAGE=name`.

## Writing your own mock exam

An exam is a folder in `exams/` with four files:

| File | Content |
|---|---|
| `tasks.md` | the task sheet, the first line is the title |
| `setup.sh` | brings the lab into the starting state |
| `grade.sh` | one check per result |
| `solutions.md` | example solutions |

`setup.sh` runs commands as root on a node. On cp1, `kubectl` uses the admin kubeconfig:

```bash
run cp1 <<'EOF'
kubectl create namespace shop
kubectl -n shop create deployment web --image=nginx:alpine --replicas=2
EOF
```

`grade.sh` checks results. Each check has points, a node, a description and code that runs as
root on the node. Every line has to succeed for the points:

```bash
task "3. Scaling"
check 4 cp1 "web runs with 3 replicas" <<'EOF'
[[ "$(kubectl -n shop get deploy web -o jsonpath='{.status.readyReplicas}')" == 3 ]]
EOF
```

## Project structure

```text
cka-lab.sh            entry point: settings, Kubernetes setup, the five commands
lib/lab.sh            Proxmox network, VMs, snapshots, exam runner and grader
exams/exam1/          mock exam 1: tasks, setup, grader, solutions
docs/                 images for this README
```

## Disclaimer

This project is not affiliated with or endorsed by the Linux Foundation or the CNCF. The tasks
are written for this lab and based on the public curriculum, not on real exam content.
Kubernetes and CKA are trademarks of the Linux Foundation.

## License

[MIT](LICENSE) © Konstantin Ubl
