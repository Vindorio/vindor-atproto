# The site and its command-line tools in one image.
# Erlang and Gleam versions match mise.toml.
FROM erlang:29 AS build
ARG GLEAM_VERSION=1.18.1
# cmake builds a native part of the Kafka client.
RUN apt-get update \
    && apt-get install -y --no-install-recommends cmake \
    && rm -rf /var/lib/apt/lists/*
RUN curl -fsSL "https://github.com/gleam-lang/gleam/releases/download/v${GLEAM_VERSION}/gleam-v${GLEAM_VERSION}-x86_64-unknown-linux-musl.tar.gz" \
    | tar -xz -C /usr/local/bin
WORKDIR /src
COPY gleam.toml manifest.toml ./
RUN gleam deps download
COPY src src
COPY priv priv
RUN gleam export erlang-shipment

FROM erlang:29-slim
# curl fetches the daily SAM.gov file (scripts/refresh.sh).
RUN apt-get update \
    && apt-get install -y --no-install-recommends curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=build /src/build/erlang-shipment /app
COPY scripts /app/scripts
# Inside a container the proxy reaches the app over the container network,
# and there is no `gleam` to run commands with.
# The script is run through `sh` because this Gleam version writes comment
# lines above its `#!` line, so the kernel won't execute it directly.
ENV VINDOR_BIND=0.0.0.0 \
    VINDOR_CMD="sh /app/entrypoint.sh run"
EXPOSE 8080
CMD ["sh", "/app/entrypoint.sh", "run", "serve"]
