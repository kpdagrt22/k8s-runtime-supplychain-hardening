# Base images are pinned to immutable multi-arch index digests verified for
# this repository. The builder compiles a static Go binary; the runtime image
# is distroless, non-root (65532:65532), and contains no shell or package
# manager, giving a minimal CVE surface for the Trivy CRITICAL gate.
FROM --platform=$BUILDPLATFORM golang:1.27.5-bookworm@sha256:d545147393d9f53226bb60624f0f53a6173493c9d3eb456ec800e15b9152036e AS build

WORKDIR /src
COPY go.mod main.go main_test.go ./

ARG TARGETARCH
RUN go test ./... && \
    CGO_ENABLED=0 GOOS=linux GOARCH=$TARGETARCH go build \
      -trimpath \
      -ldflags="-s -w" \
      -o /out/demo-app .

FROM gcr.io/distroless/static-debian12:nonroot@sha256:afa5c872c891853ca7fcf1f12c3edb23f7eeef36189728842dd51042ff57f7ab

LABEL org.opencontainers.image.source="https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening" \
      org.opencontainers.image.description="Project 4 supply-chain demo service" \
      org.opencontainers.image.licenses="Apache-2.0"

WORKDIR /app
COPY --from=build /out/demo-app /app/demo-app

USER 65532:65532
EXPOSE 8080

ENTRYPOINT ["/app/demo-app"]
