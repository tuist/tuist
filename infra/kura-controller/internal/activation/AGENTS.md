# Shared cache activation gateway

This package is a stateless HTTP/gRPC streaming proxy for the wildcard DNS fallback.
- Never store artifacts, spool bodies to disk, replay requests, follow control-plane redirects, or forward credentials to caller-provided URLs.
- Host parsing selects only configured production/canary/staging control planes. The control plane authenticates cache access, checks billing and starts provisioning; the regional backend retains full request authorization.
- Only HTTPS `*.kura.tuist.dev` regional targets are permitted. Stable URLs would loop; custom URLs would relay credentials outside managed infrastructure.
- Keep activation waits, admitted requests, HTTP/2 buffers and network deadlines bounded. Do not read upload bodies while waiting. Cancellation releases admission; overload/timeout use retryable HTTP/gRPC responses.
- Use distinct ingress upstream ports for HTTP and gRPC; one pooled nginx address/port cannot safely mix `proxy_pass` and `grpc_pass`.
- Tests use local control planes and HTTP/2 upstreams. Run `GOWORK=off go test -race ./internal/activation ./cmd/cache-activation` from the controller module.
- Deployment and DNS opt-ins remain off until the rollout in [activation.md](../../activation.md) is validated. No per-account pod or PVC belongs to this gateway.
- Only pre-forwarding 429/503 responses carry `X-Tuist-Cache-Activation: pending`. Strip that header from upstream responses and omit it after proxy failures; it permits safe retries of otherwise non-idempotent uploads.

- Activation waits and proxy streams have separate bounded admission pools. Release the activation slot before streaming. Resolve each request afresh; a host-only routing cache loses origin selection and can retain drained targets.
- Mark cache writes (HTTP PUT/POST, REAPI `Write`, `UpdateActionResult`, `BatchUpdateBlobs`, `SpliceBlob`) with `X-Tuist-Cache-Activation-Write: 1` on the control-plane call. Only a write cancels a drain of an instance that never stored anything; the control plane answers reads during it, and every request once a drain is past teardown, with 404 (gRPC `NOT_FOUND`), a cache miss.
- The only remembered verdicts are control-plane 401/403 refusals, keyed by a digest of control plane, host and Authorization, for one minute in a bounded table. They answer a repeated refused credential locally. Never cache targets, 202s or other statuses.

- Hosted custom-account conflicts direct clients to `TUIST_CACHE_ENDPOINT`: known hosted URLs bypass discovery. Self-hosted servers discover their main endpoint separately.

- Canonicalize request authorities before environment selection and control-plane resolution: lowercase, remove the optional HTTPS port and one trailing DNS dot. Invalid authorities never reach the control plane.

- Both activation ingress routes use the platform nginx-grpc class and its single load balancer. Keep upstream keepalive enabled there: main nginx emits Connection: close, which the Go HTTP/2 listener must reject. Run the real nginx regression with TUIST_TEST_NGINX=/path/to/nginx GOWORK=off go test -race ./internal/activation -run TestNGINXGRPCConnectionHeader; it reproduces the rejection and checks the working stream/trailers.
