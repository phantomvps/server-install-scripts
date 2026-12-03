#!/usr/bin/env bash
# Read-only check of a new server: what you got, and what to fix first.
# Works on Ubuntu 22.04/24.04 and Debian 12/13 (most other Linux systems too). Root gives the full report.
# Guide: https://phantomvps.com/blog/check-a-new-vps-one-command
# Status: BETA. Read it before you run it. Problems: support@phantomvps.com
#
# It changes NOTHING: no packages, no settings, no network calls to anyone (no telemetry, no public-IP lookup).
# Optional: DISK_TEST=1 writes one 256 MB test file in /var/tmp for a rough write speed, then deletes it.
set -uo pipefail     # no "-e": a missing tool must not stop the report

h()    { printf '\n== %s\n' "$*"; }
kv()   { printf '%-22s %s\n' "$1" "$2"; }
warn() { printf '  ! %s\n' "$*"; WARN=$((WARN + 1)); }
have() { command -v "$1" >/dev/null 2>&1; }
WARN=0

main() {
  local root=0; [ "$(id -u)" -eq 0 ] && root=1
  [ "$root" = 1 ] || echo "(not root: some checks are skipped; run with sudo for the full report)"

  h "System"
  . /etc/os-release 2>/dev/null || true
  kv "OS" "${PRETTY_NAME:-unknown}"
  kv "Kernel" "$(uname -r)"
  kv "Virtualization" "$(systemd-detect-virt 2>/dev/null || echo unknown)"
  kv "Uptime" "$(uptime -p 2>/dev/null || true)"
  kv "Load (1/5/15 min)" "$(cut -d' ' -f1-3 /proc/loadavg)"

  h "CPU and memory"
  kv "CPU model" "$(awk -F': ' '/^model name/{print $2; exit}' /proc/cpuinfo)"
  kv "CPU threads" "$(nproc)"
  grep -qw -e vmx -e svm /proc/cpuinfo && kv "Nested virt flags" "present (vmx/svm)"
  kv "Memory" "$(free -h | awk '/^Mem:/{print $2" total, "$7" available"}')"
  kv "Swap" "$(free -h | awk '/^Swap:/{print $2" total, "$3" used"}')"
  [ "$(free -m | awk '/^Swap:/{print $2}')" = 0 ] && [ "$(free -m | awk '/^Mem:/{print $2}')" -lt 4096 ] \
    && warn "no swap on a small server: consider a swap file (see the add-swap guide)"

  h "Disks"
  df -hT -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null | sed 's/^/  /'
  have lsblk && lsblk -d -e 7,11 -o NAME,SIZE,ROTA,MODEL 2>/dev/null | sed 's/^/  /'
  local usep; usep=$(df --output=pcent / | tail -1 | tr -dc '0-9')
  [ -n "$usep" ] && [ "$usep" -ge 85 ] && warn "root filesystem is ${usep}% full"
  if [ "${DISK_TEST:-0}" = 1 ]; then
    local f; f=$(mktemp /var/tmp/vps-check.XXXXXX)
    kv "Write test (256 MB)" "$(dd if=/dev/zero of="$f" bs=1M count=256 oflag=direct 2>&1 | awk -F', ' 'END{print $NF}')"
    rm -f "$f"
  fi

  h "Network"
  ip -brief address 2>/dev/null | grep -v '^lo ' | sed 's/^/  /'
  kv "Default route" "$(ip route show default 2>/dev/null | awk '{print $3" via "$5; exit}')"
  ip -6 route show default 2>/dev/null | grep -q . && kv "IPv6 default route" "yes" || kv "IPv6 default route" "none"
  kv "DNS servers" "$(awk '/^nameserver/{printf "%s ", $2}' /etc/resolv.conf 2>/dev/null)"
  if have resolvectl; then
    resolvectl dns 2>/dev/null | awk -F': ' 'NF>1 && $2!=""{print "  resolved: "$2}' | sort -u
  fi

  h "Listening services (everything here can be reached unless a firewall blocks it)"
  if have ss; then
    ss -H -tulpn 2>/dev/null | awk '{p=$7; sub(/^users:\(\("/,"",p); sub(/".*/,"",p); printf "  %-4s %-28s %s\n",$1,$5,p}' | sort -u
  fi

  h "Security basics"
  if have sshd && [ "$root" = 1 ]; then
    local T; T=$(sshd -T 2>/dev/null)
    kv "SSH port(s)" "$(echo "$T" | awk '$1=="port"{printf "%s ", $2}')"
    kv "SSH root login" "$(echo "$T" | awk '$1=="permitrootlogin"{print $2}')"
    kv "SSH password login" "$(echo "$T" | awk '$1=="passwordauthentication"{print $2}')"
    echo "$T" | grep -q '^passwordauthentication yes' && warn "SSH accepts passwords: use keys and turn passwords off (harden script)"
    echo "$T" | grep -q '^permitrootlogin yes' && warn "root can log in with a password"
  fi
  if have ufw && [ "$root" = 1 ]; then
    kv "Firewall (ufw)" "$(ufw status 2>/dev/null | head -1 | sed 's/Status: //')"
    ufw status 2>/dev/null | grep -q '^Status: active' || warn "ufw firewall is off"
  elif have nft && [ "$root" = 1 ]; then
    kv "nftables rules" "$(nft list ruleset 2>/dev/null | grep -c 'chain ' ) chains"
  elif [ "$root" = 1 ]; then
    kv "Firewall" "ufw not installed"
  else
    kv "Firewall" "skipped (needs root)"
  fi
  if have fail2ban-client && [ "$root" = 1 ]; then kv "fail2ban" "$(fail2ban-client status 2>/dev/null | awk -F': ' '/Jail list/{print $2}')"; fi
  if [ "$root" = 1 ] && have journalctl; then
    kv "Failed SSH logins 24h" "$(journalctl -q --since '-24h' -u ssh -u sshd 2>/dev/null | grep -cE 'Failed password|Invalid user')"
  fi

  h "Updates"
  if have apt; then
    # Uses the package lists already on disk (no "apt update" here, so nothing changes).
    local n; n=$(apt list --upgradable 2>/dev/null | grep -c '/')
    kv "Upgradable packages" "$n (from the last 'apt update')"
    [ -f /etc/apt/apt.conf.d/20auto-upgrades ] && grep -q 'Unattended-Upgrade "1"' /etc/apt/apt.conf.d/20auto-upgrades \
      && kv "Automatic updates" "on" || { kv "Automatic updates" "off"; warn "automatic security updates are off"; }
  fi
  [ -f /var/run/reboot-required ] && warn "a reboot is required to finish updates"

  h "Summary"
  if [ "$WARN" = 0 ]; then echo "  No warnings."; else echo "  $WARN warning(s) above, marked with '!'."; fi
  echo "  This script changed nothing."
}
main "$@"
