#!/usr/bin/env bash
# First-login hardening for a fresh Ubuntu 22.04/24.04 or Debian 12/13 server.
# Guide: https://phantomvps.com/blog/harden-a-new-vps-one-command
# Status: BETA. Read it before you run it. Problems: support@phantomvps.com. No telemetry.
#
# What it does (each step is skipped when it is not safe):
#   1. Optional: creates a sudo user (NEW_USER=name), asks you for its password and copies root's SSH keys to it.
#   2. SSH: turns off password logins and allows root only with a key - ONLY if a working SSH key is already
#      installed. Without a key it changes nothing in SSH and tells you how to add one.
#   3. Firewall: turns on ufw with "deny incoming, allow outgoing" and keeps your SSH port open (rate limited).
#
# Settings (environment variables):
#   NEW_USER=alice   create this sudo user (optional)
#   DRY_RUN=1        only print what would be done, change nothing
#
# Undo:  rm /etc/ssh/sshd_config.d/00-phantom-hardening.conf && systemctl try-reload-or-restart ssh
#        ufw disable
#
# Keep your current SSH session open until you have tested a NEW login in a second window.
set -euo pipefail

DROPIN=/etc/ssh/sshd_config.d/00-phantom-hardening.conf   # "00-" so it is read before cloud-init's 50-*.conf
                                                         # (in sshd the FIRST value of a setting wins)
die()  { echo "Error: $*" >&2; exit 1; }
say()  { echo "==> $*"; }
run()  { if [ "${DRY_RUN:-0}" = 1 ]; then echo "    [dry run] $*"; else "$@"; fi; }

# A file with at least one line that looks like a public key.
has_key() { [ -s "$1" ] && grep -qE '^(ssh-(ed25519|rsa|dss)|ecdsa-sha2-|sk-ssh-|sk-ecdsa-)' "$1"; }

ssh_ports() {
  # Ports sshd really listens on. Ubuntu 24.04 may use socket activation (ssh.socket); then the socket decides.
  local p=""
  if systemctl is-active --quiet ssh.socket 2>/dev/null; then
    p=$(systemctl show ssh.socket -p Listen --value 2>/dev/null | grep -oE '[0-9]+ \(Stream\)' | grep -oE '^[0-9]+' || true)
  fi
  [ -n "$p" ] || p=$(sshd -T 2>/dev/null | awk '$1=="port"{print $2}')
  [ -n "$p" ] || p=22
  echo "$p" | sort -u
}

main() {
  [ "$(id -u)" -eq 0 ] || die "run this as root (sudo bash harden.sh)"
  . /etc/os-release
  case "${ID}:${VERSION_ID:-}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *) die "supported: Ubuntu 22.04/24.04 and Debian 12/13 (this is ${PRETTY_NAME:-unknown})" ;;
  esac
  command -v sshd >/dev/null || die "OpenSSH server (sshd) not found"
  grep -qsE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' /etc/ssh/sshd_config \
    || die "/etc/ssh/sshd_config does not include sshd_config.d/*.conf; nothing changed"
  [ "${DRY_RUN:-0}" = 1 ] && say "DRY RUN: nothing will be changed"

  # ---- 1. optional sudo user -------------------------------------------------------------------------------
  local user="${NEW_USER:-}"
  if [ -n "$user" ]; then
    [[ "$user" =~ ^[a-z][a-z0-9_-]{0,30}$ ]] || die "NEW_USER must be lowercase letters, digits, - or _ (max 31)"
    if id "$user" >/dev/null 2>&1; then
      say "user $user already exists: not created again"
    else
      [ -t 0 ] || [ "${DRY_RUN:-0}" = 1 ] || die "creating a user needs a terminal to type its password (run it interactively)"
      say "creating user $user (member of the sudo group)"
      run adduser --disabled-password --gecos "" "$user"
      run usermod -aG sudo "$user"
      say "choose a password for $user (sudo will ask for it)"
      if [ "${DRY_RUN:-0}" != 1 ]; then
        until passwd "$user"; do echo "Try again."; done
      fi
    fi
    if has_key /root/.ssh/authorized_keys && ! has_key "/home/$user/.ssh/authorized_keys"; then
      say "copying root's SSH keys to $user"
      run install -d -m 700 -o "$user" -g "$user" "/home/$user/.ssh"
      run install -m 600 -o "$user" -g "$user" /root/.ssh/authorized_keys "/home/$user/.ssh/authorized_keys"
    fi
  fi

  # ---- 2. SSH: no passwords, but only when a key exists ----------------------------------------------------
  local keyok=0
  has_key /root/.ssh/authorized_keys && keyok=1
  if [ -n "$user" ] && has_key "/home/$user/.ssh/authorized_keys"; then keyok=1; fi
  if [ "$keyok" = 1 ]; then
    if [ -e "$DROPIN" ]; then
      say "$DROPIN already exists: SSH settings left as they are"
    else
      say "SSH: password logins off, root only with a key ($DROPIN)"
      if [ "${DRY_RUN:-0}" = 1 ]; then
        echo "    [dry run] write $DROPIN"
      else
        cat >"$DROPIN" <<'EOF'
# Written by harden.sh (PhantomVPS). Delete this file and reload ssh to undo.
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
PubkeyAuthentication yes
EOF
        chmod 644 "$DROPIN"
        if ! sshd -t; then
          rm -f "$DROPIN"
          die "sshd rejected the new settings; file removed, SSH unchanged"
        fi
        systemctl try-reload-or-restart ssh 2>/dev/null || systemctl try-reload-or-restart sshd
      fi
    fi
  else
    say "SSH: NO key found in /root/.ssh/authorized_keys${user:+ or /home/$user/.ssh/authorized_keys}."
    say "     Password logins stay ON so you are not locked out. Add a key first (ssh-copy-id), then run this again."
  fi

  # ---- 3. firewall -----------------------------------------------------------------------------------------
  if ! command -v ufw >/dev/null; then
    say "installing ufw"
    run env DEBIAN_FRONTEND=noninteractive apt-get update -q
    run env DEBIAN_FRONTEND=noninteractive apt-get install -y -q ufw
  fi
  local p
  for p in $(ssh_ports); do
    say "firewall: SSH port $p/tcp stays open (rate limited)"
    run ufw limit "$p/tcp" comment 'SSH (harden.sh)'
  done
  if ufw status 2>/dev/null | grep -q '^Status: active'; then
    say "ufw was already on: your other rules were kept"
  else
    say "firewall: deny incoming, allow outgoing, then turn ufw on"
    run ufw default deny incoming
    run ufw default allow outgoing
    run ufw --force enable
    say "other services (a web server, a VPN...) need their own rule, for example: ufw allow 443/tcp"
  fi

  echo
  say "Done. Now open a NEW terminal and log in again before you close this one."
  [ -n "$user" ] && say "Log in as: ssh $user@<server-ip>   (then use sudo)"
  return 0
}
# The whole file is read before anything runs, so a half-finished download does nothing.
main "$@"
