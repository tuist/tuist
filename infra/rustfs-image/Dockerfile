# Upstream RustFS with infra/rustfs-image/patches applied. build.sh passes the
# pins from source.env; see README.md.
ARG RUST_IMAGE
ARG BASE_IMAGE

FROM ${RUST_IMAGE} AS source
ARG RUSTFS_REPOSITORY
ARG RUSTFS_TAG
ARG RUSTFS_COMMIT
RUN apt-get update && apt-get install -y --no-install-recommends musl-tools protobuf-compiler cmake clang \
  && rm -rf /var/lib/apt/lists/* \
  && rustup target add x86_64-unknown-linux-musl
WORKDIR /src
RUN git clone --depth 1 --branch "$RUSTFS_TAG" "$RUSTFS_REPOSITORY" . \
  && test "$(git rev-parse --short=7 HEAD)" = "$RUSTFS_COMMIT"
COPY patches/ /patches/
RUN for patch in /patches/*.patch; do git apply --verbose "$patch"; done
ENV PROTOC=/usr/bin/protoc \
    CC_x86_64_unknown_linux_musl=musl-gcc \
    RUSTUP_TOOLCHAIN=1.99.1

# The patched quota module's tests, the new regression test included. One of
# them overflows the default test thread stack. Then the TLS listener's config
# test from patch 0002.
FROM source AS test
RUN RUST_MIN_STACK=67108864 cargo test --locked -p rustfs-ecstore --lib bucket::quota::reservation
RUN cargo test --locked -p rustfs --lib startup_server::tests::tls_listener

FROM source AS build
# Upstream's release profile compiles every crate as one codegen unit, and
# rustfs-ecstore's single rustc then peaked at 9.8 GB and hit the runner's
# container memory limit. Four units for that crate alone fit; the rest of
# the binary keeps upstream's profile.
RUN cargo build --release --locked --target x86_64-unknown-linux-musl -p rustfs --bin rustfs \
  --config 'profile.release.package.rustfs-ecstore.codegen-units=4'

FROM ${BASE_IMAGE}
COPY --from=build /src/target/x86_64-unknown-linux-musl/release/rustfs /usr/bin/rustfs
