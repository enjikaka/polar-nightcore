FROM debian:bookworm-slim AS build

ARG WASMTIME_VERSION=51.0.2
# SHA-256 of the official release archives. wasmtime 51.0.2 published 2026-12-17.
ARG WASMTIME_SHA256_X86_64=e612cc8230a5c48671944e35d5f49ebe485c4280ab5caed201ec52b6e5f6ebfe
ARG WASMTIME_SHA256_AARCH64=fdf4d72d805860fe370c1f97d4ff92558525f817a58d0f0020add8479bc6f875
ARG WASM_TOOLS_VERSION=1.261.0
ARG WASM_TOOLS_SHA256_X86_64=ad62b2176037e93e1348cb65d6212d128ca9f097b63d155569f25215818ff7b1
ARG WASM_TOOLS_SHA256_AARCH64=6f19389a69e21c7dbd2a4e7ae72f807dc999988b48782c706c4102bad3e44487
ARG WASI_HTTP_SHA256=95a6da213c7f0e30d34e40a2032508b2281d751b6027f57521564dbb348db16f

RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates curl xz-utils gzip tar \
  && rm -rf /var/lib/apt/lists/* \
  && arch="$(uname -m)" \
  && case "$arch" in \
    x86_64) target="x86_64-linux"; wt_sha="${WASMTIME_SHA256_X86_64}"; tools_sha="${WASM_TOOLS_SHA256_X86_64}" ;; \
    aarch64|arm64) target="aarch64-linux"; wt_sha="${WASMTIME_SHA256_AARCH64}"; tools_sha="${WASM_TOOLS_SHA256_AARCH64}" ;; \
    *) echo "Unsupported architecture: $arch" >&2; exit 1 ;; \
  esac \
  && curl -fsSL "https://github.com/bytecodealliance/wasmtime/releases/download/v${WASMTIME_VERSION}/wasmtime-v${WASMTIME_VERSION}-${target}.tar.xz" -o /tmp/wasmtime.tar.xz \
  && echo "${wt_sha}  /tmp/wasmtime.tar.xz" | sha256sum -c - \
  && tar -xJf /tmp/wasmtime.tar.xz -C /tmp \
  && mv /tmp/wasmtime-v${WASMTIME_VERSION}-${target}/wasmtime /usr/local/bin/wasmtime \
  && curl -fsSL "https://github.com/bytecodealliance/wasm-tools/releases/download/v${WASM_TOOLS_VERSION}/wasm-tools-${WASM_TOOLS_VERSION}-${target}.tar.gz" -o /tmp/wasm-tools.tar.gz \
  && echo "${tools_sha}  /tmp/wasm-tools.tar.gz" | sha256sum -c - \
  && tar -xzf /tmp/wasm-tools.tar.gz -C /tmp \
  && mv /tmp/wasm-tools-${WASM_TOOLS_VERSION}-${target}/wasm-tools /usr/local/bin/wasm-tools \
  && rm -rf /tmp/wasmtime* /tmp/wasm-tools*

WORKDIR /src
COPY nightcore-api.wat ./nightcore-api.wat
COPY wit/nightcore.wit ./nightcore.wit
RUN curl -fsSL https://github.com/WebAssembly/wasi-http/archive/refs/tags/v0.2.8.tar.gz -o /tmp/wasi-http.tar.gz \
  && echo "${WASI_HTTP_SHA256}  /tmp/wasi-http.tar.gz" | sha256sum -c - \
  && tar -xzf /tmp/wasi-http.tar.gz -C /tmp \
  && cp nightcore.wit /tmp/wasi-http-0.2.8/wit/nightcore.wit \
  && wasm-tools parse nightcore-api.wat -o nightcore-api.core.wasm \
  && wasm-tools component embed /tmp/wasi-http-0.2.8/wit nightcore-api.core.wasm \
      --world wasi:http/nightcore --emit-canonical-names -o nightcore-api.embed.wasm \
  && wasm-tools component new nightcore-api.embed.wasm -o nightcore-api.wasm \
  && wasmtime compile nightcore-api.wasm -o nightcore-api.cwasm

FROM debian:bookworm-slim
RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates \
  && rm -rf /var/lib/apt/lists/* \
  && useradd --system --no-create-home nightcore
COPY --from=build /usr/local/bin/wasmtime /usr/local/bin/wasmtime
WORKDIR /app
COPY --from=build /src/nightcore-api.cwasm ./nightcore-api.cwasm
USER nightcore
ENV TOKIO_WORKER_THREADS=2 HOME=/tmp
EXPOSE 8080
# Runtime environment (passed in, not baked into the image):
#   POLAR_ENV                 production (default if unset) or sandbox
#   POLAR_ACCESS_TOKEN        checkout only; not sent on validate or use
#   POLAR_PRODUCT_ID          checkout
#   POLAR_ORGANIZATION_ID     validate and use
#   POLAR_BENEFIT_ID          validate and use; keys for other benefits are rejected
# There is no SANDBOX_* pair. Sandbox is a separate deployment with
# POLAR_ENV=sandbox and that deployment's own POLAR_* values.
# Outbound Polar calls time out in the guest (5s connect, 10s first byte, 5s between chunks).
ENTRYPOINT ["/usr/local/bin/wasmtime", "serve", "--allow-precompiled", "-S", "cli", \
  "--env", "POLAR_ENV", \
  "--env", "POLAR_ACCESS_TOKEN", \
  "--env", "POLAR_PRODUCT_ID", \
  "--env", "POLAR_ORGANIZATION_ID", \
  "--env", "POLAR_BENEFIT_ID", \
  "--max-instance-reuse-count", "128", \
  "--max-instance-concurrent-reuse-count", "1", \
  "--idle-instance-timeout", "60s", \
  "--addr", "0.0.0.0:8080", \
  "/app/nightcore-api.cwasm"]
