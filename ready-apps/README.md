# Ready apps

The same tools as one-click apps on [PhantomVPS](https://phantomvps.com/ready-apps), published so you can read them and run them on any Ubuntu or Debian server.

| App | Script | Settings (environment variables) | Systems |
|---|---|---|---|
| Xray VLESS + REALITY | `xray-reality.sh` | `REALITY_SNI` `XRAY_HOST` `XRAY_PORT` | Ubuntu 24.04, Debian 12 |
| AmneziaWG VPN | `amneziawg.sh` | `AWG_PORT` `AWG_NET` `AWG_DNS` `AWG_ENDPOINT` `CLIENT_NAME` | Ubuntu 24.04 only |
| WireGuard VPN | `wireguard.sh` | `WG_PORT` `WG_NET` `WG_DNS` `WG_ENDPOINT` `CLIENT_NAME` | Ubuntu 24.04, Debian 12 |
| Docker Engine + Compose | `docker.sh` | none | Ubuntu 24.04, Debian 12 |
| Fail2ban SSH protection | `fail2ban.sh` | `BANTIME` `FINDTIME` `IGNORE_IPS` `MAXRETRY` | Ubuntu 24.04, Debian 12 |

## Quick start

```bash
curl -fsSLO https://raw.githubusercontent.com/phantomvps/server-install-scripts/main/ready-apps/docker.sh
less docker.sh                 # read it first
sudo bash docker.sh preflight  # checks only, changes nothing
sudo bash docker.sh            # install (= preflight + install + verify)
```

Actions: `preflight`, `install` (default), `verify`, `uninstall`, `status`. Settings go in the environment, for example `sudo REALITY_SNI=www.example.com bash xray-reality.sh`.

## How they behave

- Re-running `install` on a server where the app is already installed changes nothing.
- A failed install is rolled back. Data that was on the server before the install is never removed by a rollback.
- `uninstall` removes what the install added (packages, users, firewall rules, files). App data is kept unless you set `PA_PURGE_DATA=1`.
- If `ufw` is off, it is turned on with SSH and every port that already listens for the outside allowed first. A firewall that is already on is left as you set it. An app opens only its own ports.
- Secrets are created on the server, in files readable by root only. Settings can also be given as `KEY=VALUE` lines on stdin with `PA_PARAMS_STDIN=1`, so they never appear on a command line.
- The last line of the output is always one `PHANTOM_RESULT {...}` JSON line (ok or not, what changed, access details), for scripts that call these.
- No telemetry.

## Status

Tested on fresh Ubuntu 24.04 and Debian 12 servers (9 to 11 December 2026): install, verify, a second run, a reboot, uninstall and a clean server afterwards. For Xray, WireGuard and AmneziaWG a real client was connected using only the details the script printed. AmneziaWG needs kernel headers that Debian 12 does not offer, so it refuses to install there. Use a fresh server.

More: [ready apps](https://phantomvps.com/ready-apps), [Xray guide](https://phantomvps.com/blog/xray-reality-one-command-install), [AmneziaWG guide](https://phantomvps.com/blog/setup-amneziawg-on-a-vps).
