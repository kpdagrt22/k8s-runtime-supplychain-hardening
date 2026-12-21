# Sandboxing with gVisor (`runsc`)

This directory delivers gVisor-based kernel isolation for untrusted MCP agent
and tool workloads on the Project 3 EKS `1.36` / AL2023 platform.

## Files

| File | Purpose |
| --- | --- |
| `runtimeclass-gvisor.yaml` | `node.k8s.io/v1` `RuntimeClass` `gvisor` with containerd handler `runsc` |
| `eks-al2023/` | AL2023 containerd 2.x (`version = 3`) runtime handler config, nodeadm drop-in, and pinned gVisor installer |
| `mcp-agent-pod.yaml` | Hardened untrusted MCP agent pod using `runtimeClassName: gvisor`, `65532:65532`, read-only rootfs, drop ALL, RuntimeDefault seccomp, no SA token, Karpenter workload toleration |
| `networkpolicy.yaml` | Default-deny ingress/egress in `mcp-sandboxed` with explicit DNS, gateway Service, and kubelet-probe allows; IMDS `169.254.169.254` is never allowlisted |
| `tests/kyverno-test.yaml` | Kyverno `ValidatingPolicy` suite test proving `mcp-agent-pod.yaml` passes latest-tag, privileged, and hostPath policies |

## gVisor version and AL2023 install

- **Pinned gVisor release:** `release-20261221.0` (assets and SHA256 verified;
  `gvisor-x86_64.tar.bz2` SHA256
  `e05d5b63a6625fe8305818deda245d67e86b4e6a449bb874c24856783c022fc1`,
  `gvisor-x86_64.tar.zstd` SHA256
  `185384be9823a7e01ed550149468e0ebdb280be48da710101b4559ff936088d4`).
- **Install layout:** the 2026+ release tarball contains `runsc`,
  `containerd-shim-runsc-v1`, and a `gvisor-bin/` directory. `install-gvisor.sh`
  installs all three to `/usr/local/bin` and keeps `gvisor-bin/` beside `runsc`
  (required by `runsc`; the old auto-download fallback was removed in 2026).
- **AL2023 containerd:** AL2023 uses `nodeadm` and containerd 2.x. The runtime
  handler must use TOML `version = 3` and plugin ID
  `io.containerd.cri.v1.runtime`:
  `[plugins."io.containerd.cri.v1.runtime".containerd.runtimes.runsc]` with
  `runtime_type = "io.containerd.runsc.v1"`.
- **Nodeadm setup:** `install-gvisor.sh` is intended to run as root in EC2 user
  data on a new AL2023 node (for example a sandbox-dedicated Karpenter
  `EC2NodeClass` user data script) before `nodeadm-run` executes. It installs
  the binaries, then writes `/etc/eks/nodeadm.d/99-gvisor.yaml` with
  `NodeConfig.spec.containerd.config` inline TOML. `nodeadm-run` merges the
  drop-in over user data and starts containerd/kubelet. Do **not** run
  `nodeadm init`, restart kubelet, or restart containerd from user data.
- **Existing nodes:** changing containerd configuration requires node
  recreation/reboot or a custom AMI built with the artifacts; run nodes in a
  dedicated NodePool rather than mutating shared production nodes.
- **NAT-less EKS:** GitHub release downloads require egress; set
  `GVISOR_RELEASE_BASE_URL` to an internal S3/HTTPS mirror or bake the verified
  artifacts into a custom AL2023 AMI for Project 3's NAT-less VPC.

## Apply and verify (operator procedure, not run by CI)

```bash
kubectl apply -f policies/namespaces/restricted-baseline.yaml
kubectl apply -f sandboxing/runtimeclass-gvisor.yaml
kubectl apply -f sandboxing/networkpolicy.yaml
kubectl apply -f sandboxing/mcp-agent-pod.yaml

# Confirm the pod is running and gVisor is active inside the sandbox.
kubectl -n mcp-sandboxed get pod mcp-agent-sandboxed -o wide
kubectl -n mcp-sandboxed exec mcp-agent-sandboxed -- dmesg | grep -i gvisor

# Confirm containerd registered the runsc handler on the node.
kubectl get runtimeclass gvisor -o yaml
```

## Kyverno policy verification

`mcp-agent-pod.yaml` is tested against the three Project 4 `ValidatingPolicy`
objects (latest-tag, privileged, hostPath):

```bash
kyverno test sandboxing/tests
# or apply directly:
kyverno apply policies/cluster/01-disallow-latest-tag.yaml \
  policies/cluster/02-disallow-privileged.yaml \
  policies/cluster/03-disallow-hostpath.yaml \
  --resource sandboxing/mcp-agent-pod.yaml
```

Current result: **3 tests passed, 0 failed**. The pod uses the live signed demo
image digest as an admitted fixture; replace it with the operator's signed
untrusted MCP agent image digest in real deployments. The `ImageValidatingPolicy`
verification for the GHCR repository scope is exercised by the supply-chain
workflow `cosign verify` step and live admission when registry/Rekor
reachability is available; NAT-less clusters should align the policy and pod
image reference with an ECR mirror.

## EKS 1.36 Nitro Sandbox note

AWS EKS `1.36` now also provides native Nitro Sandbox runtime classes
(`isolated-sandbox` and `confidential-sandbox`) for hardware-isolated pods on
supported EC2 instance types. gVisor (`runsc`) remains the requested
containerd-level user-space kernel sandbox in this repository; see
[ADR-002](../docs/adr/ADR-002-runtime-security-sandboxing-and-benchmarks.md) for
the comparison and tradeoffs (gVisor is portable to existing AL2023 nodes and
does not require Nitro Sandbox-capable instance types).
