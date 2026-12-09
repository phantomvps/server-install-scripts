#!/usr/bin/env bash
# Daily encrypted backups with restic to an SFTP server or S3-compatible storage, for Ubuntu 22.04/24.04
# or Debian 12/13 (amd64 or arm64).
# Guide: https://phantomvps.com/blog/restic-backup-one-command
# Manual version: https://phantomvps.com/blog/backups-on-a-vps-with-restic
# Status: tested on fresh Ubuntu 24.04 and Debian 12 servers (9 December 2026). Read it before you run it. Problems: support@phantomvps.com
#
# Usage:
#   sudo RESTIC_REPOSITORY=sftp:user@backup.example.org:/srv/restic/myvps bash restic-backup.sh
#   sudo RESTIC_REPOSITORY=s3:https://s3.example.org/my-bucket/myvps \
#        AWS_ACCESS_KEY_ID=... AWS_SECRET_ACCESS_KEY=... bash restic-backup.sh
#   sudo bash restic-backup.sh run        start a backup now
#   sudo bash restic-backup.sh snapshots  list the backups
#
# Settings (environment variables):
#   RESTIC_REPOSITORY      required at install: where the backups go (sftp:... or s3:...)
#   AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY   for s3: repositories
#   BACKUP_PATHS           folders to back up (default: those of "/etc /home /root /var/www /opt /var/backups" that exist)
#   BACKUP_TIME            systemd OnCalendar time (default: daily, at a random minute in the first hour)
#   KEEP                   restic forget options (default: --keep-daily 7 --keep-weekly 4 --keep-monthly 6)
#
# What it changes: installs restic from your distribution; creates /etc/restic/password (random, root only;
# kept if it already exists) and /etc/restic/env (repository and keys, root only); runs "restic init" only
# when the repository does not exist yet (it never overwrites one); writes /usr/local/sbin/restic-backup-run,
# restic-backup.service and restic-backup.timer, and starts a first backup in the background.
# For sftp: root on this server needs SSH key login to the backup server (no password prompt) and the
# backup server's host key must be known: run "ssh user@backup.example.org" once as root first.
# IMPORTANT: copy /etc/restic/password to a safe place. Without it the backups cannot be read.
# Undo: systemctl disable --now restic-backup.timer; rm /etc/systemd/system/restic-backup.{service,timer}
#       rm /usr/local/sbin/restic-backup-run; systemctl daemon-reload   (keep /etc/restic until you are sure)
# No telemetry. Network use: apt mirrors and your own backup target.
# Made by the PhantomVPS team. Works with any provider. Use it lawfully.
set -euo pipefail
umask 077

DIR=/etc/restic
RUNNER=/usr/local/sbin/restic-backup-run
SVC=/etc/systemd/system/restic-backup.service
TIMER=/etc/systemd/system/restic-backup.timer

die() { echo "Error: $*" >&2; exit 1; }
say() { echo "==> $*"; }

check_system() {
  [ "$(id -u)" -eq 0 ] || die "run this as root (sudo bash restic-backup.sh)"
  [ -r /etc/os-release ] || die "cannot read /etc/os-release"
  . /etc/os-release
  case "${ID}:${VERSION_ID:-}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *) die "supported: Ubuntu 22.04/24.04 and Debian 12/13 (this is ${PRETTY_NAME:-unknown})" ;;
  esac
  case "$(dpkg --print-architecture)" in amd64|arm64) ;; *) die "supported CPU types: amd64 and arm64" ;; esac
  [ -d /run/systemd/system ] || die "systemd is required"
}

# Values go into a systemd EnvironmentFile and a shell file, so keep them free of quotes and backslashes.
safe() { [[ "$2" != *[\"\'\\\`\$]* && "$2" != *$'\n'* ]] || die "$1 must not contain quotes, backslashes, \$ or backticks"; }

load_env() {
  [ -s "$DIR/env" ] || die "not installed yet"
  set -a; . "$DIR/env"; set +a
}

install_backup() {
  local repo=${RESTIC_REPOSITORY:-} paths=${BACKUP_PATHS:-} when=${BACKUP_TIME:-daily}
  local keep=${KEEP:---keep-daily 7 --keep-weekly 4 --keep-monthly 6} p
  [ -n "$repo" ] || die "set RESTIC_REPOSITORY, for example: sudo RESTIC_REPOSITORY=sftp:user@host:/srv/restic/myvps bash restic-backup.sh"
  case "$repo" in
    sftp:*) ;;
    s3:*) [ -n "${AWS_ACCESS_KEY_ID:-}" ] && [ -n "${AWS_SECRET_ACCESS_KEY:-}" ] || die "s3: repositories need AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY" ;;
    *) die "this script supports sftp: and s3: repositories (see the restic documentation for others)" ;;
  esac
  safe RESTIC_REPOSITORY "$repo"; safe AWS_ACCESS_KEY_ID "${AWS_ACCESS_KEY_ID:-}"; safe AWS_SECRET_ACCESS_KEY "${AWS_SECRET_ACCESS_KEY:-}"
  [[ "$keep" =~ ^(--keep-(last|hourly|daily|weekly|monthly|yearly)\ [0-9]+\ ?)+$ ]] || die "KEEP must look like: --keep-daily 7 --keep-weekly 4"
  [[ "$when" =~ ^[A-Za-z0-9:*,./\ -]+$ ]] || die "BACKUP_TIME has unexpected characters"
  if [ -z "$paths" ]; then
    for p in /etc /home /root /var/www /opt /var/backups; do [ -d "$p" ] && paths="$paths $p"; done
    paths=${paths# }
  fi
  for p in $paths; do
    [[ "$p" == /* && "$p" != *[\"\'\\\`\$]* ]] || die "BACKUP_PATHS must be absolute paths without quotes: $p"
    [ -e "$p" ] || die "BACKUP_PATHS: $p does not exist"
  done
  [ ! -e "$SVC" ] || die "$SVC already exists; nothing changed (use: sudo bash restic-backup.sh run)"

  export DEBIAN_FRONTEND=noninteractive
  say "Installing restic"
  apt-get update -q
  apt-get install -y -q restic openssh-client ca-certificates
  restic version

  mkdir -p "$DIR"; chmod 700 "$DIR"
  if [ -s "$DIR/password" ]; then
    say "Keeping the existing $DIR/password"
  else
    head -c 32 /dev/urandom | base64 -w0 >"$DIR/password"; echo >>"$DIR/password"
  fi
  chmod 600 "$DIR/password"
  {
    echo "RESTIC_REPOSITORY=\"$repo\""
    echo "RESTIC_PASSWORD_FILE=\"$DIR/password\""
    [ -n "${AWS_ACCESS_KEY_ID:-}" ] && echo "AWS_ACCESS_KEY_ID=\"$AWS_ACCESS_KEY_ID\""
    [ -n "${AWS_SECRET_ACCESS_KEY:-}" ] && echo "AWS_SECRET_ACCESS_KEY=\"$AWS_SECRET_ACCESS_KEY\""
    echo "BACKUP_PATHS=\"$paths\""
    echo "KEEP=\"$keep\""
  } >"$DIR/env"
  chmod 600 "$DIR/env"
  load_env

  say "Checking the repository"
  if restic cat config >/dev/null 2>&1; then
    echo "The repository already exists and opens with this password: using it."
  else
    say "Creating the repository (restic init)"
    restic init || die "restic init failed. If the repository already exists, put its password in $DIR/password and run again. For sftp check SSH key login first."
  fi

  cat >"$RUNNER" <<'EOF'
#!/bin/sh
# written by restic-backup.sh: one backup, then thin out old snapshots
set -eu
set -a; . /etc/restic/env; set +a
# shellcheck disable=SC2086
restic backup --exclude-caches $BACKUP_PATHS
# shellcheck disable=SC2086
restic forget $KEEP --prune
EOF
  chmod 700 "$RUNNER"
  cat >"$SVC" <<EOF
[Unit]
Description=restic backup
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=$RUNNER
Nice=10
IOSchedulingClass=idle
EOF
  cat >"$TIMER" <<EOF
[Unit]
Description=Run restic backup

[Timer]
OnCalendar=$when
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
EOF
  chmod 644 "$SVC" "$TIMER"
  systemd-analyze calendar "$when" >/dev/null 2>&1 || { rm -f "$SVC" "$TIMER"; die "BACKUP_TIME is not a valid systemd calendar time: $when"; }
  systemctl daemon-reload
  systemctl enable --quiet --now restic-backup.timer
  systemctl start --no-block restic-backup.service
  echo
  echo "Done. Backups of: $paths"
  echo "Schedule: $when (+ up to 1 hour). The first backup is running now: journalctl -u restic-backup -f"
  echo
  echo "IMPORTANT: copy the password to a safe place now (password manager, paper):"
  echo "    sudo cat $DIR/password"
  echo "Without it nobody, including you, can read these backups."
  echo
  echo "Test a restore later:  sudo bash restic-backup.sh snapshots"
  echo "                       sudo bash -c 'set -a; . $DIR/env; restic restore latest --target /tmp/restore-test'"
}

main() {
  check_system
  case "${1:-install}" in
    install) install_backup ;;
    run) [ -e "$SVC" ] || die "not installed yet"; systemctl start restic-backup.service; systemctl --no-pager status restic-backup.service --lines=5 || true ;;
    snapshots) load_env; restic snapshots ;;
    *) die "usage: restic-backup.sh [install|run|snapshots]" ;;
  esac
}

# The whole file is read before anything runs, so a half-finished download does nothing.
main "$@"
