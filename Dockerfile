# The versions of Elixir and Erlang are also in .github/workflows/ci.yml
FROM node:26-slim AS npm
WORKDIR /assets
COPY assets/package.json assets/package-lock.json ./
RUN npm ci

FROM hexpm/elixir:1.20.5-erlang-29.2.1-debian-trixie-20261218-slim AS build
RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates gcc git libc6-dev make \
  && rm -rf /var/lib/apt/lists/*
WORKDIR /build
ENV MIX_ENV=prod
RUN mix local.hex --force && mix local.rebar --force

COPY mix.exs mix.lock ./
COPY config/config.exs config/prod.exs config/
RUN mix deps.get --only prod --check-locked && mix deps.compile && mix assets.setup

COPY priv priv
COPY lib lib
COPY assets assets
COPY --from=npm /assets/node_modules assets/node_modules
RUN mix do compile + assets.deploy

COPY config/runtime.exs config/
RUN mix release

FROM docker:29-cli AS docker

FROM debian:trixie-slim
RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates libncurses6 libsctp1 libssl3t64 libstdc++6 \
  && rm -rf /var/lib/apt/lists/*

COPY --from=docker /usr/local/bin/docker /usr/local/bin/
COPY --from=docker /usr/local/libexec/docker/cli-plugins/docker-compose /usr/local/libexec/docker/cli-plugins/
COPY --from=build /build/_build/prod/rel/host /opt/host
COPY docker/entrypoint.sh /usr/local/bin/host-entrypoint

ENV LANG=C.UTF-8 \
  HOST_CONTAINER=true \
  PHX_SERVER=true \
  DATABASE_PATH=/var/lib/host/host.db \
  RELEASE_DISTRIBUTION=none \
  RELEASE_TMP=/tmp \
  HOME=/var/lib/host \
  PUID=1000 \
  PGID=1000

# How Host shows its own container: not as an app on the home screen
LABEL host.name="Host" host.helper="true" \
  org.opencontainers.image.licenses="MIT" \
  org.opencontainers.image.source="https://github.com/markglenn/host" \
  org.opencontainers.image.description="A web dashboard for the Docker containers on a home server"

VOLUME /var/lib/host
WORKDIR /var/lib/host
ENTRYPOINT ["host-entrypoint"]
CMD ["/opt/host/bin/host", "start"]
