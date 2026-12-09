#!/usr/bin/env bash
# Private DNS resolver (Unbound, with DNSSEC validation) for a fresh Ubuntu 22.04/24.04 or Debian 12/13 server.
# Guide: https://phantomvps.com/blog/unbound-dns-one-command-install
# Status: tested on fresh Ubuntu 24.04 and Debian 12 servers (9 December 2026). Use it on a fresh server and read it before you run it. Problems: support@phantomvps.com
#
# Usage:
#   sudo bash unbound.sh                                   resolver for this server only (127.0.0.1)
#   sudo LISTEN=10.8.0.1 ALLOW=10.8.0.0/24 bash unbound.sh also answer your VPN clients (for example the
#                                                          network made by wireguard.sh), then use 10.8.0.1
#                                                          as the DNS server in the client configs
#
# Settings (environment variables):
#   LISTEN   one extra IPv4 address of this server to listen on (optional, for example a VPN address)
#   ALLOW    the network allowed to ask that address (required together with LISTEN), for example 10.8.0.0/24
#
# What it changes: installs the unbound package from your distribution; writes
# /etc/unbound/unbound.conf.d/phantom-resolver.conf; writes /etc/default/unbound with RESOLVCONF=false
# (only if that file does not exist yet) so the system resolver is left as it is; with LISTEN/ALLOW and an
# active ufw it allows port 53 from ALLOW only. It never listens on all addresses and never opens DNS to
# the whole internet. It does not touch SSH.
# Undo: rm /etc/unbound/unbound.conf.d/phantom-resolver.conf; apt-get purge unbound
#       (and: ufw delete allow from ALLOW to any port 53, if it was added)
# No telemetry. Network use: apt mirrors; afterwards Unbound asks the DNS root and authoritative servers itself.
# Made by the PhantomVPS team. Works with any provider. Use it lawfully.
set -euo pipefail

CONF=/etc/unbound/unbound.conf.d/phantom-resolver.conf

die() { echo "Error: $*" >&2; exit 1; }
say() { echo "==> $*"; }
ufw_active() { command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q '^Status: active'; }

check_system() {
  [ "$(id -u)" -eq 0 ] || die "run this as root (sudo bash unbound.sh)"
  [ -r /etc/os-release ] || die "cannot read /etc/os-release"
  . /etc/os-release
  case "${ID}:${VERSION_ID:-}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *) die "supported: Ubuntu 22.04/24.04 and Debian 12/13 (this is ${PRETTY_NAME:-unknown})" ;;
  esac
  case "$(dpkg --print-architecture)" in amd64|arm64) ;; *) die "supported CPU types: amd64 and arm64" ;; esac
  [ -d /run/systemd/system ] || die "systemd is required"
}

valid_ip4() {
  local IFS=. a b c d
  [[ "$1" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
  read -r a b c d <<<"$1"
  for x in "$a" "$b" "$c" "$d"; do [ "$x" -le 255 ] || return 1; done
}

main() {
  check_system
  local listen=${LISTEN:-} allow=${ALLOW:-} v6=no
  if [ -n "$listen$allow" ]; then
    [ -n "$listen" ] && [ -n "$allow" ] || die "set LISTEN and ALLOW together, for example LISTEN=10.8.0.1 ALLOW=10.8.0.0/24"
    valid_ip4 "$listen" || die "LISTEN must be an IPv4 address"
    local net=${allow%/*} len=${allow##*/}
    [[ "$allow" == */* && "$len" =~ ^[0-9]{1,2}$ ]] && valid_ip4 "$net" && [ "$len" -ge 8 ] && [ "$len" -le 32 ] \
      || die "ALLOW must be a network like 10.8.0.0/24 (prefix /8 to /32)"
    case "$listen" in 0.0.0.0|127.*) die "LISTEN must be a specific address of this server, not $listen" ;; esac
    case "$allow" in
      10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) ;;
      *) die "ALLOW must be a private network (10.x, 172.16-31.x, 192.168.x or 100.64-127.x); an open resolver on the internet gets abused" ;;
    esac
  fi
  [ ! -e "$CONF" ] || die "$CONF already exists; nothing changed"
  if ss -Hlntu '( sport = :53 )' | grep -qE '127\.0\.0\.1:53|0\.0\.0\.0:53|\*:53|\[::\]:53'; then
    die "another DNS server already listens on 127.0.0.1:53 or on all addresses (check: ss -lntup 'sport = :53')"
  fi
  # IPv6 only when the server really has it (a default IPv6 route and ::1 on lo).
  if [ -s /proc/net/if_inet6 ] && ip -6 route show default 2>/dev/null | grep -q . && ip -6 addr show dev lo | grep -q '::1/128'; then v6=yes; fi

  # Keep the system resolver as it is: Debian's unbound helper only registers itself in resolv.conf when
  # resolvconf is installed and RESOLVCONF is not false. Written before the package starts the service.
  if [ ! -e /etc/default/unbound ]; then
    printf '# written by unbound.sh: do not register Unbound in resolv.conf\nRESOLVCONF=false\n' >/etc/default/unbound
  fi

  export DEBIAN_FRONTEND=noninteractive
  say "Installing unbound"
  apt-get update -q
  apt-get install -y -q unbound dns-root-data

  {
    echo "# written by unbound.sh - private resolver, never open to the whole internet"
    echo "server:"
    echo "    interface: 127.0.0.1"
    [ "$v6" = yes ] && echo "    interface: ::1"
    if [ -n "$listen" ]; then
      echo "    interface: $listen"
      echo "    # start even if the VPN interface is not up yet"
      echo "    ip-freebind: yes"
      echo "    access-control: $allow allow"
    fi
    echo "    access-control: 127.0.0.0/8 allow"
    [ "$v6" = yes ] && echo "    access-control: ::1/128 allow"
    echo "    do-ip6: $v6"
    echo "    hide-identity: yes"
    echo "    hide-version: yes"
    echo "    qname-minimisation: yes"
    echo "    harden-glue: yes"
    echo "    harden-dnssec-stripped: yes"
    echo "    use-caps-for-id: no"
    echo "    prefetch: yes"
    echo "    private-address: 10.0.0.0/8"
    echo "    private-address: 172.16.0.0/12"
    echo "    private-address: 192.168.0.0/16"
    echo "    private-address: 169.254.0.0/16"
    echo "    private-address: fd00::/8"
    echo "    private-address: fe80::/10"
  } >"$CONF"
  chmod 644 "$CONF"
  if ! unbound-checkconf >/dev/null; then
    mv "$CONF" "$CONF.failed"
    die "unbound-checkconf rejected the configuration (kept in $CONF.failed)"
  fi
  systemctl enable --quiet unbound
  systemctl restart unbound
  sleep 2
  systemctl is-active --quiet unbound || die "Unbound did not start. See: journalctl -u unbound -e"

  if [ -n "$listen" ] && ufw_active; then
    ufw allow from "$allow" to any port 53 proto udp >/dev/null
    ufw allow from "$allow" to any port 53 proto tcp >/dev/null
    echo "ufw is active: allowed DNS (port 53) from $allow only."
  fi

  say "Test query"
  if command -v dig >/dev/null; then
    dig +short +time=5 @127.0.0.1 example.org A || true
  else
    unbound-host -C /etc/unbound/unbound.conf -v example.org 2>/dev/null | head -3 || true
  fi
  echo
  echo "Done. Unbound answers on 127.0.0.1${listen:+ and $listen (for $allow)}."
  echo "Test it:   dig @127.0.0.1 example.org     (dig is in the package bind9-dnsutils / dnsutils)"
  [ -n "$listen" ] && echo "VPN clients: set DNS = $listen in their configs."
  echo "The system resolver of this server was not changed."
}

# The whole file is read before anything runs, so a half-finished download does nothing.
main "$@"
