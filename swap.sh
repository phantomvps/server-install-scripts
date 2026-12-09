#!/usr/bin/env bash
# Add a swap file to a server that has none.
# Ubuntu 22.04/24.04, Debian 12/13. Guide: https://phantomvps.com/blog/add-swap-one-command
# Status: tested on fresh Ubuntu 24.04 and Debian 12 servers (9 December 2026). Use it on a fresh server and read it before you run it. Problems: support@phantomvps.com
# Setting: SIZE_GB (2). It writes /swapfile, one line in /etc/fstab and /etc/sysctl.d/99-swap.conf. No telemetry.
set -euo pipefail
die() { echo "Error: $*" >&2; exit 1; }
main() {
  [ "$(id -u)" -eq 0 ] || die "run this as root (sudo bash swap.sh)"
  . /etc/os-release
  case "${ID}:${VERSION_ID:-}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *) die "supported: Ubuntu 22.04/24.04 and Debian 12/13 (this is ${PRETTY_NAME:-unknown})" ;;
  esac
  local size=${SIZE_GB:-2} f=/swapfile free
  [[ "$size" =~ ^[0-9]{1,2}$ ]] && [ "$size" -ge 1 ] && [ "$size" -le 32 ] || die "SIZE_GB must be 1-32"
  [ -z "$(swapon --show --noheadings)" ] || die "swap is already active; nothing changed"
  [ ! -e "$f" ] || die "$f already exists; nothing changed"
  if systemd-detect-virt --container --quiet; then die "this is a container; swap is set by the host"; fi
  case "$(findmnt -no FSTYPE /)" in ext4|xfs) ;; *) die "only ext4 and xfs are supported" ;; esac
  free=$(df --output=avail -BG / | tail -1 | tr -dc '0-9')
  [ "$free" -ge $((size + 2)) ] || die "not enough free disk space (${free}G free, need $((size + 2))G)"
  fallocate -l "${size}G" "$f"
  chmod 600 "$f"
  mkswap "$f" >/dev/null
  swapon "$f" || { rm -f "$f"; die "could not activate swap; file removed"; }
  grep -qE '^/swapfile[[:space:]]' /etc/fstab || echo "$f none swap sw 0 0" >>/etc/fstab
  echo 'vm.swappiness = 10' >/etc/sysctl.d/99-swap.conf
  sysctl -q -w vm.swappiness=10
  swapon --show
  echo "Done. ${size} GB of swap is active and returns after a reboot."
}
# The whole file is read before anything runs, so a half-finished download does nothing.
main "$@"
