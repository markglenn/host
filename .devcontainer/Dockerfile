# The same versions as in the Dockerfile of Homeyard
FROM hexpm/elixir:1.20.5-erlang-29.2.1-debian-trixie-20261218
RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates curl gcc git inotify-tools libc6-dev make sqlite3 \
  && rm -rf /var/lib/apt/lists/*

# Docker would use the older iptables, which new kernels don't have
RUN mkdir -p /etc/docker && echo '{ "firewall-backend": "nftables" }' > /etc/docker/daemon.json
