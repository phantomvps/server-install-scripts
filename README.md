# Server install scripts (beta)

Short, readable scripts for a fresh Ubuntu 22.04/24.04 or Debian 12/13 server. Read before you run. No telemetry.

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

WireGuard: https://github.com/phantomvps/wireguard-install

These are new and still being tested. Report problems to support@phantomvps.com. Made by the PhantomVPS team; they work with any provider.
