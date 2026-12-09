#!/usr/bin/env bash
# Run Uptime Kuma (uptime monitoring) in Docker, reachable only from the server itself.
# Ubuntu 22.04/24.04, Debian 12/13. Guide: https://phantomvps.com/blog/uptime-kuma-one-command-install
# Status: tested on fresh Ubuntu 24.04 and Debian 12 servers (9 December 2026). Use it on a fresh server and read it before you run it. Problems: support@phantomvps.com
# Needs Docker (see docker.sh). No telemetry from this script.
set -euo pipefail
die() { echo "Error: $*" >&2; exit 1; }
main() {
  [ "$(id -u)" -eq 0 ] || die "run this as root (sudo bash uptime-kuma.sh)"
  . /etc/os-release
  case "${ID}:${VERSION_ID:-}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *) die "supported: Ubuntu 22.04/24.04 and Debian 12/13 (this is ${PRETTY_NAME:-unknown})" ;;
  esac
  command -v docker >/dev/null || die "Docker is not installed. First: https://phantomvps.com/blog/docker-one-command-install"
  if docker ps -a --format '{{.Names}}' | grep -qx uptime-kuma; then die "a container called uptime-kuma already exists; nothing changed"; fi
  docker run -d --name uptime-kuma --restart unless-stopped -p 127.0.0.1:3001:3001 -v uptime-kuma:/app/data louislam/uptime-kuma:2
  echo
  echo "Done. It listens only on 127.0.0.1:3001. From your computer run:"
  echo "  ssh -L 3001:127.0.0.1:3001 root@YOUR_SERVER"
  echo "then open http://127.0.0.1:3001 and create your admin account."
}
# The whole file is read before anything runs, so a half-finished download does nothing.
main "$@"
