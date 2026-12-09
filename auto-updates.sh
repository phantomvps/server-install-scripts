#!/usr/bin/env bash
# Turn on automatic security updates (unattended-upgrades).
# Ubuntu 22.04/24.04, Debian 12/13. Guide: https://phantomvps.com/blog/auto-security-updates-one-command
# Status: tested on fresh Ubuntu 24.04 and Debian 12 servers (9 December 2026). Use it on a fresh server and read it before you run it. Problems: support@phantomvps.com
# It does not reboot the server. No telemetry.
set -euo pipefail
die() { echo "Error: $*" >&2; exit 1; }
main() {
  [ "$(id -u)" -eq 0 ] || die "run this as root (sudo bash auto-updates.sh)"
  . /etc/os-release
  case "${ID}:${VERSION_ID:-}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *) die "supported: Ubuntu 22.04/24.04 and Debian 12/13 (this is ${PRETTY_NAME:-unknown})" ;;
  esac
  local conf=/etc/apt/apt.conf.d/20auto-upgrades
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -q
  apt-get install -y -q unattended-upgrades
  if [ -e "$conf" ] && [ ! -e /root/20auto-upgrades.before ]; then cp -p "$conf" /root/20auto-upgrades.before; fi
  cat >"$conf" <<CONF
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
CONF
  chmod 644 "$conf"
  systemctl enable --now unattended-upgrades
  unattended-upgrade --dry-run >/dev/null || die "the dry run failed: see /var/log/unattended-upgrades/"
  echo
  echo "Done. Security updates now install automatically. The server is NOT rebooted for you."
  echo "Reboot needed? Check whether /var/run/reboot-required exists."
}
# The whole file is read before anything runs, so a half-finished download does nothing.
main "$@"
