FROM golang:1.25-bookworm@sha256:3b4a11519ad929d1e1d261a12cff056f0c85b735253d7d861346b9c6f8b36437 AS build
WORKDIR /src
# Build from the committed go.mod + go.sum so dependency versions (and their
# checksums) are pinned and reproducible, rather than re-resolving them from the
# module proxy at build time. Keep them in sync with `go mod tidy` when the
# client's imports change.
COPY go.mod go.sum ./
RUN go mod download
COPY main.go .
RUN CGO_ENABLED=0 go build -mod=readonly -trimpath -o /client .

FROM gcr.io/distroless/static-debian12:latest@sha256:d75cdd72874d4790092fcb1b058493ecf6bb5bf2b2b897045b00ff01d91843f2
COPY --from=build /client /client
ENTRYPOINT ["/client"]
