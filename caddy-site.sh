#!/usr/bin/env bash
# Serve a static website with automatic HTTPS using Caddy (official repository).
# Ubuntu 22.04/24.04, Debian 12/13. Guide: https://phantomvps.com/blog/caddy-https-one-command
# Status: tested on fresh Ubuntu 24.04 and Debian 12 servers (9 December 2026). Use it on a fresh server and read it before you run it. Problems: support@phantomvps.com
# Setting: DOMAIN (required, its DNS must already point to this server). It replaces /etc/caddy/Caddyfile on a fresh install. No telemetry.
set -euo pipefail
die() { echo "Error: $*" >&2; exit 1; }
main() {
  [ "$(id -u)" -eq 0 ] || die "run this as root (sudo bash caddy-site.sh)"
  . /etc/os-release
  case "${ID}:${VERSION_ID:-}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *) die "supported: Ubuntu 22.04/24.04 and Debian 12/13 (this is ${PRETTY_NAME:-unknown})" ;;
  esac
  local domain=${DOMAIN:-} web=/var/www/site
  [[ "$domain" =~ ^([A-Za-z0-9-]+\.)+[A-Za-z]{2,}$ ]] || die "set DOMAIN, for example: sudo DOMAIN=example.org bash caddy-site.sh"
  command -v caddy >/dev/null && die "Caddy is already installed; nothing changed"
  if ss -Hltn '( sport = :80 or sport = :443 )' | grep -q .; then die "port 80 or 443 is already in use"; fi
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -q
  apt-get install -y -q curl gnupg ca-certificates
  curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt >/etc/apt/sources.list.d/caddy-stable.list
  chmod o+r /usr/share/keyrings/caddy-stable-archive-keyring.gpg /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -q
  apt-get install -y -q caddy
  mkdir -p "$web"
  [ -e "$web/index.html" ] || echo "<h1>It works: $domain</h1>" >"$web/index.html"
  chmod 755 "$web"
  chmod 644 "$web/index.html"
  cp -p /etc/caddy/Caddyfile /etc/caddy/Caddyfile.before
  printf '%s {\n\troot * %s\n\tfile_server\n}\n' "$domain" "$web" >/etc/caddy/Caddyfile
  caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1 || { cp -p /etc/caddy/Caddyfile.before /etc/caddy/Caddyfile; die "Caddy rejected the settings; old file restored"; }
  if command -v ufw >/dev/null && ufw status | grep -q '^Status: active'; then ufw allow 80/tcp >/dev/null; ufw allow 443/tcp >/dev/null; echo "ufw is active: opened 80 and 443."; fi
  systemctl enable --now caddy
  systemctl reload caddy
  echo "Done. Put your files in $web and open https://$domain (the certificate can take a minute)."
}
# The whole file is read before anything runs, so a half-finished download does nothing.
main "$@"
