#!/usr/bin/env bash
# Vaultwarden (a server for the Bitwarden apps) behind Caddy with automatic HTTPS, in Docker,
# for Ubuntu 22.04/24.04 or Debian 12/13 (amd64 or arm64).
# Guide: https://phantomvps.com/blog/vaultwarden-one-command-install
# Manual version: https://phantomvps.com/blog/vaultwarden-on-a-vps
# Status: tested on fresh Ubuntu 24.04 and Debian 12 servers (9 December 2026). Use it on a fresh server and read it before you run it. Problems: support@phantomvps.com
#
# Usage:
#   sudo DOMAIN=vault.example.org bash vaultwarden.sh   install (DNS of DOMAIN must point to this server)
#   sudo bash vaultwarden.sh lock                      close sign-ups after you created your account(s)
#   sudo bash vaultwarden.sh backup                    stop for a moment and write /root/vaultwarden-DATE.tar.gz
#   sudo bash vaultwarden.sh update                    pull new images and restart
#
# Settings (environment variables):
#   DOMAIN       required: the host name for the vault
#   ACME_EMAIL   optional: e-mail address for the certificate authority (expiry notices)
#
# Needs Docker with the Compose plugin first: https://phantomvps.com/blog/docker-one-command-install
# What it changes: writes /opt/vaultwarden/compose.yaml and Caddyfile, starts the containers
# vaultwarden/server and caddy:2 (ports 80 and 443), data in /opt/vaultwarden/vw-data. Sign-ups are OPEN
# until you run "lock": create your account right away. The admin page stays off. With an active ufw it
# allows 80/tcp, 443/tcp and 443/udp. It does not touch SSH.
# Undo: cd /opt/vaultwarden && docker compose down; then delete /opt/vaultwarden (your vault data!)
# No telemetry from this script. Network use: Docker Hub (images) and the certificate authority used by Caddy.
# Made by the PhantomVPS team. Works with any provider. Use it lawfully.
set -euo pipefail

D=/opt/vaultwarden

die() { echo "Error: $*" >&2; exit 1; }
say() { echo "==> $*"; }
ufw_active() { command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q '^Status: active'; }

check_system() {
  [ "$(id -u)" -eq 0 ] || die "run this as root (sudo bash vaultwarden.sh)"
  [ -r /etc/os-release ] || die "cannot read /etc/os-release"
  . /etc/os-release
  case "${ID}:${VERSION_ID:-}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *) die "supported: Ubuntu 22.04/24.04 and Debian 12/13 (this is ${PRETTY_NAME:-unknown})" ;;
  esac
  case "$(dpkg --print-architecture)" in amd64|arm64) ;; *) die "supported CPU types: amd64 and arm64" ;; esac
  command -v docker >/dev/null || die "Docker is not installed. First: https://phantomvps.com/blog/docker-one-command-install"
  docker compose version >/dev/null 2>&1 || die "the Docker Compose plugin is missing (package docker-compose-plugin)"
}

install_vw() {
  local domain=${DOMAIN:-} email=${ACME_EMAIL:-} ip
  [[ "$domain" =~ ^([A-Za-z0-9-]+\.)+[A-Za-z]{2,}$ ]] || die "set DOMAIN, for example: sudo DOMAIN=vault.example.org bash vaultwarden.sh"
  [[ -z "$email" || "$email" =~ ^[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+\.)+[A-Za-z]{2,}$ ]] || die "ACME_EMAIL does not look like an e-mail address"
  [ ! -e "$D/compose.yaml" ] || die "$D/compose.yaml already exists; nothing changed"
  if ss -Hltn '( sport = :80 or sport = :443 )' | grep -q .; then die "port 80 or 443 is already in use"; fi
  ip=$(getent ahostsv4 "$domain" | awk '{print $1; exit}' || true)
  if [ -z "$ip" ]; then
    die "$domain does not resolve yet; point its DNS (A record) to this server first"
  elif ! ip -4 -o addr show | grep -qF " $ip/"; then
    echo "Note: $domain points to $ip, which is not an address on this server. That is fine behind NAT"
    echo "      or a forwarding firewall; otherwise HTTPS will fail until DNS is correct."
  fi

  mkdir -p "$D/vw-data"; chmod 700 "$D"
  cat >"$D/compose.yaml" <<EOF
# written by vaultwarden.sh
services:
  vaultwarden:
    image: vaultwarden/server:latest
    restart: unless-stopped
    environment:
      DOMAIN: "https://$domain"
      SIGNUPS_ALLOWED: "true"
    volumes:
      - ./vw-data:/data
  caddy:
    image: caddy:2
    restart: unless-stopped
    ports:
      - "80:80"
      - "443:443"
      - "443:443/udp"
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - caddy_data:/data
      - caddy_config:/config
    depends_on:
      - vaultwarden
volumes:
  caddy_data:
  caddy_config:
EOF
  {
    [ -n "$email" ] && printf '{\n\temail %s\n}\n\n' "$email"
    printf '%s {\n\tencode zstd gzip\n\treverse_proxy vaultwarden:80\n}\n' "$domain"
  } >"$D/Caddyfile"
  chmod 644 "$D/Caddyfile"
  (cd "$D" && docker compose config -q) || die "docker compose rejected $D/compose.yaml"
  say "Starting Vaultwarden and Caddy"
  (cd "$D" && docker compose up -d) || die "the containers did not start. See: cd $D && docker compose logs"

  if ufw_active; then
    ufw allow 80/tcp >/dev/null; ufw allow 443/tcp >/dev/null; ufw allow 443/udp >/dev/null
    echo "ufw is active: allowed 80/tcp, 443/tcp and 443/udp."
  fi
  echo
  echo "Done. In a minute open https://$domain and create your account (a long master password you will"
  echo "not forget: it cannot be recovered). Then close sign-ups RIGHT AWAY:"
  echo "    sudo bash vaultwarden.sh lock"
  echo "In the Bitwarden app choose 'self-hosted' and enter https://$domain as the server URL."
  echo "Certificate problems? cd $D && docker compose logs caddy"
}

lock_vw() {
  [ -e "$D/compose.yaml" ] || die "not installed yet"
  sed -i 's/SIGNUPS_ALLOWED: "true"/SIGNUPS_ALLOWED: "false"/' "$D/compose.yaml"
  grep -q 'SIGNUPS_ALLOWED: "false"' "$D/compose.yaml" || die "could not set SIGNUPS_ALLOWED in $D/compose.yaml"
  (cd "$D" && docker compose up -d)
  echo "Done. Sign-ups are closed. (To open them again, set SIGNUPS_ALLOWED: \"true\" in $D/compose.yaml and run docker compose up -d there.)"
}

backup_vw() {
  [ -e "$D/compose.yaml" ] || die "not installed yet"
  local f; f=/root/vaultwarden-$(date +%F-%H%M).tar.gz
  (cd "$D" && docker compose stop vaultwarden)
  ( umask 077; tar -C "$D" -czf "$f" vw-data compose.yaml Caddyfile ) || { (cd "$D" && docker compose start vaultwarden); die "backup failed"; }
  (cd "$D" && docker compose start vaultwarden)
  echo "Done. Backup: $f   Copy it to another place (for example with scp)."
}

update_vw() {
  [ -e "$D/compose.yaml" ] || die "not installed yet"
  (cd "$D" && docker compose pull && docker compose up -d)
  echo "Done. Images updated."
}

main() {
  check_system
  case "${1:-install}" in
    install) install_vw ;;
    lock) lock_vw ;;
    backup) backup_vw ;;
    update) update_vw ;;
    *) die "usage: vaultwarden.sh [install|lock|backup|update]" ;;
  esac
}

# The whole file is read before anything runs, so a half-finished download does nothing.
main "$@"
