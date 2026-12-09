#!/usr/bin/env bash
# Shadowsocks server (shadowsocks-rust, Shadowsocks 2022) for a fresh Ubuntu 22.04/24.04 or Debian 12/13 server.
# Guide: https://phantomvps.com/blog/shadowsocks-one-command-install
# Status: tested on fresh Ubuntu 24.04 and Debian 12 servers (9 December 2026). Use it on a fresh server and read it before you run it. Problems: support@phantomvps.com
#
# Usage:
#   sudo bash shadowsocks.sh            install and print the ss:// link for your client
#   sudo bash shadowsocks.sh show       print the link again
#   sudo bash shadowsocks.sh update     install the newest shadowsocks-rust release and restart
#
# Settings (environment variables):
#   SS_PORT     TCP+UDP port (default: a random free port between 20000 and 60000)
#   SS_METHOD   2022-blake3-aes-256-gcm (default), 2022-blake3-aes-128-gcm or 2022-blake3-chacha20-poly1305
#   SS_HOST     public IP or host name for the link (needed only behind NAT)
#
# What it changes: downloads the latest release from github.com/shadowsocks/shadowsocks-rust and checks
# its published SHA-256; installs ssserver to /usr/local/bin; writes /etc/shadowsocks-rust/config.json
# (root only) and the systemd unit shadowsocks-rust.service (runs as an unprivileged dynamic user);
# opens the port in ufw only if ufw is already active. It does not touch SSH.
# Undo: systemctl disable --now shadowsocks-rust; rm /etc/systemd/system/shadowsocks-rust.service
#       rm -r /etc/shadowsocks-rust /usr/local/bin/ssserver; systemctl daemon-reload
# No telemetry. Network use: apt mirrors and github.com (release download).
# Made by the PhantomVPS team. Works with any provider. Use it lawfully.
set -euo pipefail
umask 077

DIR=/etc/shadowsocks-rust
CONF=$DIR/config.json
UNIT=/etc/systemd/system/shadowsocks-rust.service
BIN=/usr/local/bin/ssserver
REPO=https://github.com/shadowsocks/shadowsocks-rust

die() { echo "Error: $*" >&2; exit 1; }
say() { echo "==> $*"; }
ufw_active() { command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q '^Status: active'; }

check_system() {
  [ "$(id -u)" -eq 0 ] || die "run this as root (sudo bash shadowsocks.sh)"
  [ -r /etc/os-release ] || die "cannot read /etc/os-release"
  . /etc/os-release
  case "${ID}:${VERSION_ID:-}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *) die "supported: Ubuntu 22.04/24.04 and Debian 12/13 (this is ${PRETTY_NAME:-unknown})" ;;
  esac
  case "$(dpkg --print-architecture)" in
    # static (musl) builds: the glibc builds need a newer glibc than Debian 12 and Ubuntu 22.04 have
    amd64) TRIPLE=x86_64-unknown-linux-musl ;;
    arm64) TRIPLE=aarch64-unknown-linux-musl ;;
    *) die "supported CPU types: amd64 and arm64" ;;
  esac
  [ -d /run/systemd/system ] || die "systemd is required"
}

public_host() {
  if [ -n "${SS_HOST:-}" ]; then echo "$SS_HOST"; return; fi
  local nif ip
  nif=$(ip -4 route show default | awk '{for(i=1;i<NF;i++) if($i=="dev"){print $(i+1); exit}}')
  [ -n "$nif" ] || die "no default network interface found; set SS_HOST"
  ip=$(ip -4 -o addr show dev "$nif" scope global | awk '{split($4,a,"/"); print a[1]; exit}')
  [ -n "$ip" ] || die "no IPv4 address found on $nif; set SS_HOST"
  case "$ip" in
    10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*)
      die "the address $ip is private (server behind NAT); run again with SS_HOST=your.public.ip" ;;
  esac
  echo "$ip"
}

# Download the newest release for this CPU, check the published SHA-256, install ssserver.
fetch_release() {
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -q
  apt-get install -y -q curl xz-utils ca-certificates
  local url ver tmp file
  url=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$REPO/releases/latest") || die "could not reach github.com"
  ver=${url##*/}
  [[ "$ver" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "could not find the latest release version (got: $ver)"
  file="shadowsocks-$ver.$TRIPLE.tar.xz"
  tmp=$(mktemp -d)
  say "Downloading shadowsocks-rust $ver"
  curl -fsSL -o "$tmp/$file" "$REPO/releases/download/$ver/$file" || { rm -rf "$tmp"; die "download failed"; }
  curl -fsSL -o "$tmp/$file.sha256" "$REPO/releases/download/$ver/$file.sha256" || { rm -rf "$tmp"; die "checksum download failed"; }
  (cd "$tmp" && sha256sum -c --strict "$file.sha256") || { rm -rf "$tmp"; die "SHA-256 check FAILED; nothing installed"; }
  tar -xJf "$tmp/$file" -C "$tmp" ssserver || { rm -rf "$tmp"; die "could not unpack ssserver"; }
  "$tmp/ssserver" --version >/dev/null 2>&1 || { rm -rf "$tmp"; die "the downloaded ssserver does not run on this system; nothing installed"; }
  install -m 755 -o root -g root "$tmp/ssserver" "$BIN.new"
  mv "$BIN.new" "$BIN"
  rm -rf "$tmp"
  "$BIN" --version
}

link() {
  local method pw port host enc hl
  method=$(sed -n 's/.*"method": *"\([^"]*\)".*/\1/p' "$CONF")
  pw=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' "$CONF")
  port=$(sed -n 's/.*"server_port": *\([0-9]*\).*/\1/p' "$CONF")
  host=$(cat "$DIR/host")
  # SIP002: for Shadowsocks 2022 the user info is NOT base64 encoded; the key is percent-encoded instead.
  enc=$(printf '%s' "$pw" | sed -e 's/%/%25/g' -e 's/+/%2B/g' -e 's#/#%2F#g' -e 's/=/%3D/g')
  hl=$host; [[ "$host" == *:* ]] && hl="[$host]"
  echo "ss://$method:$enc@$hl:$port#shadowsocks"
}

show() {
  [ -s "$CONF" ] || die "not installed yet"
  echo "Server:   $(cat "$DIR/host")"
  echo "Port:     $(sed -n 's/.*"server_port": *\([0-9]*\).*/\1/p' "$CONF") (TCP and UDP)"
  echo "Method:   $(sed -n 's/.*"method": *"\([^"]*\)".*/\1/p' "$CONF")"
  echo "Key:      see $CONF"
  echo "Link:     $(link)"
}

install_ss() {
  local method=${SS_METHOD:-2022-blake3-aes-256-gcm} port=${SS_PORT:-} host key
  [ ! -e "$CONF" ] || die "$CONF already exists; nothing changed (see: sudo bash shadowsocks.sh show)"
  case "$method" in
    2022-blake3-aes-256-gcm|2022-blake3-chacha20-poly1305) key=32 ;;
    2022-blake3-aes-128-gcm) key=16 ;;
    *) die "SS_METHOD must be 2022-blake3-aes-256-gcm, 2022-blake3-aes-128-gcm or 2022-blake3-chacha20-poly1305" ;;
  esac
  [[ -z "${SS_HOST:-}" || "$SS_HOST" =~ ^[A-Za-z0-9.-]+$ ]] || die "SS_HOST must be an IPv4 address or host name"
  if [ -z "$port" ]; then
    for _ in $(seq 1 50); do
      port=$(shuf -i 20000-60000 -n 1)
      ss -Hlntu "( sport = :$port )" | grep -q . || break
    done
  fi
  [[ "$port" =~ ^[0-9]{1,5}$ ]] && [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || die "SS_PORT must be 1-65535"
  if ss -Hlntu "( sport = :$port )" | grep -q .; then die "port $port is already in use; set SS_PORT"; fi
  host=$(public_host)

  fetch_release
  mkdir -p "$DIR"; chmod 700 "$DIR"
  echo "$host" >"$DIR/host"
  cat >"$CONF" <<EOF
{
    "server": "0.0.0.0",
    "server_port": $port,
    "method": "$method",
    "password": "$(head -c "$key" /dev/urandom | base64 -w0)",
    "mode": "tcp_and_udp"
}
EOF
  chmod 600 "$CONF"
  cat >"$UNIT" <<'EOF'
[Unit]
Description=Shadowsocks-rust server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
DynamicUser=yes
LoadCredential=config.json:/etc/shadowsocks-rust/config.json
ExecStart=/usr/local/bin/ssserver -c %d/config.json
Restart=on-failure
RestartSec=5
LimitNOFILE=65536
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes

[Install]
WantedBy=multi-user.target
EOF
  chmod 644 "$UNIT"
  systemctl daemon-reload
  systemctl enable --quiet --now shadowsocks-rust || true
  sleep 2
  if ! systemctl is-active --quiet shadowsocks-rust; then
    systemctl disable --quiet --now shadowsocks-rust || true
    mv "$CONF" "$CONF.failed"
    die "the service did not start. See: journalctl -u shadowsocks-rust -e  (settings kept in $CONF.failed)"
  fi
  if ufw_active; then
    ufw allow "$port/tcp" >/dev/null
    ufw allow "$port/udp" >/dev/null
    echo "ufw is active: opened port $port (TCP and UDP)."
  fi
  echo
  show
  echo
  echo "Done. Import the ss:// link into a client that supports Shadowsocks 2022 (for example"
  echo "sing-box, NekoBox, v2rayN, Shadowrocket). Keep the link private: it contains the key."
  echo "If your provider has its own firewall, allow port $port (TCP and UDP) there too."
}

update_ss() {
  [ -s "$CONF" ] || die "not installed yet"
  fetch_release
  systemctl restart shadowsocks-rust
  sleep 2
  systemctl is-active --quiet shadowsocks-rust || die "the service is not running. See: journalctl -u shadowsocks-rust -e"
  echo "Done. Updated and restarted."
}

main() {
  check_system
  case "${1:-install}" in
    install) install_ss ;;
    show) show ;;
    update) update_ss ;;
    *) die "usage: shadowsocks.sh [install|show|update]" ;;
  esac
}

# The whole file is read before anything runs, so a half-finished download does nothing.
main "$@"
