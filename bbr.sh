#!/usr/bin/env bash
# Turn on TCP BBR congestion control.
# Ubuntu 22.04/24.04, Debian 12/13. Guide: https://phantomvps.com/blog/enable-bbr-one-command
# Status: tested on fresh Ubuntu 24.04 and Debian 12 servers (9 December 2026). Use it on a fresh server and read it before you run it. Problems: support@phantomvps.com
# It writes /etc/sysctl.d/99-bbr.conf only. Undo: delete that file and reboot. No telemetry.
set -euo pipefail
die() { echo "Error: $*" >&2; exit 1; }
main() {
  [ "$(id -u)" -eq 0 ] || die "run this as root (sudo bash bbr.sh)"
  . /etc/os-release
  case "${ID}:${VERSION_ID:-}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *) die "supported: Ubuntu 22.04/24.04 and Debian 12/13 (this is ${PRETTY_NAME:-unknown})" ;;
  esac
  local conf=/etc/sysctl.d/99-bbr.conf
  modprobe tcp_bbr 2>/dev/null || true
  grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control || die "this kernel does not offer BBR; nothing changed"
  cat >"$conf" <<CONF
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
CONF
  chmod 644 "$conf"
  sysctl -q -p "$conf" || { rm -f "$conf"; die "the kernel refused the setting (container?); file removed"; }
  echo "Congestion control is now: $(sysctl -n net.ipv4.tcp_congestion_control)"
}
# The whole file is read before anything runs, so a half-finished download does nothing.
main "$@"
