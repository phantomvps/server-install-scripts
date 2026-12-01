#!/usr/bin/env bash
# Set up a Tor obfs4 bridge (a private entry point for people whose network blocks Tor). NOT an exit relay.
# Ubuntu 22.04/24.04, Debian 12/13. Guide: https://phantomvps.com/blog/tor-bridge-one-command-install
# Status: BETA. Use it on a fresh server and read it before you run it. Problems: support@phantomvps.com
#
#   sudo CONTACT="you@example.org" bash tor-bridge.sh
#
# Settings (environment): CONTACT (required, becomes public), OR_PORT (9001), OBFS4_PORT (8443), NICKNAME (random).
# It replaces /etc/tor/torrc (a copy is kept as torrc.before-bridge). No telemetry.
set -euo pipefail
die() { echo "Error: $*" >&2; exit 1; }
port_ok() { [[ "$1" =~ ^[0-9]{4,5}$ ]] && [ "$1" -ge 1024 ] && [ "$1" -le 65535 ]; }
main() {
  [ "$(id -u)" -eq 0 ] || die "run this as root (sudo bash tor-bridge.sh)"
  . /etc/os-release
  case "${ID}:${VERSION_ID:-}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *) die "supported: Ubuntu 22.04/24.04 and Debian 12/13 (this is ${PRETTY_NAME:-unknown})" ;;
  esac
  local or=${OR_PORT:-9001} ob=${OBFS4_PORT:-8443} contact=${CONTACT:-} nick=${NICKNAME:-bridge$RANDOM$RANDOM} torrc=/etc/tor/torrc
  [[ "$contact" =~ ^[A-Za-z0-9._+@\ -]{5,100}$ ]] || die 'set CONTACT, for example: sudo CONTACT="you@example.org" bash tor-bridge.sh'
  port_ok "$or" && port_ok "$ob" && [ "$or" != "$ob" ] || die "OR_PORT and OBFS4_PORT: two different ports from 1024 to 65535"
  [[ "$nick" =~ ^[A-Za-z0-9]{1,19}$ ]] || die "NICKNAME: 1-19 letters or digits"
  [ ! -e "$torrc.before-bridge" ] || die "this script already ran here; nothing changed"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -q
  apt-get install -y -q tor obfs4proxy
  cp -p "$torrc" "$torrc.before-bridge"
  cat >"$torrc" <<CONF
BridgeRelay 1
ORPort $or
ExitRelay 0
SocksPort 0
ServerTransportPlugin obfs4 exec /usr/bin/obfs4proxy
ServerTransportListenAddr obfs4 0.0.0.0:$ob
ExtORPort auto
ContactInfo $contact
Nickname $nick
CONF
  tor --verify-config -f "$torrc" >/dev/null || { cp -p "$torrc.before-bridge" "$torrc"; rm -f "$torrc.before-bridge"; die "tor rejected the settings; old file restored"; }
  if command -v ufw >/dev/null && ufw status | grep -q '^Status: active'; then
    ufw allow "$or/tcp" >/dev/null
    ufw allow "$ob/tcp" >/dev/null
    echo "ufw is active: opened TCP $or and $ob."
  fi
  systemctl enable tor
  systemctl restart tor@default
  echo
  echo "Done. Allow TCP $or and $ob in your provider's firewall too."
  echo "Check:  journalctl -u tor@default -n 50   (look for 'reachable from the outside')"
  echo "Your bridge line (appears after a minute): /var/lib/tor/pt_state/obfs4_bridgeline.txt"
}
# The whole file is read before anything runs, so a half-finished download does nothing.
main "$@"
