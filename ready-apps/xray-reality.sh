#!/usr/bin/env bash
# PhantomVPS ready app 'xray-reality' (contract v1).
#   bash xray-reality.sh [preflight|install|verify|uninstall|status]     settings: REALITY_SNI XRAY_HOST XRAY_PORT
PA_APP=xray-reality
PA_ALLOWED="REALITY_SNI XRAY_HOST XRAY_PORT"
PA_MIN_RAM_MB=256
PA_MIN_DISK_GB=1
# ---------------------------------------------------------------------------------------------
# PhantomVPS ready-apps contract library (contract v1). Included in every app script.
#
#   bash APP.sh [preflight|install|verify|uninstall|status]      (default: install)
#
# Settings come from the environment, or (PA_PARAMS_STDIN=1) as KEY=VALUE lines on stdin, so that
# secrets never appear on a command line. On stdin only the settings of this app are accepted.
# The LAST line of the output is always exactly one
#   PHANTOM_RESULT {"ok":true|false,"app":...,"action":...,"changed":...,"creds":{...},...}
# install    = preflight + install + verify. Re-running it on a box where it is already installed changes
#              nothing and prints the same result (changed:false). A failed install is rolled back; data that
#              was on the box before the install started is never removed by a rollback.
# uninstall  = removes what install added (packages, users, firewall rules, files). App data (vault,
#              chain, backups password, monitor database, site files) is kept unless PA_PURGE_DATA=1.
# State: /var/lib/phantom-apps/<app>/ (root only). Secrets are created on the box, files mode 600.
# Firewall: if ufw is off it is turned on with SSH and every port that already listens for the outside
# allowed first; a firewall that is already on is left as the owner set it. An app opens only its own ports.
# Docker publishes on 127.0.0.1 unless the app needs a public port.
# One job at a time per server (lock /run/lock/phantom-apps.lock).
# ---------------------------------------------------------------------------------------------
set -Eeuo pipefail
umask 077
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C
export NEEDRESTART_SUSPEND=1   # our package installs never restart other services on the server

PA_ROOT=/var/lib/phantom-apps
PA_DIR=$PA_ROOT/$PA_APP
PA_ACTION=${1:-install}
PA_CHANGED=false
PA_DONE=0
PA_TRACKING=0
PA_KEEP_DATA=0
PA_ERR_CODE=""
PA_ERR_MSG=""
PA_FIELDS=""
PA_CREDS=""
PA_PORTS=""
PA_CHECKS=""
PA_LINE=""
PA_TMP=""
PA_APT_UPDATED=0
PA_COMMON_PARAMS="PA_PURGE_DATA PA_FORCE PA_PUBLIC_IP PA_TEST_SKIP_SIZE PA_TEST_FAIL"
APT=(apt-get -y -q -o DPkg::Lock::Timeout=600 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

# ---------- output ----------
pa_js() {
  local s=$1
  s=${s//\\/\\\\}; s=${s//\"/\\\"}; s=${s//$'\n'/\\n}; s=${s//$'\r'/\\r}; s=${s//$'\t'/\\t}
  s=${s//[$'\001'-$'\037'$'\177']/}
  printf '"%s"' "$s"
}
pa_field() { PA_FIELDS+=",$(pa_js "$1"):$(pa_js "$2")"; }
pa_field_raw() { PA_FIELDS+=",$(pa_js "$1"):$2"; }
pa_cred() { PA_CREDS+="${PA_CREDS:+,}$(pa_js "$1"):$(pa_js "$2")"; }
# pa_port PORT PROTO public|local
pa_port() { PA_PORTS+="${PA_PORTS:+,}{\"port\":$1,\"proto\":\"$2\",\"public\":$([ "$3" = public ] && echo true || echo false)}"; }
pa_check() { PA_CHECKS+="${PA_CHECKS:+,}$(pa_js "$1"):$2"; }
say() { echo "==> $*"; }
# pa_v NAME CMD... : one named check for verify (records true/false, never stops the script)
PA_VFAIL=0
pa_v() { local n=$1; shift; if "$@" >/dev/null 2>&1; then pa_check "$n" true; else pa_check "$n" false; PA_VFAIL=1; echo "check failed: $n" >&2; fi; return 0; }
pa_fail() { PA_ERR_CODE=$1; PA_ERR_MSG=$2; echo "Error: $2" >&2; exit 1; }

# pa_rollback PURGE : undo an install that did not finish. PURGE=1 also removes the app's data (only right
# when the data was created by this very install), PURGE=0 keeps it.
pa_rollback() {
  (
    set +e
    PA_PURGE_DATA=$1; PA_ROLLBACK=1
    pa_track_end "$PA_DIR"
    # an app that refuses to be removed (something else depends on it) stops the rollback here
    ( app_uninstall ) || exit 0
    pa_ufw_remove_app "$PA_APP"
    pa_pkgs_remove "$PA_DIR"
    ( app_after_purge )
    pa_ids_remove "$PA_DIR"
    rm -rf "$PA_DIR"
    rmdir "$PA_ROOT" 2>/dev/null
    exit 0
  )
}

pa_emit() {
  local rc=$? ok=true err=null
  [ "$PA_DONE" = 1 ] && return 0
  PA_DONE=1
  set +e
  trap '' TERM INT HUP
  if [ "$rc" -ne 0 ] && [ -z "$PA_ERR_CODE" ]; then PA_ERR_CODE=step_failed; PA_ERR_MSG="a step failed (exit $rc, line ${PA_LINE:-?})"; fi
  if [ -n "$PA_ERR_CODE" ]; then
    ok=false
    if [ "$PA_ACTION" = install ] && [ "$PA_TRACKING" = 1 ]; then
      echo "Rolling back the failed install..." >&2
      if [ "$PA_KEEP_DATA" = 1 ]; then pa_rollback 0 >/dev/null 2>&1; pa_field_raw data_kept true; else pa_rollback 1 >/dev/null 2>&1; fi
      pa_field_raw rolled_back true
      PA_CREDS=""; PA_PORTS=""
    fi
    err="{\"code\":$(pa_js "$PA_ERR_CODE"),\"message\":$(pa_js "$PA_ERR_MSG")}"
  fi
  case "$PA_TMP" in "$PA_ROOT"/.tmp.*) rm -rf "$PA_TMP"; rmdir "$PA_ROOT" 2>/dev/null ;; esac
  printf 'PHANTOM_RESULT {"ok":%s,"app":%s,"action":%s,"changed":%s,"contract":1,"app_version":%s,"os":%s%s,"creds":{%s},"ports":[%s],"checks":{%s},"error":%s}\n' \
    "$ok" "$(pa_js "$PA_APP")" "$(pa_js "$PA_ACTION")" "$PA_CHANGED" "$(pa_js "${PA_APP_VERSION:-}")" "$(pa_js "${PA_OS:-}")" \
    "$PA_FIELDS" "$PA_CREDS" "$PA_PORTS" "$PA_CHECKS" "$err"
}
trap 'PA_LINE=$LINENO' ERR
trap pa_emit EXIT
trap 'PA_ERR_CODE=interrupted; PA_ERR_MSG="the job was stopped before it finished"; exit 143' TERM INT HUP

# ---------- settings from stdin (secrets) ----------
pa_read_params() {
  [ "${PA_PARAMS_STDIN:-0}" = 1 ] || return 0
  local line k v
  while IFS= read -r line || [ -n "$line" ]; do
    [ -z "$line" ] && continue
    [[ "$line" == *=* ]] || pa_fail bad_param "settings on stdin must be KEY=VALUE lines"
    k=${line%%=*}; v=${line#*=}
    [[ "$k" =~ ^[A-Z][A-Z0-9_]{0,40}$ ]] || pa_fail bad_param "bad setting name on stdin"
    # only this app's own settings: nothing else in the script can be overwritten from outside
    [[ " ${PA_ALLOWED:-} $PA_COMMON_PARAMS " == *" $k "* ]] || pa_fail bad_param "$PA_APP has no setting called $k"
    [ ${#v} -le 4096 ] || pa_fail bad_param "the value of $k is too long"
    [[ "$v" != *$'\r'* ]] || pa_fail bad_param "the value of $k has a line break in it"
    printf -v "$k" '%s' "$v"; export "${k?}"
  done
}

# ---------- system ----------
pa_os() {
  [ "$(id -u)" -eq 0 ] || pa_fail not_root "run this as root"
  [ -r /etc/os-release ] || pa_fail os "cannot read /etc/os-release"
  . /etc/os-release
  PA_OS="${ID}-${VERSION_ID:-}"; PA_OS_ID=$ID; PA_OS_VER=${VERSION_ID:-}; PA_CODENAME=${VERSION_CODENAME:-}
  case "$PA_OS" in ubuntu-22.04|ubuntu-24.04|debian-12|debian-13) ;; *) pa_fail os_unsupported "supported: Ubuntu 22.04/24.04, Debian 12/13 (this is ${PRETTY_NAME:-unknown})" ;; esac
  PA_ARCH=$(dpkg --print-architecture)
  case "$PA_ARCH" in amd64|arm64) ;; *) pa_fail arch_unsupported "supported CPU types: amd64, arm64" ;; esac
  [ -d /run/systemd/system ] || pa_fail no_systemd "systemd is required"
}
pa_lock() {
  mkdir -p /run/lock
  exec 9>/run/lock/phantom-apps.lock
  flock -w "${PA_LOCK_WAIT:-900}" 9 || pa_fail busy "another phantom-apps job is running on this server"
}
# a server sold as "1 GB" reports a little less (kernel, firmware): 10 % slack
pa_need_ram_mb() { local m; m=$(awk '/^MemTotal:/{print int($2/1024)}' /proc/meminfo); [ "$m" -ge $(($1 * 90 / 100)) ] || pa_fail low_ram "needs ${1} MB RAM, this server has ${m} MB"; }
pa_need_disk_gb() {
  local f p=${2:-/}
  while [ ! -e "$p" ] && [ "$p" != / ]; do p=$(dirname "$p"); done
  f=$(df --output=avail -BG "$p" | tail -1 | tr -dc '0-9')
  [ "$f" -ge "$1" ] || pa_fail low_disk "needs ${1} GB free disk, ${f} GB free"
}
# the sizes from the catalog (PA_TEST_SKIP_SIZE=1 is for small test servers only)
pa_size_check() {
  [ "${PA_TEST_SKIP_SIZE:-0}" = 1 ] && return 0
  [ "${PA_MIN_RAM_MB:-0}" -gt 0 ] && pa_need_ram_mb "$PA_MIN_RAM_MB"
  [ "${PA_MIN_DISK_GB:-0}" -gt 0 ] && pa_need_disk_gb "$PA_MIN_DISK_GB" "${PA_DISK_PATH:-/}"
  return 0
}
# pa_out_has REGEX CMD... : run CMD to its end, then look for REGEX (grep -E) in what it printed.
# (In "cmd | grep -q" grep leaves at the first match and cmd can die of a broken pipe; with pipefail that
# reads as "not found". So conditions never use that form here.)
pa_out_has() { local pat=$1 out; shift; out=$("$@" 2>/dev/null) || true; grep -qE -- "$pat" <<<"$out"; }
pa_port_free() { ! pa_out_has . ss -Hln${2:-t} "( sport = :$1 )"; }
pa_public_ip() {
  local nif ip
  nif=$(ip -4 route show default | awk '{for(i=1;i<NF;i++) if($i=="dev"){print $(i+1); exit}}')
  ip=$(ip -4 -o addr show dev "${nif:-lo}" scope global 2>/dev/null | awk '{split($4,a,"/"); print a[1]; exit}')
  case "$ip" in ""|10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*)
    ip=${PA_PUBLIC_IP:-}
    [[ -z "$ip" || "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || pa_fail bad_param "PA_PUBLIC_IP must be an IPv4 address" ;;
  esac
  [ -n "$ip" ] || pa_fail no_public_ip "no public IPv4 found on this server (set PA_PUBLIC_IP)"
  echo "$ip"
}
pa_default_if() { ip -4 route show default | awk '{for(i=1;i<NF;i++) if($i=="dev"){print $(i+1); exit}}'; }
pa_is_host() { [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$ ]]; }
pa_is_domain() { [[ ${#1} -le 253 && "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,24}$ ]]; }
pa_rand() { local n=${1:-24} s=""; while [ ${#s} -lt "$n" ]; do s+=$(head -c 64 /dev/urandom | tr -dc 'A-Za-z0-9'); done; echo "${s:0:$n}"; }
pa_wait() { # pa_wait SECONDS CMD... : retry every 2 s
  local t=$1 i; shift
  for ((i = 0; i < t; i += 2)); do "$@" >/dev/null 2>&1 && return 0; sleep 2; done
  return 1
}
pa_pkg_gone() { ! pa_out_has '^.i' dpkg-query -W -f '${db:Status-Abbrev}' "$1"; }
pa_sha256_ok() { [ "$(sha256sum "$1" | awk '{print $1}')" = "$2" ]; }
pa_mktemp() { mktemp -d -p "$PA_TMP"; }

# ---------- apt + tracking (so uninstall removes exactly what install added) ----------
pa_apt_update() {
  [ "$PA_APT_UPDATED" = 1 ] && return 0
  "${APT[@]}" update >/dev/null 2>&1 || { sleep 5; "${APT[@]}" update >/dev/null 2>&1; } || pa_fail apt "the package lists could not be updated (apt-get update)"
  PA_APT_UPDATED=1
}
pa_pkgs_now() { dpkg-query -W -f '${db:Status-Abbrev} ${Package}\n' 2>/dev/null | awk '$1 ~ /^.i/{print $2}' | sort -u; }
# pa_apt_install DIR PKG[=VERSION]...  Every name is written to DIR/pkgs.requested ("this app needs it"),
# also when the package is already there: another app's uninstall must not take it away.
pa_apt_install() {
  local d=$1 p n want=(); shift
  for p in "$@"; do
    n=${p%%=*}
    grep -qxF "$n" "$d/pkgs.requested" 2>/dev/null || echo "$n" >>"$d/pkgs.requested"
    # only what is missing: asking apt for an installed package would mark it "manual" and change the box
    if pa_pkg_gone "$n"; then want+=("$p"); fi
  done
  [ ${#want[@]} -gt 0 ] || return 0
  pa_apt_update
  "${APT[@]}" install "${want[@]}" >/dev/null 2>&1 || { sleep 5; "${APT[@]}" install "${want[@]}" >/dev/null; } \
    || pa_fail apt "packages could not be installed: ${want[*]%%=*}"
}
pa_track_begin() {
  local d=$1
  mkdir -p "$d"; chmod 700 "$d"
  [ -e "$d/track.pkgs" ] && return 0
  pa_pkgs_now >"$d/track.pkgs"
  getent passwd | cut -d: -f1 | sort -u >"$d/track.users"
  getent group | cut -d: -f1 | sort -u >"$d/track.groups"
  ls -A /etc | sort >"$d/track.etc"
  : >>"$d/pkgs.requested"
  return 0
}
# computed once, right after the install: a later call must not count what other apps or the owner added since
pa_track_end() {
  local d=$1
  [ -e "$d/track.pkgs" ] || return 0
  [ -e "$d/pkgs.added" ] && return 0
  comm -13 "$d/track.users" <(getent passwd | cut -d: -f1 | sort -u) >"$d/users.added"
  comm -13 "$d/track.groups" <(getent group | cut -d: -f1 | sort -u) >"$d/groups.added"
  comm -13 "$d/track.etc" <(ls -A /etc | sort) >"$d/etc.added"
  comm -13 "$d/track.pkgs" <(pa_pkgs_now) >"$d/pkgs.diff"
  # FABLE F11 12/12: a package is the app's only when the app asked for it or it came in as its dependency (Depends,
  # Pre-Depends, Recommends, also through virtual packages); something unattended-upgrades installed meanwhile is not
  # the app's and is never removed with it
  local req
  req=$(sort -u "$d/pkgs.requested" 2>/dev/null | grep . || true)
  if [ -n "$req" ]; then
    # shellcheck disable=SC2086
    { echo "$req"; apt-cache depends --recurse --no-suggests --no-conflicts --no-breaks --no-replaces --no-enhances $req 2>/dev/null \
        | awk '/^[^ <]/{print $1} /^ +[^ <:]+$/{print $1}'; } | sed 's/:.*$//' | sort -u >"$d/pkgs.closure"
    comm -12 "$d/pkgs.diff" "$d/pkgs.closure" >"$d/pkgs.added"
  else
    : >"$d/pkgs.added"
  fi
}
# packages another installed app asked for are kept
pa_needed_elsewhere() {
  local p=$1 f
  for f in "$PA_ROOT"/*/pkgs.requested; do
    [ -e "$f" ] || continue
    [ "$(dirname "$f")" = "$2" ] && continue
    grep -qxF "$p" "$f" && return 0
  done
  return 1
}
pa_pkgs_remove() {
  local d=$1 p all=() sim bad mark=() pre post list
  [ -s "$d/pkgs.added" ] || return 0
  while read -r p; do
    [ -n "$p" ] || continue
    pa_needed_elsewhere "$p" "$d" && continue
    pa_pkg_gone "$p" || all+=("$p")
  done <"$d/pkgs.added"
  [ ${#all[@]} -gt 0 ] || return 0
  apt-mark unhold "${all[@]}" >/dev/null 2>&1 || true
  # 1st choice: purge everything this app added, if apt would remove nothing else
  sim=$(apt-get -s purge "${all[@]}" 2>/dev/null | awk '/^(Purg|Remv) /{print $2}' | sort -u)
  bad=$(comm -23 <(echo "$sim") <(printf '%s\n' "${all[@]}" | sort -u) | grep . || true)
  if [ -n "$sim" ] && [ -z "$bad" ]; then
    "${APT[@]}" purge "${all[@]}" >/dev/null 2>&1 || true
    hash -r
    return 0
  fi
  # otherwise: only what becomes unused once this app's own packages are marked automatic
  while read -r p; do
    [ -n "$p" ] || continue
    grep -qxF "$p" "$d/pkgs.added" || continue
    pa_needed_elsewhere "$p" "$d" && continue
    mark+=("$p")
  done < <(sort -u "$d/pkgs.requested")
  [ ${#mark[@]} -gt 0 ] || return 0
  pre=$(apt-get -s autoremove 2>/dev/null | awk '/^Remv /{print $2}' | sort -u)
  apt-mark auto "${mark[@]}" >/dev/null 2>&1 || true
  post=$(apt-get -s autoremove 2>/dev/null | awk '/^Remv /{print $2}' | sort -u)
  list=$(comm -13 <(echo "$pre") <(echo "$post") | tr '\n' ' ')
  list=$(for p in $list; do grep -qxF "$p" "$d/pkgs.added" && echo "$p"; done | tr '\n' ' ' || true)
  if [ -n "${list// /}" ]; then
    # shellcheck disable=SC2086
    "${APT[@]}" purge $list >/dev/null 2>&1 || true
  fi
  hash -r
}
pa_ids_remove() {
  local d=$1 u g e n
  # folders a package left in /etc (only new ones, only when empty)
  if [ -s "$d/etc.added" ]; then while read -r e; do [ -n "$e" ] && [ -d "/etc/$e" ] && rmdir "/etc/$e" 2>/dev/null || true; done <"$d/etc.added"; fi
  # only system accounts (below 1000): a login the owner made in the meantime is never touched
  if [ -s "$d/users.added" ]; then
    while read -r u; do
      [ -n "$u" ] || continue
      n=$(id -u "$u" 2>/dev/null) || continue
      [ "$n" -lt 1000 ] && userdel "$u" >/dev/null 2>&1 || true
    done <"$d/users.added"
  fi
  if [ -s "$d/groups.added" ]; then
    while read -r g; do
      [ -n "$g" ] || continue
      n=$(getent group "$g" | cut -d: -f3) || continue
      [ -n "$n" ] && [ "$n" -lt 1000 ] && groupdel "$g" >/dev/null 2>&1 || true
    done <"$d/groups.added"
  fi
  return 0
}

# ---------- firewall ----------
pa_ssh_ports() {
  { sshd -T 2>/dev/null | awk '$1=="port"{print $2}' || true
    systemctl is-active --quiet ssh.socket 2>/dev/null && systemctl show ssh.socket -p Listen 2>/dev/null | grep -oE ':[0-9]+ \(Stream\)' | tr -dc '0-9\n'
    [ -n "${SSH_CONNECTION:-}" ] && echo "${SSH_CONNECTION##* }"
  } 2>/dev/null | grep -E '^[0-9]+$' | sort -un || true
}
# "tcp 443" lines: what listens for the outside right now (not loopback, not link-local, not the DHCP client)
pa_public_listeners() {
  ss -Hlntu 2>/dev/null | awk '{
    proto=$1; a=$5; n=split(a, x, ":"); port=x[n]; sub(/:[0-9*]+$/, "", a)
    if (proto != "tcp" && proto != "udp") next
    if (a ~ /^127\./ || a ~ /^\[::1\]/ || a ~ /^\[?fe80/ || a ~ /%lo$/) next
    if (port !~ /^[0-9]+$/ || port == 68 || port == 546) next
    print proto, port }' | sort -u
}
pa_ufw_base() {
  local d=$PA_ROOT/_base p ports proto port
  mkdir -p "$d"; chmod 700 "$d"
  if ! command -v ufw >/dev/null; then
    pa_track_begin "$d"; pa_apt_install "$d" ufw; pa_track_end "$d"
  fi
  # a firewall that is already on belongs to the owner: nothing is added to it here
  if pa_out_has '^Status: active' ufw status; then return 0; fi
  ports=$(pa_ssh_ports); [ -n "$ports" ] || ports=22
  for p in $ports; do ufw allow "$p/tcp" comment 'phantom-apps ssh' >/dev/null; done
  # turning the firewall on must not cut off anything that is reachable today
  while read -r proto port; do
    [ -n "$port" ] || continue
    [ "$proto" = tcp ] && grep -qx "$port" <<<"$ports" && continue
    ufw allow "$port/$proto" comment 'phantom-apps was open' >/dev/null
  done < <(pa_public_listeners)
  ufw --force enable >/dev/null
  echo yes >"$d/ufw_enabled_by_us"
  pa_out_has '^Status: active' ufw status || pa_fail firewall "ufw could not be turned on"
}
# pa_ufw_allow RULE... (as for "ufw allow"); the comment marks the owner app
pa_ufw_allow() {
  # the same rule made by the owner (or another app) stays theirs: not re-labelled, so uninstall will not remove it
  local have
  if [ $# -eq 1 ]; then
    have=$(ufw show added 2>/dev/null | grep -E "^ufw allow $1( comment .*)?\$" | grep -vF "comment 'phantom-app $PA_APP'" || true)
    [ -z "$have" ] || return 0
  fi
  ufw allow "$@" comment "phantom-app $PA_APP" >/dev/null
}
pa_ufw_remove_app() {
  local n
  command -v ufw >/dev/null || return 0
  while n=$(ufw status numbered 2>/dev/null | grep -E "# phantom-app $1[[:space:]]*\$" | tail -1 | sed -n 's/^\[ *\([0-9]*\)\].*/\1/p') && [ -n "$n" ]; do
    ufw --force delete "$n" >/dev/null || break
  done
}
# IP forwarding is shared (WireGuard, Docker): the value from before the first app is put back after the last one
pa_ipfwd_hold() {
  local d=$PA_ROOT/_base
  mkdir -p "$d"; chmod 700 "$d"
  [ -e "$d/ipfwd.prev" ] || sysctl -n net.ipv4.ip_forward >"$d/ipfwd.prev"
  : >"$d/ipfwd.by.$1"
}
pa_ipfwd_release() {
  local d=$PA_ROOT/_base f
  rm -f "$d/ipfwd.by.$1"
  for f in "$d"/ipfwd.by.*; do [ -e "$f" ] && return 0; done
  [ -e "$d/ipfwd.prev" ] || return 0
  sysctl -q -w "net.ipv4.ip_forward=$(cat "$d/ipfwd.prev")" || true
  rm -f "$d/ipfwd.prev"
}

# ---------- docker (shared by docker, uptime-kuma, vaultwarden) ----------
# State in $PA_ROOT/docker: owner (who asked for it first; "docker" once the Docker app itself is installed),
# ready (the engine install finished). An app that uses it has a file uses_docker in its own folder.
PA_DOCKER_VER=29.10.1
PA_CONTAINERD_VER=2.4.2-4
PA_BUILDX_VER=0.39.1
PA_COMPOSE_VER=5.8.1
PA_DOCKER_GPG=9DC858229FC7DD38854AE2D88D81803C0EBFCD88
PA_HELLO=hello-world@sha256:d773b3043ff195081ca084bcc8fa6864d64eb87ae53025ef26286eb397ef89f9
pa_docker_ours() { [ -e "$PA_ROOT/docker/owner" ]; }
pa_docker_install() { # $1 = app id that needs it
  local d=$PA_ROOT/docker s tmp
  if pa_docker_ours && [ ! -e "$d/ready" ]; then
    say "Removing a Docker install that did not finish"
    pa_docker_remove
  fi
  if command -v docker >/dev/null; then
    pa_docker_ours || echo "Docker was already on this server; using it."
    docker compose version >/dev/null 2>&1 || pa_fail docker "Docker is installed but the Compose plugin is missing"
    docker info >/dev/null 2>&1 || pa_fail docker "Docker is installed but not running (systemctl status docker)"
    return 0
  fi
  pa_track_begin "$d"
  echo "$1" >"$d/owner"
  PA_DOCKER_NEW=1
  [ -d /etc/apt/keyrings ] || : >"$d/made_keyrings"
  [ ! -e /opt/containerd ] || : >"$d/had_opt_containerd"
  [ ! -e /etc/docker ] || : >"$d/had_etc_docker"
  pa_ipfwd_hold docker
  say "Installing Docker Engine $PA_DOCKER_VER (pinned)"
  pa_apt_install "$d" ca-certificates curl gnupg
  tmp=$(pa_mktemp)
  curl -fsSL "https://download.docker.com/linux/$PA_OS_ID/gpg" -o "$tmp/docker.asc" || pa_fail download "could not download the Docker signing key"
  pa_out_has "^fpr:::::::::$PA_DOCKER_GPG:" gpg --homedir "$tmp" --batch --show-keys --with-colons "$tmp/docker.asc" \
    || pa_fail signature "the Docker signing key is not the expected one"
  install -m 0755 -d /etc/apt/keyrings
  install -m 0644 "$tmp/docker.asc" /etc/apt/keyrings/docker.asc
  rm -rf "$tmp"
  echo "deb [arch=$PA_ARCH signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/$PA_OS_ID $PA_CODENAME stable" >/etc/apt/sources.list.d/docker.list
  chmod 644 /etc/apt/sources.list.d/docker.list
  mkdir -p /etc/docker; chmod 755 /etc/docker
  # ports published without an address stay on this server; apps that must be public say 0.0.0.0 explicitly
  [ -e /etc/docker/daemon.json ] || { printf '{\n  "ip": "127.0.0.1",\n  "log-driver": "local"\n}\n' >/etc/docker/daemon.json; chmod 644 /etc/docker/daemon.json; }
  PA_APT_UPDATED=0
  s="~${PA_OS_ID}.${PA_OS_VER}~${PA_CODENAME}"
  pa_apt_install "$d" "docker-ce=5:${PA_DOCKER_VER}-1$s" "docker-ce-cli=5:${PA_DOCKER_VER}-1$s" "containerd.io=${PA_CONTAINERD_VER}$s" \
    "docker-buildx-plugin=${PA_BUILDX_VER}-1$s" "docker-compose-plugin=${PA_COMPOSE_VER}-1$s"
  apt-mark hold docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin >/dev/null
  systemctl enable --now docker >/dev/null 2>&1 || true
  pa_wait 60 docker info || pa_fail docker "Docker did not start"
  pa_track_end "$d"
  : >"$d/ready"
}
# rules and chains Docker leaves in the packet filter after it is gone
pa_docker_fw_clean() {
  local c rules
  for c in iptables ip6tables; do
    command -v "$c-save" >/dev/null && command -v "$c-restore" >/dev/null || continue
    rules=$("$c-save" 2>/dev/null) || continue
    grep -qE 'DOCKER|docker0' <<<"$rules" || continue
    grep -vE 'DOCKER|docker0|br-[0-9a-f]{12}' <<<"$rules" | "$c-restore" 2>/dev/null || true
  done
}
pa_docker_remove() { # take our Docker away, no questions (callers decide)
  local d=$PA_ROOT/docker
  [ -e "$d/ready" ] || pa_track_end "$d"
  systemctl disable --now docker.socket docker containerd >/dev/null 2>&1 || true
  apt-mark unhold docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin >/dev/null 2>&1 || true
  pa_pkgs_remove "$d"
  if pa_pkg_gone docker-ce; then
    rm -rf /var/lib/docker /var/lib/containerd /root/.docker /run/docker /run/containerd
    [ -e "$d/had_etc_docker" ] || rm -rf /etc/docker
    [ -e "$d/had_opt_containerd" ] || rm -rf /opt/containerd
    ip link delete docker0 >/dev/null 2>&1 || true
    pa_docker_fw_clean
  fi
  rm -f /etc/apt/sources.list.d/docker.list /etc/apt/keyrings/docker.asc /var/lib/apt/lists/download.docker.com_*
  if [ -e "$d/made_keyrings" ]; then rmdir /etc/apt/keyrings 2>/dev/null || true; fi
  pa_ipfwd_release docker
  pa_ids_remove "$d"
  rm -rf "$d"
  PA_APT_UPDATED=0
  hash -r
}
pa_docker_uninstall() { # remove Docker only if phantom-apps installed it and nothing uses it any more
  local d=$PA_ROOT/docker p explicit=0 why="" force=${PA_FORCE:-0}
  pa_docker_ours || return 0
  [ "$PA_APP" = docker ] && explicit=1
  # rolling back the very install that brought Docker: it goes whatever state it is in
  if [ "${PA_ROLLBACK:-0}" = 1 ] && [ "${PA_DOCKER_NEW:-0}" = 1 ]; then force=1; fi
  if [ ! -e "$d/ready" ]; then pa_docker_remove; return 0; fi   # never finished: nothing can depend on it
  for p in "$PA_ROOT"/*/uses_docker; do
    [ -e "$p" ] || continue
    [ "$(dirname "$p")" = "$PA_DIR" ] && continue
    why="it is used by $(basename "$(dirname "$p")")"; break
  done
  if [ -z "$why" ] && [ "$explicit" = 0 ] && [ "$(cat "$d/owner" 2>/dev/null)" = docker ]; then why="it was installed as its own app"; fi
  if [ -z "$why" ] && [ "$force" != 1 ]; then
    if ! docker info >/dev/null 2>&1; then
      systemctl start docker >/dev/null 2>&1 || true
      pa_wait 30 docker info || why="it does not start, so its containers cannot be checked"
    fi
    if [ -z "$why" ] && [ -n "$(docker ps -aq 2>/dev/null)" ]; then why="containers exist"; fi
    if [ -z "$why" ] && [ -n "$(docker volume ls -q 2>/dev/null)" ]; then why="volumes with data exist"; fi
  fi
  if [ -n "$why" ]; then
    [ "$explicit" = 0 ] || pa_fail in_use "Docker is not removed: $why (PA_FORCE=1 removes it together with all containers and volumes)"
    echo "Docker stays: $why."
    return 0
  fi
  pa_docker_remove
}

# ---------- snapshot (test harness: is the box clean after uninstall?) ----------
pa_snapshot() {
  local f c
  echo "## pkgs"; pa_pkgs_now
  echo "## pkgs-config-left"; dpkg-query -W -f '${db:Status-Abbrev} ${Package}\n' 2>/dev/null | awk '$1 ~ /^r/{print $2}' | sort -u
  echo "## manual"; apt-mark showmanual 2>/dev/null | sort
  echo "## holds"; apt-mark showhold 2>/dev/null | sort
  echo "## users"; getent passwd | cut -d: -f1 | sort
  echo "## groups"; getent group | cut -d: -f1 | sort
  echo "## enabled"; systemctl list-unit-files --state=enabled --no-legend 2>/dev/null | awk '{print $1}' | sort
  # units that start and stop by themselves are left out
  echo "## running"; systemctl list-units --type=service --state=running --no-legend 2>/dev/null | awk '{print $1}' | grep -v -E '^(user@|session-|apt-daily|unattended-upgrades|packagekit|fwupd|man-db|e2scrub|logrotate|dpkg-db-backup|sysstat|cloud-init-hotplugd|systemd-(timedated|fsckd|hostnamed|localed|timesyncd-wait|tmpfiles-clean)|getty@|serial-getty@|polkit|udisks2)' | sort
  echo "## failed"; systemctl list-units --state=failed --no-legend 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i ~ /\./){print $i; break}}' | grep -v -E '^cloud-init-hotplugd\.' | sort   # the image's own hotplug hook fails on any new virtual network card (seen with Docker); a restart clears it
  echo "## listen"; ss -Hlntu 2>/dev/null | awk '{print $1, $5}' | sed -E 's/%[a-z0-9]+//' | grep -v -E ':68$|:546$' | sort -u
  echo "## ufw"; ufw status 2>/dev/null | sed -n '1p;/^--/,$p' | grep -v '^--' | sed 's/  */ /g' | sort
  echo "## packet-filter"
  for c in iptables ip6tables; do
    command -v "$c-save" >/dev/null || continue
    "$c-save" 2>/dev/null | grep -E '^(-A |:[^ ]+ - )' | sed -E "s/ \[[0-9]+:[0-9]+\]\$//; s/^/$c /"
  done
  echo "## links"; ip -o link 2>/dev/null | awk -F': ' '{print $2}' | sed 's/@.*//' | sort
  echo "## netns"; ip netns list 2>/dev/null | awk '{print $1}' | sort
  echo "## sysctl"; for f in net.ipv4.ip_forward net.ipv4.tcp_congestion_control net.core.default_qdisc vm.swappiness; do echo "$f=$(sysctl -n $f 2>/dev/null)"; done
  echo "## swap"; swapon --show --noheadings 2>/dev/null
  echo "## fstab"; sha256sum /etc/fstab | awk '{print $1}'
  echo "## aptconf"; (cd /etc/apt/apt.conf.d && sha256sum -- * 2>/dev/null)
  echo "## files"
  find /etc -maxdepth 1 2>/dev/null | grep -v -E -- '-$'
  find /etc/default /etc/systemd/system /etc/sysctl.d /etc/apt/sources.list.d /etc/apt/keyrings /usr/share/keyrings /etc/fail2ban/jail.d /etc/cron.d -maxdepth 1 2>/dev/null
  find /opt /usr/local/bin /usr/local/sbin /usr/local/lib /usr/local/etc /var/lib /var/www /home -maxdepth 1 2>/dev/null
  find /var/log -maxdepth 1 -type d 2>/dev/null
  find /root -maxdepth 1 2>/dev/null | grep -v -E '^/root/\.(bash_history|cache|lesshst|viminfo|phantom-apps|ssh|local|wget-hsts|selected_editor|sudo_as_admin_successful)$'
  find "$PA_ROOT" -maxdepth 1 2>/dev/null
  echo "## containers"; command -v docker >/dev/null && { docker ps -a --format '{{.Names}} {{.Image}}' 2>/dev/null; docker volume ls -q 2>/dev/null; docker images -q 2>/dev/null; } | sort
  return 0
}

# ---------- main dispatch ----------
pa_test_fail() { if [ "${PA_TEST_FAIL:-}" = "$1" ]; then pa_fail test_fail "test: failure forced at stage $1"; fi; }
pa_main() {
  pa_read_params
  pa_os
  PA_APP_VERSION=${PA_APP_VERSION:-}
  case "$PA_ACTION" in
    preflight|install|verify|uninstall|base)
      pa_lock
      # work files in a root-only folder on disk (not /tmp: other users, noexec, small RAM disks); with the lock
      # held nobody else uses it, so what a killed job left there is removed first
      mkdir -p "$PA_ROOT"; chmod 700 "$PA_ROOT"
      rm -rf "$PA_ROOT"/.tmp.*
      PA_TMP=$(mktemp -d "$PA_ROOT/.tmp.XXXXXXXX") ;;
  esac
  case "$PA_ACTION" in
    preflight)
      if [ -e "$PA_DIR/installed" ]; then pa_field state installed; else pa_size_check; app_preflight; pa_field state ready; fi ;;
    install)
      if [ -e "$PA_DIR/installed" ]; then
        say "$PA_APP is already installed by phantom-apps: checking it"
        if ! app_verify; then
          say "not healthy: restarting its services"
          PA_CHECKS=""
          app_repair || true
          app_verify || pa_fail unhealthy "$PA_APP is installed but does not work; run uninstall, then install"
          PA_CHANGED=true
        fi
        app_result
      else
        if [ -e "$PA_DIR/installing" ]; then
          say "Cleaning up an install of $PA_APP that did not finish"
          pa_rollback 0 >/dev/null 2>&1 || true
        fi
        pa_size_check
        app_preflight
        if app_kept_data; then PA_KEEP_DATA=1; say "Data from an earlier install of $PA_APP is on this server: it is used again"; fi
        PA_TRACKING=1
        mkdir -p "$PA_DIR"; chmod 700 "$PA_ROOT" "$PA_DIR"
        : >"$PA_DIR/installing"
        app_deps
        pa_test_fail deps
        pa_ufw_base
        pa_track_begin "$PA_DIR"
        PA_CHANGED=true
        app_install
        pa_track_end "$PA_DIR"
        echo "$PA_APP_VERSION" >"$PA_DIR/version"
        PA_CHECKS=""
        app_verify || pa_fail verify_failed "$PA_APP was installed but the check failed"
        pa_test_fail install
        date -u +%FT%TZ >"$PA_DIR/installed"
        rm -f "$PA_DIR/installing"
        PA_TRACKING=0
        if [ "$PA_KEEP_DATA" = 1 ]; then pa_field_raw data_kept true; fi
        app_result
      fi
      [ "${PA_MACHINE:-0}" = 1 ] || app_show ;;
    verify)
      [ -e "$PA_DIR/installed" ] || pa_fail not_installed "$PA_APP is not installed by phantom-apps"
      app_verify || pa_fail verify_failed "the check of $PA_APP failed"
      app_result ;;
    uninstall)
      if [ ! -d "$PA_DIR" ]; then
        if [ "${PA_PURGE_DATA:-0}" = 1 ] && app_kept_data; then
          PA_CHANGED=true
          app_purge_data
          say "the data $PA_APP had left on this server is removed"
        else
          say "$PA_APP is not installed by phantom-apps; nothing changed"
        fi
      else
        PA_CHANGED=true
        if [ -e "$PA_DIR/installing" ]; then pa_track_end "$PA_DIR"; fi
        app_uninstall
        pa_ufw_remove_app "$PA_APP"
        pa_pkgs_remove "$PA_DIR"
        app_after_purge
        pa_ids_remove "$PA_DIR"
        rm -rf "$PA_DIR"
        rmdir "$PA_ROOT" 2>/dev/null || true
        say "$PA_APP removed"
      fi ;;
    status)
      if [ -e "$PA_DIR/installed" ]; then pa_field state installed; pa_field installed_at "$(cat "$PA_DIR/installed")"; else pa_field state absent; fi ;;
    base)
      pa_ufw_base; pa_field state base_ready ;;
    snapshot)
      pa_field snapshot "$(pa_snapshot)" ;;
    *) pa_fail usage "usage: $0 [preflight|install|verify|uninstall|status]" ;;
  esac
}
# hooks an app may leave out
app_deps() { :; }
app_repair() { :; }
app_show() { :; }
app_after_purge() { :; }
# app_kept_data: true when data of this app (kept by an uninstall without PA_PURGE_DATA=1) is on the box
app_kept_data() { return 1; }
# app_purge_data: remove exactly that data
app_purge_data() { :; }

# ---------- app: xray-reality ----------
XRAY_VER=26.11.9
PA_APP_VERSION="Xray-core v$XRAY_VER"
declare -A XRAY_SHA=(
  [amd64]=b651f7e1d9966ee2c1b1ee1bf8b52c72771824d3065dce96bbc8bcc19ed95f82
  [arm64]=64ed6858982a7f5eb85d88b811089063bd4f17561f4c8f44e0f1dc8e6f6430be
)
declare -A XRAY_ZIP=([amd64]=Xray-linux-64.zip [arm64]=Xray-linux-arm64-v8a.zip)
BIN=/usr/local/bin/xray
CDIR=/usr/local/etc/xray
CONF=$CDIR/config.json
UNIT=/etc/systemd/system/xray.service
CLIENT=/root/xray-reality-client.txt

app_preflight() {
  SNI=${REALITY_SNI:-www.microsoft.com}; PORT=${XRAY_PORT:-443}
  [[ "$SNI" =~ ^([A-Za-z0-9-]+\.)+[A-Za-z]{2,}$ ]] || pa_fail bad_param "REALITY_SNI must be a host name"
  [[ "$PORT" =~ ^[0-9]{1,5}$ ]] && [ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || pa_fail bad_param "XRAY_PORT must be 1-65535"
  [ -z "${XRAY_HOST:-}" ] || pa_is_host "$XRAY_HOST" || pa_fail bad_param "XRAY_HOST must be an IPv4 address or host name"
  [ ! -e "$BIN" ] && [ ! -e "$UNIT" ] && [ ! -e "$CDIR" ] && [ ! -e /etc/systemd/system/xray.service.d ] || pa_fail conflict "Xray is already installed on this server"
  pa_port_free "$PORT" || pa_fail port_busy "TCP port $PORT is already in use"
  pa_public_ip >/dev/null
  # preflight changes nothing on the server: without openssl the camouflage site is checked during the install
  if command -v openssl >/dev/null; then xr_probe; fi
}

# the camouflage site must speak TLS 1.3 and HTTP/2, or REALITY does not work
xr_probe() {
  local probe
  probe=$(timeout 20 openssl s_client -connect "$SNI:443" -servername "$SNI" -tls1_3 -alpn h2 </dev/null 2>/dev/null || true)
  grep -q '^New, TLSv1.3' <<<"$probe" || pa_fail bad_param "$SNI did not answer with TLS 1.3; choose another REALITY_SNI"
  grep -q 'ALPN protocol: h2' <<<"$probe" || pa_fail bad_param "$SNI does not offer HTTP/2; choose another REALITY_SNI"
}

app_install() {
  local tmp uuid keys priv pub sid host out
  host=${XRAY_HOST:-$(pa_public_ip)}
  pa_apt_install "$PA_DIR" curl unzip openssl ca-certificates
  xr_probe
  tmp=$(pa_mktemp)
  say "Downloading Xray v$XRAY_VER (pinned, SHA-256 checked)"
  curl -fsSL -o "$tmp/x.zip" "https://github.com/XTLS/Xray-core/releases/download/v$XRAY_VER/${XRAY_ZIP[$PA_ARCH]}" || pa_fail download "could not download Xray"
  pa_sha256_ok "$tmp/x.zip" "${XRAY_SHA[$PA_ARCH]}" || { rm -rf "$tmp"; pa_fail checksum "SHA-256 of the Xray download is wrong; nothing installed"; }
  unzip -q -o "$tmp/x.zip" xray -d "$tmp"
  "$tmp/xray" version >/dev/null || { rm -rf "$tmp"; pa_fail install "the downloaded xray does not run here"; }
  install -m 755 -o root -g root "$tmp/xray" "$BIN"
  rm -rf "$tmp"
  uuid=$("$BIN" uuid)
  keys=$("$BIN" x25519)
  priv=$(sed -n 1p <<<"$keys" | awk -F': ' '{print $NF}' | tr -d '[:space:]')
  pub=$(sed -n 2p <<<"$keys" | awk -F': ' '{print $NF}' | tr -d '[:space:]')
  [[ "$uuid" =~ ^[0-9a-f-]{36}$ ]] || pa_fail install "unexpected output from 'xray uuid'"
  [[ "$priv" =~ ^[A-Za-z0-9_-]{43}$ && "$pub" =~ ^[A-Za-z0-9_-]{43}$ ]] || pa_fail install "unexpected output from 'xray x25519'"
  sid=$(openssl rand -hex 8)
  mkdir -p "$CDIR"; chmod 700 "$CDIR"
  cat >"$CDIR/config.new.json" <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [{
    "port": $PORT,
    "protocol": "vless",
    "settings": { "clients": [{ "id": "$uuid", "flow": "xtls-rprx-vision" }], "decryption": "none" },
    "streamSettings": {
      "network": "tcp",
      "security": "reality",
      "realitySettings": { "dest": "$SNI:443", "serverNames": ["$SNI"], "privateKey": "$priv", "shortIds": ["$sid"] }
    }
  }],
  "outbounds": [ { "protocol": "freedom", "tag": "direct" }, { "protocol": "blackhole", "tag": "block" } ],
  "routing": { "rules": [{
    "ip": ["0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12",
           "192.168.0.0/16", "::1/128", "fc00::/7", "fe80::/10"],
    "outboundTag": "block" }] }
}
EOF
  chmod 600 "$CDIR/config.new.json"
  out=$("$BIN" run -test -config "$CDIR/config.new.json" 2>&1) || { echo "$out" | tail -3 >&2; rm -f "$CDIR/config.new.json"; pa_fail config "Xray rejected the configuration"; }
  mv "$CDIR/config.new.json" "$CONF"
  cat >"$UNIT" <<'EOF'
[Unit]
Description=Xray VLESS REALITY server (phantom-apps)
After=network-online.target
Wants=network-online.target

[Service]
DynamicUser=yes
LoadCredential=config.json:/usr/local/etc/xray/config.json
ExecStart=/usr/local/bin/xray run -config %d/config.json
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
Restart=on-failure
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF
  chmod 644 "$UNIT"
  printf 'HOST=%s\nPORT=%s\nUUID=%s\nPUB=%s\nSID=%s\nSNI=%s\n' "$host" "$PORT" "$uuid" "$pub" "$sid" "$SNI" >"$PA_DIR/client.env"
  chmod 600 "$PA_DIR/client.env"
  xr_write_client
  systemctl daemon-reload
  systemctl enable --quiet --now xray || pa_fail start "Xray did not start (journalctl -u xray)"
  pa_ufw_allow "$PORT/tcp"
}

xr_load() { . "$PA_DIR/client.env"; }
xr_link() { local hl=$HOST; [[ "$HOST" == *:* ]] && hl="[$HOST]"; echo "vless://$UUID@$hl:$PORT?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$SNI&fp=chrome&pbk=$PUB&sid=$SID&type=tcp#xray-reality"; }
xr_write_client() {
  xr_load
  cat >"$CLIENT" <<EOF
Xray VLESS + REALITY client settings
  address:     $HOST
  port:        $PORT
  UUID:        $UUID
  flow:        xtls-rprx-vision
  transport:   tcp (called RAW in newer clients)
  security:    reality
  SNI:         $SNI
  fingerprint: chrome
  public key:  $PUB
  short id:    $SID

Link (import it in v2rayN, v2rayNG, Hiddify, Streisand or another VLESS REALITY client):
$(xr_link)
EOF
  chmod 600 "$CLIENT"
}

# real client path: a second xray on this box connects to the public address with the client settings
xr_client_test() {
  local t lp out pid pubip
  xr_load; pubip=$(pa_public_ip)
  t=$(pa_mktemp); lp=$((20000 + RANDOM % 20000))
  cat >"$t/c.json" <<EOF
{ "log": { "loglevel": "warning" },
  "inbounds": [{ "listen": "127.0.0.1", "port": $lp, "protocol": "socks", "settings": { "udp": false } }],
  "outbounds": [{ "protocol": "vless",
    "settings": { "vnext": [{ "address": "$pubip", "port": $PORT, "users": [{ "id": "$UUID", "flow": "xtls-rprx-vision", "encryption": "none" }] }] },
    "streamSettings": { "network": "tcp", "security": "reality",
      "realitySettings": { "serverName": "$SNI", "fingerprint": "chrome", "publicKey": "$PUB", "shortId": "$SID" } } }] }
EOF
  "$BIN" run -config "$t/c.json" >/dev/null 2>&1 9>&- &
  pid=$!
  pa_wait 10 bash -c "ss -Hltn '( sport = :$lp )' | grep -q ." || true
  out=$(curl -4 -s --max-time 20 --socks5-hostname "127.0.0.1:$lp" https://1.1.1.1/cdn-cgi/trace 2>/dev/null || true)
  kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
  rm -rf "$t"
  grep -qx "ip=$pubip" <<<"$out"
}

app_verify() {
  PA_VFAIL=0
  xr_load
  pa_v service_active systemctl is-active --quiet xray
  pa_v listening pa_wait 20 bash -c "ss -Hltn '( sport = :$PORT )' | grep -q ."
  pa_v firewall_port bash -c "ufw status | grep -qE '^$PORT/tcp +ALLOW'"
  pa_v client_traffic xr_client_test
  return $PA_VFAIL
}

app_repair() { systemctl restart xray; }

app_result() {
  xr_load
  pa_port "$PORT" tcp public
  pa_field link "$(xr_link)"
  pa_cred uuid "$UUID"; pa_cred public_key "$PUB"; pa_cred short_id "$SID"; pa_cred sni "$SNI"; pa_cred port "$PORT"; pa_cred address "$HOST"
}

app_show() { echo; cat "$CLIENT"; }

app_uninstall() {
  systemctl disable --now xray >/dev/null 2>&1 || true
  rm -f "$UNIT" "$BIN" "$CLIENT"
  rm -rf "$CDIR"
  systemctl daemon-reload
  return 0
}

pa_main "$@"
