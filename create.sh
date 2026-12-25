#!/bin/bash

set -e

get_value() {
    local parameter=$1
    shift
    for arg in "$@"; do
        if [[ "$arg" == $parameter=* ]]; then
            echo "${arg#*=}"
            return 0
        elif [[ "$arg" == "$parameter" ]]; then
            echo ""
            return 0
        fi
    done
    return 1
}

get_parameter_value(){
    local parameter=$1
    local default_value=$2
    shift 2

    result=$(get_value "$parameter" "$@")

    if [ -z "$result" ]; then
        if [ -z "$default_value" ]; then
            echo "Error: Parameter '$parameter' is required." >&2
            exit 1
        else
            result=$default_value
        fi
    fi

    echo "${result}"
    return 0
}

# ----------------------------------------------------------------------------------------------------------------------
# Use Input Parameters. Otherwise, if not present, use default values
OPENWRT_VERSION=$(get_parameter_value "openWrtVersion" "24.10" "$@")
LXC_ID=$(get_parameter_value "lxcId" "10000" "$@")
HOSTNAME=$(get_parameter_value "hostname" "openwrt-${OPENWRT_VERSION}" "$@")
STORAGE=$(get_parameter_value "storage" "local-lvm" "$@")
OPENWRT_WAN_INTERFACE=$(get_parameter_value "wanInterface" "vmbr0" "$@")
OPENWRT_LAN_INTERFACE=$(get_parameter_value "lanInterface" "" "$@")
ARCH=$(get_parameter_value "arch" "amd64" "$@")
# ----------------------------------------------------------------------------------------------------------------------

if [[ "$ARCH" != "amd64" && "$ARCH" != "arm64" ]]; then
    echo "Error: Parameter 'arch' must be 'amd64' or 'arm64'." >&2
    exit 1
fi

# LXC
INSTALL_FOLDER="/tmp/homelab-toolchain/install/${HOSTNAME}"
CONFIG_FILE="/etc/pve/lxc/${LXC_ID}.conf"

# Download OpenWrt image from this repository
CONTAINER_FILE="rootfs.tar.xz"
OPENWRT_DOWNLOAD_LINK="https://raw.githubusercontent.com/homelab-toolchain/proxmox-openwrt/refs/heads/main/images/${OPENWRT_VERSION}/${ARCH}/${CONTAINER_FILE}"
rm -rf "$INSTALL_FOLDER" && mkdir -p "$INSTALL_FOLDER"
cd "$INSTALL_FOLDER" || exit 1
if ! wget -q --show-progress "$OPENWRT_DOWNLOAD_LINK"; then
    echo "Error: OpenWrt ${OPENWRT_VERSION}/${ARCH} not found in repository." >&2
    cd "$HOME" || exit 1
    rm -rf "$INSTALL_FOLDER"
    exit 1
fi

pct create "$LXC_ID" ./$CONTAINER_FILE --unprivileged 1 --ostype unmanaged --arch "$ARCH" --hostname "$HOSTNAME" --storage "$STORAGE"

echo "Wait until OpenWrt container has been created..."
sleep 30

sed -i '/net0:/d' "$CONFIG_FILE"
sed -i '/net1:/d' "$CONFIG_FILE"

pct set "$LXC_ID" -net0 name=nic0,bridge="$OPENWRT_WAN_INTERFACE",ip=dhcp,type=veth
pct set "$LXC_ID" -net1 name=nic1,bridge="$OPENWRT_LAN_INTERFACE",type=veth

# The image's default network config binds WAN to eth0. Point it to nic0 before the first boot.
pct mount "$LXC_ID"
sed -i 's/eth0/nic0/g' "/var/lib/lxc/${LXC_ID}/rootfs/etc/config/network"
pct unmount "$LXC_ID"

{
    echo "onboot: 1"
    echo "lxc.cgroup2.devices.allow: c 10:200 rwm"
    echo "lxc.mount.entry: /dev/net dev/net none bind,create=dir"
} >> "$CONFIG_FILE"

# Clean Up
cd "$HOME" || exit 1
rm -rf "$INSTALL_FOLDER"

# Start container
pct start "$LXC_ID"
echo "Wait until OpenWrt container has been started..."
sleep 30s

if pct exec "$LXC_ID" -- ping -c 1 -W 10 1.1.1.1 > /dev/null 2>&1; then
    # setup.sh hardcodes eth1 for the LAN device; rewrite it to nic1 on the fly
    pct exec "$LXC_ID" -- sh -c "wget -qO- https://raw.githubusercontent.com/homelab-toolchain/proxmox-openwrt/refs/heads/main/setup.sh | sed 's/eth1/nic1/g' | ash"
else
    echo "Check internet connection in container!"
    exit 1
fi

# Finish
echo "Done."