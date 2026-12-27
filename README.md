<h1 align="center">Proxmox OpenWrt</h1>
<h3 align="center">Automated OpenWrt LXC deployment for Proxmox VE</h3>
<p align="center">Tested with Proxmox VE 9.3.1 and OpenWrt 25.12.7</p>
<p align="center">
<a href="#">
<img src="https://img.shields.io/github/last-commit/homelab-toolchain/proxmox-openwrt/main?style=for-the-badge&label=last%20update&display_timestamp=committer"/>
</a>
</p>

---

## Overview

This project contains two companion scripts that provision a ready-to-use OpenWrt appliance on a Proxmox VE host:

- `create.sh` creates an OpenWrt LXC container, downloads the requested release from the `images/` folder of this repository (kept up to date weekly from [images.linuxcontainers.org](https://images.linuxcontainers.org/)), attaches the WAN/LAN bridges, and injects the LXC configuration required for networking.
- `setup.sh` is executed inside the container to install base packages, open management access from the WAN side, harden IPv4, disable IPv6, and reboot the router once all changes are applied.

Run the scripts directly from GitHub and you will have a clean OpenWrt instance a few moments later—no web clicks or manual configuration required.

## Features

- Targets any OpenWrt release available under `images/` in this repository (defaults to `25.12`), for `amd64` or `arm64`. Images are always fetched from the `main` branch.
- Creates a Proxmox LXC with predictable naming, storage placement, and ID ranges that can be overridden via parameters.
- Configures dual veth interfaces so you can map independent WAN/LAN bridges such as `vmbr0` and `vmbr1`.
- Opens HTTP/SSH management ports on the WAN zone and copies firewall rules that let your upstream network reach devices on the LAN.
- Migrates the OpenWrt network config to the modern `device` syntax, pins the LAN interface to `eth0`, and sets the LAN address (default 10.0.0.1 with netmask 255.255.255.0, configurable via `lanIp` and `lanNetmask`).
- Disables IPv6 support (including odhcpd) to keep deployments predictable in dual-stack environments.

## Requirements

1. Proxmox VE host with shell access as `root` and the `pct` command available.
2. Internet access from the Proxmox host (scripts download container images and packages).
3. At least two configured Linux bridges (e.g., `vmbr0` for WAN and `vmbr1` for LAN).
4. Available storage on the chosen Proxmox datastore (default `local-lvm`).
5. Optional but recommended: create dedicated LXC ID ranges so they do not collide with existing guests.

## Quick Start

```bash
wget -qO- https://raw.githubusercontent.com/homelab-toolchain/proxmox-openwrt/refs/heads/main/create.sh \
| bash -s lxcId=1000 lanInterface=vmbr1
```

### Non-Interactive Mode

Without the `interactive` flag, the script takes every value from the parameters (or their defaults) and runs straight through without asking anything. Only `lanInterface` is required. Example with all parameters:

```bash
wget -qO- https://raw.githubusercontent.com/homelab-toolchain/proxmox-openwrt/refs/heads/main/create.sh \
| bash -s openWrtVersion=25.12 \
        arch=amd64 \
        lxcId=1000 \
        hostname=openwrt-25.12 \
        storage=local-lvm \
        wanInterface=vmbr0 \
        lanInterface=vmbr1 \
        dns=9.9.9.9 \
        lanIp=10.0.0.1 \
        lanNetmask=255.255.255.0
```

### Interactive Mode

Add the `interactive` flag to fill in the values through a form instead of typing every parameter. The script asks for each value in turn, shows a summary, and only creates the container after you confirm.

```bash
wget -qO- https://raw.githubusercontent.com/homelab-toolchain/proxmox-openwrt/refs/heads/main/create.sh \
| bash -s interactive
```

- Parameters passed together with `interactive` (for example `interactive lanInterface=vmbr1`) are used as the preselected defaults.
- The form uses `whiptail`, which is preinstalled on Proxmox VE. It reads from the terminal, so it also works when the script is piped into `bash`.
- Bridges and storages are offered as lists taken from the host. Input is validated (free LXC ID, valid IPv4 addresses, contiguous netmask, different LAN and WAN bridges).
- Cancelling at any point exits without changing anything.

Example with all parameters, used as the preselected form values:

```bash
wget -qO- https://raw.githubusercontent.com/homelab-toolchain/proxmox-openwrt/refs/heads/main/create.sh \
| bash -s interactive \
        openWrtVersion=25.12 \
        arch=amd64 \
        lxcId=1000 \
        hostname=openwrt-25.12 \
        storage=local-lvm \
        wanInterface=vmbr0 \
        lanInterface=vmbr1 \
        dns=9.9.9.9 \
        lanIp=10.0.0.1 \
        lanNetmask=255.255.255.0
```

### Argument Reference

| Parameter       | Default              | Required | Description |
|-----------------|----------------------|----------|-------------|
| `openWrtVersion`| `25.12`              | No       | OpenWrt release to use. Must exist under `images/` in this repository. |
| `arch`          | `amd64`              | No       | Container architecture: `amd64` or `arm64`. |
| `lxcId`         | `10000`              | No       | Proxmox LXC numeric ID. Must be unique on the host. |
| `hostname`      | `openwrt-25.12`      | No       | Hostname assigned to the new container. |
| `storage`       | `local-lvm`          | No       | Proxmox storage backend used for the container root disk. |
| `wanInterface`  | `vmbr0`              | No       | Bridge mapped to `eth1` inside the container (WAN). |
| `lanInterface`  | _(none)_             | Yes      | Bridge mapped to `eth0` inside the container (LAN). |
| `dns`           | `9.9.9.9`            | No       | DNS server configured on the WAN interface of the router. |
| `lanIp`         | `10.0.0.1`           | No       | Static IP address of the router on the LAN interface. |
| `lanNetmask`    | `255.255.255.0`      | No       | Netmask of the LAN interface (dotted notation, for example `255.255.255.0`). |
| `interactive`   | _(off)_              | No       | Flag without value. Shows a form to fill in the values instead of passing them as parameters. |

All parameters can be chained after `bash -s` as `key=value` pairs in any order.

### Interface naming

OpenWrt conventionally treats the first network device (`eth0`) as the LAN port and the second one (`eth1`) as the WAN port. This project follows that convention, so the container NICs are mapped as follows:

| Container NIC | OpenWrt role | Proxmox bridge parameter |
|---------------|--------------|--------------------------|
| `eth0`        | LAN          | `lanInterface`           |
| `eth1`        | WAN          | `wanInterface`           |

Keep this in mind when you inspect or change `/etc/config/network` inside the container.

## What the Scripts Configure

Once the container is running, `setup.sh` completes the following tasks automatically:

1. **Connectivity check** – Ensures the container can reach the internet before proceeding.
2. **DNS server** – Sets the DNS server (default `9.9.9.9`, configurable via `dns`) on the WAN interface using `uci` and ignores DHCP-provided DNS. `create.sh` applies the same setting before downloading `setup.sh`, so the container can resolve the download host.
3. **Base packages** – Installs `nano`, `curl`, and `ca-certificates` so the image is ready for troubleshooting and HTTPS requests. Uses `apk` on OpenWrt 25.12 and later, `opkg` on older releases.
4. **Firewall rules** – Adds explicit WAN rules for HTTP (80) and SSH (22) and a rule that allows traffic from the upstream (WAN) network back into the LAN zone.
5. **Network migration** – Replaces legacy `ifname` syntax with `device` entries in `/etc/config/network`.
6. **LAN definition** – Configures the LAN interface (`eth0`) as a static LAN interface on `<lanIp>` with `<lanNetmask>` (default `10.0.0.1` / `255.255.255.0`) with IPv6 delegation disabled.
7. **IPv6 shutdown** – Disables IPv6 on `lan`, `wan`, and `loopback`, removes `network.globals`, stops and disables `odhcpd`, and deletes the default `wan6` interface.
8. **Final reboot** – Reboots the container so all kernel/network changes are active.

These opinionated defaults keep the deployment deterministic. Adjust the scripts if you require IPv6, alternate addressing, or different firewall behavior.

## Post-Install Checklist

- **Set an admin password**: OpenWrt ships without one. Log in via SSH or LuCI on the `lanIp` address (default `10.0.0.1`) and create a secure password immediately.
- **Double-check bridge wiring**: Confirm that `vmbr0` (WAN) and `vmbr1` (LAN) connect to the networks you expect in Proxmox.
- **Optional updates**: Uncomment the upgrade block in `setup.sh` if you want the script to update all packages automatically after provisioning.

## Troubleshooting Tips

- Container cannot reach the internet: verify the WAN bridge has upstream connectivity and that the Proxmox host can resolve DNS.
- No access to the `lanIp` address (default `10.0.0.1`): ensure your LAN bridge is attached to the correct physical or virtual network and that your workstation is on the same segment.

---

**Reminder:** Always finish by defining an admin password. Without it, OpenWrt will continue to allow passwordless root access over SSH and LuCI.
