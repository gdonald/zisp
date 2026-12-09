# The image the home lab's Jenkins runs ./test.sh in: Zig, plus kcov for
# `zig build coverage` and Python for test.sh's coverage summary.
#
# The base is pinned by digest, since a tag can be moved to point at a
# different image.
FROM debian@sha256:913f6706df59a68922d1dd08f78c2476560a8d367897200a6005b00e5f67c2d5

ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install --no-install-recommends -y \
      ca-certificates \
      curl \
      kcov \
      python3 \
      xz-utils \
    && rm -rf /var/lib/apt/lists/*

# The version and checksums are the ones https://ziglang.org/download/index.json
# lists for each tarball.
ARG ZIG_VERSION=0.17.1
ARG TARGETARCH
RUN case "$TARGETARCH" in \
      amd64) zig_arch=x86_64 ; zig_sha256=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a ;; \
      arm64) zig_arch=aarch64 ; zig_sha256=a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795 ;; \
      *) echo "no Zig tarball for $TARGETARCH" >&2; exit 1 ;; \
    esac \
    && curl -fsSL -o /tmp/zig.tar.xz \
         "https://ziglang.org/download/$ZIG_VERSION/zig-$zig_arch-linux-$ZIG_VERSION.tar.xz" \
    && echo "$zig_sha256  /tmp/zig.tar.xz" | sha256sum -c - \
    && mkdir -p /opt/zig \
    && tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1 \
    && rm /tmp/zig.tar.xz \
    && ln -s /opt/zig/zig /usr/local/bin/zig

WORKDIR /workspace
