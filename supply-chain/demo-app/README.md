# Demo App

Minimal dependency-free Go HTTP service used by the Project 4 supply-chain
workflow.

| Property | Value |
| --- | --- |
| Module | `github.com/kpdagrt22/k8s-runtime-supplychain-hardening/supply-chain/demo-app` |
| Builder image | `golang:1.27.5-bookworm` pinned by index digest in `Dockerfile` |
| Runtime image | `gcr.io/distroless/static-debian12:nonroot` pinned by index digest |
| User | `65532:65532` (non-root) |
| Port | `8080` |
| Endpoints | `GET /healthz`, `GET /readyz`, `GET /` |
| Dependencies | Go standard library only (no third-party modules) |
| Reference manifest | `supply-chain/demo-app/kubernetes.yaml` (hardened Deployment, Service, NetworkPolicy in `apps`) |

Run locally with Go 1.27+:

```bash
cd supply-chain/demo-app
go test ./...
DEMO_ADDR=:8080 go run .
curl -fsS http://127.0.0.1:8080/healthz
```
