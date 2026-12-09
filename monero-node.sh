#!/usr/bin/env bash
# Monero node (monerod) as a systemd service on a fresh Ubuntu 22.04/24.04 or Debian 12/13 server (amd64 or arm64).
# Guide: https://phantomvps.com/blog/monero-node-one-command-install
# Status: tested on fresh Ubuntu 24.04 and Debian 12 servers (9 December 2026). Use it on a fresh server and read it before you run it. Problems: support@phantomvps.com
#
# Usage:
#   sudo bash monero-node.sh            install a pruned node and start syncing
#   sudo FULL=1 bash monero-node.sh     install a full (not pruned) node
#   sudo bash monero-node.sh update     install the newest release (verified the same way) and restart
#   sudo bash monero-node.sh status     show sync status
#
# Settings (environment variables):
#   FULL=1          keep the whole blockchain (needs much more disk); default is a pruned node
#   PUBLIC_RPC=1    also offer the restricted (view-only) RPC on port 18089 to everyone, for your own wallets
#                   on other devices; default: RPC only on 127.0.0.1:18081 (use an SSH tunnel)
#   SKIP_DISK_CHECK=1  do not stop when free disk space looks too small
#
# How the download is checked: hashes.txt from getmonero.org must carry a valid GPG signature from the
# binaryFate key (fingerprint 81AC591FE9C4B65C5806AFC3F0AF4D462A0BDF92, pinned below; key file from the
# official monero repository on GitHub), and the archive's SHA-256 must match the signed list.
#
# What it changes: installs curl, gnupg and bzip2; creates the system user "monero"; unpacks the release to
# /opt/monero and links /usr/local/bin/monerod; writes /etc/monero/monerod.conf and the systemd unit
# monerod.service (the hardened unit from the monero repository); blockchain in /var/lib/monero, log in
# /var/log/monero. Opens TCP 18080 (and 18089 with PUBLIC_RPC=1) in ufw only if ufw is already active.
# It does not touch SSH.
# Undo: systemctl disable --now monerod; rm /etc/systemd/system/monerod.service /usr/local/bin/monerod
#       rm -r /opt/monero /etc/monero /var/lib/monero /var/log/monero; userdel monero; systemctl daemon-reload
# No telemetry. Network use: apt mirrors, getmonero.org, raw.githubusercontent.com, then the Monero P2P network.
# Made by the PhantomVPS team. Works with any provider. Use it lawfully.
set -euo pipefail

FPR=81AC591FE9C4B65C5806AFC3F0AF4D462A0BDF92
KEY_URL=https://raw.githubusercontent.com/monero-project/monero/master/utils/gpg_keys/binaryfate.asc
HASHES_URL=https://www.getmonero.org/downloads/hashes.txt
DL=https://downloads.getmonero.org/cli
CONF=/etc/monero/monerod.conf
UNIT=/etc/systemd/system/monerod.service

die() { echo "Error: $*" >&2; exit 1; }
say() { echo "==> $*"; }
ufw_active() { command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q '^Status: active'; }

check_system() {
  [ "$(id -u)" -eq 0 ] || die "run this as root (sudo bash monero-node.sh)"
  [ -r /etc/os-release ] || die "cannot read /etc/os-release"
  . /etc/os-release
  case "${ID}:${VERSION_ID:-}" in
    ubuntu:22.04|ubuntu:24.04|debian:12|debian:13) ;;
    *) die "supported: Ubuntu 22.04/24.04 and Debian 12/13 (this is ${PRETTY_NAME:-unknown})" ;;
  esac
  case "$(dpkg --print-architecture)" in
    amd64) PLAT=linux-x64 ;;
    arm64) PLAT=linux-armv8 ;;
    *) die "supported CPU types: amd64 and arm64" ;;
  esac
  [ -d /run/systemd/system ] || die "systemd is required"
}

# Download, verify (GPG + SHA-256) and unpack the newest release; point /usr/local/bin/monerod at it.
fetch_release() {
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -q
  apt-get install -y -q curl gnupg bzip2 ca-certificates
  local tmp g file sum got dest
  tmp=$(mktemp -d); g="$tmp/gnupg"; mkdir -m 700 "$g"
  say "Downloading the signing key and the signed hash list"
  curl -fsSL -o "$tmp/key.asc" "$KEY_URL" || { rm -rf "$tmp"; die "could not download the signing key"; }
  curl -fsSL -o "$tmp/hashes.txt" "$HASHES_URL" || { rm -rf "$tmp"; die "could not download hashes.txt"; }
  gpg --homedir "$g" --batch --quiet --import "$tmp/key.asc" 2>/dev/null
  gpg --homedir "$g" --batch --with-colons --fingerprint | grep -q "^fpr:::::::::$FPR:" \
    || { rm -rf "$tmp"; die "the downloaded key is not the expected binaryFate key; stopping"; }
  # Use only the text that the signature covers.
  gpg --homedir "$g" --batch --status-fd 3 -o "$tmp/signed.txt" --decrypt "$tmp/hashes.txt" 3>"$tmp/status" 2>/dev/null || true
  grep -q "^\[GNUPG:\] VALIDSIG .* $FPR\$" "$tmp/status" \
    || { rm -rf "$tmp"; die "GPG signature check of hashes.txt FAILED; nothing installed"; }
  read -r sum file < <(grep -E "^[0-9a-f]{64}  monero-$PLAT-v[0-9.]+\.tar\.bz2\$" "$tmp/signed.txt" | head -1) \
    || { rm -rf "$tmp"; die "no $PLAT archive listed in hashes.txt"; }
  say "Downloading $file"
  curl -fsSL -o "$tmp/$file" "$DL/$file" || { rm -rf "$tmp"; die "download failed"; }
  got=$(sha256sum "$tmp/$file" | awk '{print $1}')
  [ "$got" = "$sum" ] || { rm -rf "$tmp"; die "SHA-256 check FAILED for $file; nothing installed"; }
  say "Signature and SHA-256 are OK"
  dest="/opt/monero/${file%.tar.bz2}"
  rm -rf "$dest.new"; mkdir -p "$dest.new"
  tar -xjf "$tmp/$file" -C "$dest.new" --strip-components=1 --no-same-owner
  [ -x "$dest.new/monerod" ] || { rm -rf "$tmp" "$dest.new"; die "monerod not found in the archive"; }
  rm -rf "$dest"; mv "$dest.new" "$dest"
  chown -R root:root "$dest"; chmod -R go-w "$dest"
  ln -sfn "$dest/monerod" /usr/local/bin/monerod
  rm -rf "$tmp"
  /usr/local/bin/monerod --version
}

install_node() {
  [ ! -e "$UNIT" ] || die "$UNIT already exists; nothing changed (to update: sudo bash monero-node.sh update)"
  local need free mem
  if [ "${FULL:-0}" = 1 ]; then need=300; else need=120; fi
  mkdir -p /var/lib/monero
  free=$(df --output=avail -BG /var/lib/monero | tail -1 | tr -dc '0-9')
  if [ "$free" -lt "$need" ] && [ "${SKIP_DISK_CHECK:-0}" != 1 ]; then
    rmdir /var/lib/monero 2>/dev/null || true
    die "only ${free} GB free for /var/lib/monero; this node type needs about ${need} GB or more (SKIP_DISK_CHECK=1 to go on anyway)"
  fi
  mem=$(awk '/^MemTotal:/{print int($2/1024)}' /proc/meminfo)
  [ "$mem" -ge 1800 ] || echo "Warning: ${mem} MB of RAM; 2 GB or more is recommended. Consider adding swap."

  fetch_release
  id monero >/dev/null 2>&1 || useradd --system --home-dir /var/lib/monero --no-create-home --shell /usr/sbin/nologin monero
  chown monero:monero /var/lib/monero; chmod 750 /var/lib/monero
  mkdir -p /etc/monero
  {
    echo "# written by monero-node.sh - see: monerod --help"
    echo "data-dir=/var/lib/monero"
    echo "log-file=/var/log/monero/monero.log"
    echo "log-level=0"
    if [ "${FULL:-0}" != 1 ]; then
      echo "prune-blockchain=1"
      echo "sync-pruned-blocks=1"
    fi
    echo "p2p-bind-port=18080"
    echo "rpc-bind-ip=127.0.0.1"
    echo "rpc-bind-port=18081"
    if [ "${PUBLIC_RPC:-0}" = 1 ]; then
      echo "rpc-restricted-bind-ip=0.0.0.0"
      echo "rpc-restricted-bind-port=18089"
    fi
    echo "no-igd=1"
    echo "enable-dns-blocklist=1"
  } >"$CONF"
  chmod 644 "$CONF"

  # Unit file from the monero repository (utils/systemd/monerod.service).
  cat >"$UNIT" <<'EOF'
[Unit]
Description=Monero Daemon
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/monerod --config-file /etc/monero/monerod.conf --non-interactive

Restart=always
RestartSec=30
LimitNOFILE=65536

User=monero
Group=monero
StateDirectory=monero
StateDirectoryMode=0750
LogsDirectory=monero
LogsDirectoryMode=0750

StandardOutput=journal
StandardError=journal

NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
ProtectProc=invisible
RestrictNamespaces=yes
RestrictRealtime=yes
RestrictSUIDSGID=yes
LockPersonality=yes
RemoveIPC=yes
# monerod aborts at startup without AF_NETLINK
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX AF_NETLINK
SystemCallArchitectures=native
SystemCallFilter=@system-service
SystemCallFilter=~@privileged
CapabilityBoundingSet=
UMask=0077
# MemoryDenyWriteExecute is omitted: it breaks the RandomX JIT

[Install]
WantedBy=multi-user.target
EOF
  chmod 644 "$UNIT"
  systemctl daemon-reload
  systemctl enable --quiet --now monerod
  sleep 5
  systemctl is-active --quiet monerod || die "monerod did not start. See: journalctl -u monerod -e and /var/log/monero/monero.log"

  if ufw_active; then
    ufw allow 18080/tcp >/dev/null
    if [ "${PUBLIC_RPC:-0}" = 1 ]; then
      ufw allow 18089/tcp >/dev/null
      echo "ufw is active: opened TCP 18080 and 18089."
    else
      echo "ufw is active: opened TCP 18080."
    fi
  fi
  echo
  echo "Done. monerod is running and syncing; the first sync takes many hours (often a day or more)."
  echo "Progress:   sudo bash monero-node.sh status     or: journalctl -u monerod -f"
  echo "Wallet on your computer: ssh -N -L 18081:127.0.0.1:18081 root@YOUR_SERVER, then use 127.0.0.1:18081 as the node."
  [ "${PUBLIC_RPC:-0}" = 1 ] && echo "Restricted RPC for your wallets: YOUR_SERVER:18089"
  echo "If your provider has its own firewall, allow TCP 18080 there too."
}

status() {
  [ -x /usr/local/bin/monerod ] || die "monerod is not installed"
  systemctl --no-pager --lines=0 status monerod || true
  local info h t
  info=$(curl -fsS --max-time 10 http://127.0.0.1:18081/get_info 2>/dev/null | tr -d ' \n') \
    || { echo "The node is not answering yet; it may still be starting."; return 0; }
  h=$(grep -o '"height":[0-9]*' <<<"$info" | head -1 | cut -d: -f2)
  t=$(grep -o '"target_height":[0-9]*' <<<"$info" | head -1 | cut -d: -f2)
  echo "Height: ${h:-?}   network height: ${t:-?} (0 = not known yet)"
  if grep -q '"synchronized":true' <<<"$info"; then echo "Synchronized: yes"; else echo "Synchronized: not yet"; fi
}

update_node() {
  [ -e "$UNIT" ] || die "not installed yet"
  local old; old=$(readlink -f /usr/local/bin/monerod)
  fetch_release
  systemctl restart monerod
  sleep 5
  systemctl is-active --quiet monerod || die "monerod did not start after the update. See: journalctl -u monerod -e (old version still in $(dirname "$old"))"
  echo "Done. Updated and restarted. Old versions in /opt/monero can be deleted."
}

main() {
  check_system
  case "${1:-install}" in
    install) install_node ;;
    update) update_node ;;
    status) status ;;
    *) die "usage: monero-node.sh [install|update|status]" ;;
  esac
}

# The whole file is read before anything runs, so a half-finished download does nothing.
main "$@"
