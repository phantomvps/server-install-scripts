#!/usr/bin/env bash
# Xray VLESS + REALITY server for a fresh Ubuntu 22.04/24.04 or Debian 12/13 server (amd64 or arm64).
# Guide: https://phantomvps.com/blog/xray-reality-one-command-install
# Manual version of the same setup: https://phantomvps.com/blog/xray-vless-reality-on-a-vps
# Status: tested on fresh Ubuntu 24.04 and Debian 12 servers (9 December 2026). Use it on a fresh server and read it before you run it. Problems: support@phantomvps.com
#
# Usage:
#   sudo REALITY_SNI=www.example.com bash xray-reality.sh        install and print the client link
#   sudo bash xray-reality.sh show                               print the client link again
#
# Settings (environment variables):
#   REALITY_SNI   required: a public HTTPS site with TLS 1.3 and HTTP/2 that does not redirect to another
#                 domain. Its name goes in serverNames and dest. The script checks TLS 1.3 + h2 first.
#   XRAY_PORT     listening TCP port (443)
#   XRAY_HOST     public IP or host name for the client link (needed only behind NAT)
#
# What it changes: installs Xray with the official XTLS installer (it checks the SHA-256 of the release
# it downloads), writes /usr/local/etc/xray/config.json (VLESS, flow xtls-rprx-vision, REALITY, outbound
# traffic to private networks blocked), saves the client details in /root/xray-reality-client.txt and
# opens the TCP port in ufw only if ufw is already active. It does not touch SSH.
# Undo: bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ remove --purge
#       rm /root/xray-reality-client.txt   (and: ufw delete allow 443/tcp, if it was added)
# No telemetry. Network use: apt mirrors, github.com (installer and Xray release), one TLS check to REALITY_SNI.
# Made by the PhantomVPS team. Works with any provider. Use it lawfully.
set -euo pipefail
umask 077

CONF=/usr/local/etc/xray/config.json
# Xray reads the format from the file extension, so the temporary file must end in .json
NEWCONF=/usr/local/etc/xray/config.new.json
CLIENT=/root/xray-reality-client.txt
INSTALLER=https://github.com/XTLS/Xray-install/raw/main/install-release.sh
PORT=${XRAY_PORT:-443}
SNI=${REALITY_SNI:-}

die() { echo "Error: $*" >&2; exit 1; }
say() { echo "==> $*"; }
ufw_active() { command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q '^Status: active'; }

check_system() {
  [ "$(id -u)" -eq 0 ] || die "run this as root (sudo bash xray-reality.sh)"
  [ -r /etc/os-release ] || die "cannot read /etc/os-release"
  . /etc/os-release
  case "${ID}:${VERSION_ID:-}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *) die "supported: Ubuntu 22.04/24.04 and Debian 12/13 (this is ${PRETTY_NAME:-unknown})" ;;
  esac
  case "$(dpkg --print-architecture)" in amd64|arm64) ;; *) die "supported CPU types: amd64 and arm64" ;; esac
  [ -d /run/systemd/system ] || die "systemd is required"
}

public_host() {
  if [ -n "${XRAY_HOST:-}" ]; then echo "$XRAY_HOST"; return; fi
  local nif ip
  nif=$(ip -4 route show default | awk '{for(i=1;i<NF;i++) if($i=="dev"){print $(i+1); exit}}')
  [ -n "$nif" ] || die "no default network interface found; set XRAY_HOST"
  ip=$(ip -4 -o addr show dev "$nif" scope global | awk '{split($4,a,"/"); print a[1]; exit}')
  [ -n "$ip" ] || die "no IPv4 address found on $nif; set XRAY_HOST"
  case "$ip" in
    10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*)
      die "the address $ip is private (server behind NAT); run again with XRAY_HOST=your.public.ip" ;;
  esac
  echo "$ip"
}

show() {
  [ -s "$CLIENT" ] || die "no client details found ($CLIENT); install first"
  cat "$CLIENT"
}

install_xray() {
  [[ "$SNI" =~ ^([A-Za-z0-9-]+\.)+[A-Za-z]{2,}$ ]] || die "set REALITY_SNI, for example: sudo REALITY_SNI=www.example.com bash xray-reality.sh"
  [[ "$PORT" =~ ^[0-9]{1,5}$ ]] && [ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || die "XRAY_PORT must be 1-65535"
  [[ -z "${XRAY_HOST:-}" || "$XRAY_HOST" =~ ^[A-Za-z0-9.-]+$ ]] || die "XRAY_HOST must be an IPv4 address or host name"
  if [ -s "$CONF" ] && [ "$(tr -d ' \n\t' <"$CONF")" != "{}" ]; then
    die "$CONF already has a configuration; nothing changed (see: sudo bash xray-reality.sh show)"
  fi
  if ss -Hltn "( sport = :$PORT )" | grep -q .; then die "TCP port $PORT is already in use; set XRAY_PORT"; fi
  local host; host=$(public_host)

  export DEBIAN_FRONTEND=noninteractive
  say "Installing curl, unzip and openssl"
  apt-get update -q
  apt-get install -y -q curl unzip openssl ca-certificates

  say "Checking that $SNI offers TLS 1.3 and HTTP/2"
  local probe
  probe=$(timeout 20 openssl s_client -connect "$SNI:443" -servername "$SNI" -tls1_3 -alpn h2 </dev/null 2>/dev/null || true)
  grep -q '^New, TLSv1.3' <<<"$probe" || die "$SNI did not answer with TLS 1.3; choose another REALITY_SNI"
  grep -q 'ALPN protocol: h2' <<<"$probe" || die "$SNI does not offer HTTP/2 (h2); choose another REALITY_SNI"

  say "Running the official Xray installer"
  local tmp; tmp=$(mktemp)
  curl -fsSL "$INSTALLER" -o "$tmp" || { rm -f "$tmp"; die "could not download the Xray installer"; }
  bash "$tmp" install || { rm -f "$tmp"; die "the Xray installer failed"; }
  rm -f "$tmp"
  command -v xray >/dev/null || die "xray was not installed"
  getent group xray >/dev/null || die "the installer did not create the xray group; nothing configured"

  local uuid keys priv pub sid
  uuid=$(xray uuid)
  keys=$(xray x25519)
  # Newer Xray prints "PrivateKey:" and "Password (PublicKey):", older "Private key:" and "Public key:".
  priv=$(sed -n 1p <<<"$keys" | awk -F': ' '{print $NF}' | tr -d '[:space:]')
  pub=$(sed -n 2p <<<"$keys" | awk -F': ' '{print $NF}' | tr -d '[:space:]')
  [[ "$uuid" =~ ^[0-9a-f-]{36}$ ]] || die "unexpected output from 'xray uuid'"
  [[ "$priv" =~ ^[A-Za-z0-9_-]{43}$ && "$pub" =~ ^[A-Za-z0-9_-]{43}$ ]] || die "unexpected output from 'xray x25519'"
  sid=$(openssl rand -hex 8)

  say "Writing $CONF"
  install -m 640 -o root -g xray /dev/null "$NEWCONF"
  cat >"$NEWCONF" <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [{
    "port": $PORT,
    "protocol": "vless",
    "settings": {
      "clients": [{ "id": "$uuid", "flow": "xtls-rprx-vision" }],
      "decryption": "none"
    },
    "streamSettings": {
      "network": "tcp",
      "security": "reality",
      "realitySettings": {
        "dest": "$SNI:443",
        "serverNames": ["$SNI"],
        "privateKey": "$priv",
        "shortIds": ["$sid"]
      }
    }
  }],
  "outbounds": [
    { "protocol": "freedom", "tag": "direct" },
    { "protocol": "blackhole", "tag": "block" }
  ],
  "routing": {
    "rules": [{
      "ip": ["0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12",
             "192.168.0.0/16", "::1/128", "fc00::/7", "fe80::/10"],
      "outboundTag": "block"
    }]
  }
}
EOF
  local out
  out=$(xray run -test -config "$NEWCONF" 2>&1) || { echo "$out" | tail -3 >&2; rm -f "$NEWCONF"; die "Xray rejected the new configuration; it was not saved"; }
  mv "$NEWCONF" "$CONF"
  systemctl enable --quiet xray
  systemctl restart xray
  sleep 2
  systemctl is-active --quiet xray || die "Xray did not start. See: journalctl -u xray -e"

  if ufw_active; then
    ufw allow "$PORT/tcp" >/dev/null
    echo "ufw is active: opened TCP port $PORT."
  fi

  local hl=$host
  [[ "$host" == *:* ]] && hl="[$host]"
  cat >"$CLIENT" <<EOF
Xray VLESS + REALITY client settings
  address:     $host
  port:        $PORT
  UUID:        $uuid
  flow:        xtls-rprx-vision
  transport:   tcp (called RAW in newer clients)
  security:    reality
  SNI:         $SNI
  fingerprint: chrome
  public key:  $pub
  short id:    $sid

Link (import it in v2rayN, v2rayNG, Hiddify, Streisand or another VLESS REALITY client):
vless://$uuid@$hl:$PORT?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$SNI&fp=chrome&pbk=$pub&sid=$sid&type=tcp#xray-reality
EOF
  chmod 600 "$CLIENT"
  echo
  cat "$CLIENT"
  echo
  echo "Done. Xray is running on TCP port $PORT. These details are saved in $CLIENT (keep them private)."
  echo "If your provider has its own firewall, allow TCP $PORT there too. Logs: journalctl -u xray -e"
}

main() {
  check_system
  case "${1:-install}" in
    install) install_xray ;;
    show) show ;;
    *) die "usage: xray-reality.sh [install|show]" ;;
  esac
}

# The whole file is read before anything runs, so a half-finished download does nothing.
main "$@"
