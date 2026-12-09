#!/usr/bin/env bash
# Protect SSH against password guessing with Fail2ban. Ubuntu 22.04/24.04, Debian 12/13.
# Guide: https://phantomvps.com/blog/fail2ban-one-command-install
# Status: tested on fresh Ubuntu 24.04 and Debian 12 servers (9 December 2026). Read it before you run it. Problems: support@phantomvps.com
# It does NOT change your SSH settings or passwords. It writes one file: /etc/fail2ban/jail.d/sshd-local.local
# Settings (environment): MAXRETRY (5), BANTIME (1h), FINDTIME (10m). No telemetry.
set -euo pipefail
die() { echo "Error: $*" >&2; exit 1; }
main() {
  [ "$(id -u)" -eq 0 ] || die "run this as root (sudo bash fail2ban.sh)"
  . /etc/os-release
  case "${ID}:${VERSION_ID:-}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *) die "supported: Ubuntu 22.04/24.04 and Debian 12/13 (this is ${PRETTY_NAME:-unknown})" ;;
  esac
  local jail=/etc/fail2ban/jail.d/sshd-local.local maxretry=${MAXRETRY:-5} bantime=${BANTIME:-1h} findtime=${FINDTIME:-10m} port me
  [[ "$maxretry" =~ ^[0-9]{1,3}$ ]] || die "MAXRETRY must be a number"
  [[ "$bantime" =~ ^[0-9]+[smhdw]?$ && "$findtime" =~ ^[0-9]+[smhdw]?$ ]] || die "BANTIME / FINDTIME look like 10m, 1h, 1d"
  [ ! -e "$jail" ] || die "$jail already exists; nothing changed"
  port=$(sshd -T 2>/dev/null | awk '$1=="port"{print $2}' | paste -sd, - || true)
  [ -n "$port" ] || port=22
  me=${SSH_CLIENT:-}
  me=${me%% *}
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -q
  apt-get install -y -q fail2ban python3-systemd
  cat >"$jail" <<CONF
[sshd]
enabled = true
port = $port
backend = systemd
maxretry = $maxretry
findtime = $findtime
bantime = $bantime
ignoreip = 127.0.0.1/8 ::1${me:+ $me}
CONF
  chmod 644 "$jail"
  fail2ban-client -t >/dev/null || { rm -f "$jail"; die "fail2ban rejected the settings; file removed"; }
  systemctl enable fail2ban
  systemctl restart fail2ban
  sleep 3
  fail2ban-client status sshd || die "the sshd jail did not start: journalctl -u fail2ban"
  echo
  echo "Done. SSH port(s) $port are protected.${me:+ Your current address $me is never banned.}"
  echo "Unban an address: fail2ban-client set sshd unbanip ADDRESS"
}
# The whole file is read before anything runs, so a half-finished download does nothing.
main "$@"
