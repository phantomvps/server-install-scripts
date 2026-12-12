# Server install scripts

Short, readable scripts for a fresh Ubuntu 22.04/24.04 or Debian 12/13 server. Read before you run. No telemetry. MIT license.

## Quick start

```bash
curl -fsSLO https://raw.githubusercontent.com/phantomvps/server-install-scripts/main/docker.sh
less docker.sh        # read it first
sudo bash docker.sh
```

Every script in the table below works the same way. The guides on [phantomvps.com](https://phantomvps.com/blog?ref=github) explain each step.

## Scripts

| Script | What it does | Guide |
|---|---|---|
| `docker.sh` | Install Docker Engine and the Compose plugin on Ubuntu or Debian from Docker's own repository with one short, readable script. | [guide](https://phantomvps.com/blog/docker-one-command-install?ref=github) |
| `fail2ban.sh` | Block SSH password guessing on Ubuntu or Debian with Fail2ban, set up by one short script that does not touch your SSH settings. | [guide](https://phantomvps.com/blog/fail2ban-one-command-install?ref=github) |
| `tor-bridge.sh` | Run a Tor obfs4 bridge on a VPS with one short script. It helps people whose network blocks Tor. It is not an exit relay. | [guide](https://phantomvps.com/blog/tor-bridge-one-command-install?ref=github) |
| `auto-updates.sh` | Turn on unattended-upgrades on Ubuntu or Debian with one short, readable script. | [guide](https://phantomvps.com/blog/auto-security-updates-one-command?ref=github) |
| `swap.sh` | Create a swap file on Ubuntu or Debian safely with one short script. | [guide](https://phantomvps.com/blog/add-swap-one-command?ref=github) |
| `bbr.sh` | Turn on BBR congestion control on Ubuntu or Debian with one short script. | [guide](https://phantomvps.com/blog/enable-bbr-one-command?ref=github) |
| `uptime-kuma.sh` | Run Uptime Kuma monitoring in Docker, private by default, with one short script. | [guide](https://phantomvps.com/blog/uptime-kuma-one-command-install?ref=github) |
| `caddy-site.sh` | Serve a static site with automatic HTTPS using Caddy from its official repository. | [guide](https://phantomvps.com/blog/caddy-https-one-command?ref=github) |
| `harden.sh` | First-login hardening for Ubuntu or Debian: a sudo user, SSH keys only and a firewall, with checks that stop it locking you out. | [guide](https://phantomvps.com/blog/harden-a-new-vps-one-command?ref=github) |
| `vps-check.sh` | A read-only report of what your new server really has: CPU, memory, disks, network, open ports, SSH, firewall and updates. | [guide](https://phantomvps.com/blog/check-a-new-vps-one-command?ref=github) |
| `xray-reality.sh` | Install an Xray VLESS + REALITY server on Ubuntu or Debian with the official installer and get a ready client link, with one readable script. | [guide](https://phantomvps.com/blog/xray-reality-one-command-install?ref=github) |
| `shadowsocks.sh` | Install a Shadowsocks 2022 server (shadowsocks-rust) on Ubuntu or Debian with a checked download and get an ss:// link, with one readable script. | [guide](https://phantomvps.com/blog/shadowsocks-one-command-install?ref=github) |
| `unbound.sh` | Run your own validating DNS resolver with Unbound on Ubuntu or Debian, for the server itself or for your VPN clients, with one readable script. | [guide](https://phantomvps.com/blog/unbound-dns-one-command-install?ref=github) |
| `monero-node.sh` | Run your own Monero node (monerod) on Ubuntu or Debian as a hardened systemd service, with the download checked by GPG signature and SHA-256. | [guide](https://phantomvps.com/blog/monero-node-one-command-install?ref=github) |
| `restic-backup.sh` | Set up daily encrypted restic backups from Ubuntu or Debian to an SFTP server or S3-compatible storage, with a systemd timer, in one readable script. | [guide](https://phantomvps.com/blog/restic-backup-one-command?ref=github) |
| `vaultwarden.sh` | Host your own password vault for the Bitwarden apps: Vaultwarden behind Caddy with automatic HTTPS, in Docker, with one readable script. | [guide](https://phantomvps.com/blog/vaultwarden-one-command-install?ref=github) |

Separate repositories: [wireguard-install](https://github.com/phantomvps/wireguard-install), [xray-reality-install](https://github.com/phantomvps/xray-reality-install), [amneziawg-install](https://github.com/phantomvps/amneziawg-install).

## Ready apps

[`ready-apps/`](ready-apps) has the one-click app form of Xray REALITY, AmneziaWG, WireGuard, Docker and Fail2ban: install, verify, uninstall and status actions, rollback on failure and a machine-readable result line. See [ready apps](https://phantomvps.com/ready-apps?ref=github).

On 9 December 2026 every script here except harden.sh and vps-check.sh was tested on fresh Ubuntu 24.04 and Debian 12 servers: install, a check that it really works, a second run and a reboot. harden.sh and vps-check.sh are still beta. Report problems to support@phantomvps.com. Made by the PhantomVPS team; they work with any provider.

## Docs and mirrors

- Docs: [Ready apps docs](https://phantomvps.com/docs/ready-apps?ref=github)
- Primary repository: [GitHub](https://github.com/phantomvps/server-install-scripts). Read-only mirror: [GitLab](https://gitlab.com/phantomvps/server-install-scripts), synced daily. Please open issues and pull requests on GitHub.
