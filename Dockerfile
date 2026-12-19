# =============================================================================
# radicle-node-image: the Radicle seed node and its CI broker, in one image.
# =============================================================================
# Stages:
#   radicle  : downloads the pinned Radicle release (rad, radicle-node, git-remote-rad), checks its sha256, unpacks it
#   httpd    : the same for the separate radicle-httpd release (the read-only web API; it has its own version and signer)
#   broker   : builds radicle-ci-broker (cib) from crates.io at the pinned version, with --locked
#   adapter  : builds ci-adapter (the Kubernetes adapter, feature `cluster`) from the pinned commit of its repository
#   runtime  : Alpine with git (radicle-node and the adapter call git) and nothing else
#
# Why Alpine and not distroless: radicle-node, rad and ci-adapter run `git` (upload-pack, archive, show), so the image needs a git binary,
# and a distroless image has none. Everything compiled here is musl, so the runtime needs no glibc. Every base image is pinned by digest
# (multi-arch index); bump the tag and the digest together (`skopeo inspect --format '{{.Digest}}' docker://<image>:<tag>`).
# The image is amd64 only: the node is amd64 and the upstream release is checked per architecture.
# =============================================================================

# ── The Radicle release ──────────────────────────────────────────────────────
FROM docker.io/library/alpine:3.24@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf AS radicle
# The version and the sha256 of its x86_64-unknown-linux-musl tarball move together; the sum is the one published beside the tarball.
ARG RADICLE_VERSION=1.10.3
ARG RADICLE_SHA256=3d78e3ffc17f9e6eca7fcd3acc439f2252060532eb457cf17f2747fed4cc6751
WORKDIR /dl
# The build stops here if the download differs from the pinned sum, so a changed or tampered file never reaches the image.
RUN wget -q -O radicle.tar.xz "https://files.radicle.dev/releases/${RADICLE_VERSION}/radicle-${RADICLE_VERSION}-x86_64-unknown-linux-musl.tar.xz" \
 && echo "${RADICLE_SHA256}  radicle.tar.xz" > radicle.sha256 \
 && sha256sum -c radicle.sha256 \
 && mkdir /out \
 && tar -xJf radicle.tar.xz -C /out --strip-components=1 \
 && ls /out/bin

# ── The HTTP daemon ──────────────────────────────────────────────────────────
FROM docker.io/library/alpine:3.24@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf AS httpd
# radicle-httpd is released on its own (files.radicle.dev/releases/radicle-httpd), signed by a different key from the node's. 0.30.0 was chosen on 2026-12-19: its detached signature
# verifies with `ssh-keygen -Y check-novalidate -n file` against the key the download page lists for the daemon (SHA256:s/6EWLSAoeZWREZxj8vr6FtM6NaDjWhwsGB80eoaSzs), and the sum below is
# the one published beside the tarball. 0.31.0 (2026-11-09) was signed by a key the page does not list yet, so it waits.
ARG HTTPD_VERSION=0.30.0
ARG HTTPD_SHA256=dd16f6f966e62fafee5a6547d1e31c8857c607c5d955380872c9e7a06500285f
WORKDIR /dl
RUN wget -q -O httpd.tar.xz "https://files.radicle.dev/releases/radicle-httpd/${HTTPD_VERSION}/radicle-httpd-${HTTPD_VERSION}-x86_64-unknown-linux-musl.tar.xz" \
 && echo "${HTTPD_SHA256}  httpd.tar.xz" > httpd.sha256 \
 && sha256sum -c httpd.sha256 \
 && mkdir /out \
 && tar -xJf httpd.tar.xz -C /out --strip-components=1 \
 && ls /out/bin

# ── The CI broker ────────────────────────────────────────────────────────────
FROM docker.io/library/rust:1-alpine@sha256:68c96a48cf7f805dc474b7f73379b03b79753d9894bf35d2fbdfa5c59b06e8b0 AS broker
ARG BROKER_VERSION=0.32.1
# musl-dev and a C compiler are what the crates with C parts (ring, libgit2-sys) need on Alpine.
RUN apk add --no-cache musl-dev build-base cmake pkgconf openssl-dev
# --locked builds exactly the lock file the crate was published with.
# The release profile keeps debug information, which made the binary 227 MB; stripping leaves the program unchanged.
RUN cargo install radicle-ci-broker --version "${BROKER_VERSION}" --locked --root /out \
 && strip /out/bin/cib

# ── The Kubernetes adapter ───────────────────────────────────────────────────
FROM docker.io/library/rust:1-alpine@sha256:68c96a48cf7f805dc474b7f73379b03b79753d9894bf35d2fbdfa5c59b06e8b0 AS adapter
# The commit of github.com/meddleware-org/ci-adapter to build; the adapter has no registry release, so the pin is the commit.
ARG CI_ADAPTER_REV=d3fe59f51367d9a427fd4858b62967b8f0c20628
RUN apk add --no-cache musl-dev build-base git
RUN cargo install --git https://github.com/meddleware-org/ci-adapter --rev "${CI_ADAPTER_REV}" --locked --features cluster --root /out ci-adapter \
 && strip /out/bin/ci-adapter

# ── Runtime ──────────────────────────────────────────────────────────────────
FROM docker.io/library/alpine:3.24@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf

ARG VERSION=dev
ARG VENDOR="Meddleware"
ARG DESCRIPTION="The Radicle seed node (radicle-node, rad), its CI broker (cib) and the Kubernetes adapter (ci-adapter), pinned and signed."
ARG SOURCE_URL="https://github.com/meddleware-org/radicle-node-image"
ARG DOCUMENTATION_URL="https://github.com/meddleware-org/radicle-node-image#readme"
ARG IMAGE_URL="https://quay.io/meddleware-org/radicle-node-image"

LABEL org.opencontainers.image.title="radicle-node-image" \
      org.opencontainers.image.description="${DESCRIPTION}" \
      org.opencontainers.image.url="${IMAGE_URL}" \
      org.opencontainers.image.source="${SOURCE_URL}" \
      org.opencontainers.image.documentation="${DOCUMENTATION_URL}" \
      org.opencontainers.image.vendor="${VENDOR}" \
      org.opencontainers.image.licenses="0BSD AND MIT AND Apache-2.0" \
      org.opencontainers.image.version="${VERSION}"

# git is what the node and the adapter call. `apk upgrade` first moves the base's own packages (busybox, musl, ssl) to the fixed revisions Alpine has published since the
# pinned base image was cut, which is what keeps the scan clean between base-image bumps; the build is therefore not byte-reproducible (FU-0255 records that this image is not a consensus candidate).
RUN apk upgrade --no-cache \
 && apk add --no-cache git \
 && mkdir -p /var/lib/radicle \
 && chown 65532:65532 /var/lib/radicle
COPY --from=radicle /out/bin/rad /out/bin/radicle-node /out/bin/git-remote-rad /usr/local/bin/
COPY --from=httpd /out/bin/radicle-httpd /usr/local/bin/
COPY --from=broker /out/bin/cib /usr/local/bin/cib
COPY --from=adapter /out/bin/ci-adapter /usr/local/bin/ci-adapter
# This repository's own licence (0BSD). The upstream tarball ships no licence texts; Radicle and the broker are MIT or Apache-2.0 (see the README).
COPY LICENSE /usr/share/licenses/radicle-node-image/LICENSE

# 65532 matches the pod's runAsUser and the volume's fsGroup. RAD_HOME is the volume the StatefulSet mounts.
USER 65532:65532
ENV RAD_HOME=/var/lib/radicle
WORKDIR /var/lib/radicle
EXPOSE 8776 8080
ENTRYPOINT ["/usr/local/bin/radicle-node"]
