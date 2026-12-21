# EKS AL2023 + nodeadm gVisor Setup

Files:

- `containerd-gvisor.toml` — containerd 2.x `version = 3` runtime block using
  `io.containerd.cri.v1.runtime` and `io.containerd.runsc.v1`.
- `nodeadm-drop-in.yaml` — equivalent `node.eks.aws/v1alpha1` `NodeConfig`
  drop-in for `/etc/eks/nodeadm.d/99-gvisor.yaml`.
- `install-gvisor.sh` — root user-data script that downloads pinned gVisor
  `release-20261221.0`, verifies SHA256, installs `runsc`,
  `containerd-shim-runsc-v1`, and `gvisor-bin/` into `/usr/local/bin`, and
  writes the nodeadm drop-in.

## AWS nodeadm execution order

On EKS-optimized AL2023 AMIs, `nodeadm-config.service` runs before EC2 user
data and `nodeadm-run.service` runs afterward. The installer must run in user
data before `nodeadm-run`; the drop-in file it writes takes precedence over
user-data config when `nodeadm-run` merges configuration sources. Do not call
`nodeadm init` or restart containerd/kubelet from user data.

For a dedicated Karpenter NodePool, supply the script in the `EC2NodeClass`
`userData` (MIME multi-part with the Karpenter-generated `NodeConfig`), or bake
the artifacts/script into a custom AL2023 AMI. Keep gVisor nodes separate from
general workloads with a dedicated NodePool and taint/toleration.

## Verification on a node

```bash
containerd --version          # must be >= 2.0
runsc --version               # should report release-20261221.0
ls -ld /usr/local/bin/runsc /usr/local/bin/containerd-shim-runsc-v1 /usr/local/bin/gvisor-bin
grep -A3 'runtimes.runsc' /etc/containerd/config.toml
```

EKS 1.36 also offers native Nitro Sandbox runtime classes
(`isolated-sandbox`/`confidential-sandbox`) for supported EC2 instance types;
see ADR-002.
