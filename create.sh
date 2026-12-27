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
# Validation helpers
valid_ipv4() {
    local octet='(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])'
    [[ "$1" =~ ^${octet}\.${octet}\.${octet}\.${octet}$ ]]
}

ip_to_int() {
    local a b c d
    IFS=. read -r a b c d <<< "$1"
    echo $(( (a << 24) | (b << 16) | (c << 8) | d ))
}

valid_netmask() {
    valid_ipv4 "$1" || return 1
    local mask inverted
    mask=$(ip_to_int "$1")
    inverted=$(( ~mask & 0xFFFFFFFF ))
    # Contiguous mask, at least 2 host bits (/30 or larger network)
    (( (inverted & (inverted + 1)) == 0 && inverted >= 3 && inverted != 0xFFFFFFFF ))
}

valid_lan_host() {
    local ip mask inverted host
    ip=$(ip_to_int "$1")
    mask=$(ip_to_int "$2")
    inverted=$(( ~mask & 0xFFFFFFFF ))
    host=$(( ip & inverted ))
    (( host != 0 && host != inverted ))
}

valid_lxc_id() {
    [[ "$1" =~ ^[0-9]+$ ]] && (( $1 >= 100 )) \
        && [ ! -e "/etc/pve/lxc/$1.conf" ] && [ ! -e "/etc/pve/qemu-server/$1.conf" ]
}

valid_hostname() {
    [[ "$1" =~ ^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?$ ]]
}

valid_not_empty() {
    [ -n "$1" ]
}

# ----------------------------------------------------------------------------------------------------------------------
# Interactive form (whiptail)
FORM_TITLE="OpenWrt LXC setup"

# whiptail draws on /dev/tty and returns its result via fd 3, so it also works when the script is piped into bash
wt() {
    whiptail "$@" 3>&1 1>/dev/tty 2>&3 </dev/tty
}

cancel_form() {
    echo "Cancelled. Nothing has been changed."
    exit 0
}

# ask_input <variable> <prompt> <default> <validator> <error hint>
ask_input() {
    local var=$1 prompt=$2 default=$3 validator=$4 hint=$5 value
    while true; do
        value=$(wt --title "$FORM_TITLE" --inputbox "$prompt" 10 70 "$default") || cancel_form
        if "$validator" "$value"; then
            printf -v "$var" '%s' "$value"
            return 0
        fi
        wt --title "Invalid value" --msgbox "'$value' is not valid.\n\n$hint" 10 70 || true
        default=$value
    done
}

# ask_menu <variable> <prompt> <default> <tag> <description> [<tag> <description> ...]
ask_menu() {
    local var=$1 prompt=$2 default=$3 value
    shift 3
    local options=()
    if [ -n "$default" ]; then
        options=(--default-item "$default")
    fi
    value=$(wt --title "$FORM_TITLE" "${options[@]}" --menu "$prompt" 18 70 8 "$@") || cancel_form
    printf -v "$var" '%s' "$value"
}

# ask_bridge <variable> <prompt> <default>
ask_bridge() {
    local var=$1 prompt=$2 default=$3 bridge
    local items=()
    for path in /sys/class/net/*; do
        bridge=${path##*/}
        if [ -d "$path/bridge" ]; then
            items+=("$bridge" "Linux bridge")
        fi
    done
    if [ ${#items[@]} -gt 0 ]; then
        ask_menu "$var" "$prompt" "$default" "${items[@]}"
    else
        ask_input "$var" "$prompt" "$default" valid_not_empty "The value must not be empty."
    fi
}

run_interactive_form() {
    if ! command -v whiptail > /dev/null 2>&1; then
        echo "Error: 'whiptail' is required for interactive mode. Install it with: apt install whiptail" >&2
        exit 1
    fi
    if ! ( : < /dev/tty ) 2>/dev/null; then
        echo "Error: Interactive mode needs a terminal." >&2
        exit 1
    fi

    local suggested_id
    if [ -z "$(get_value "lxcId" "$@" || true)" ]; then
        suggested_id=$(pvesh get /cluster/nextid 2>/dev/null || true)
        [ -n "$suggested_id" ] && LXC_ID=$suggested_id
    fi

    ask_menu OPENWRT_VERSION "OpenWrt version:" "$OPENWRT_VERSION" \
        "23.05" "OpenWrt 23.05" "24.10" "OpenWrt 24.10" "25.12" "OpenWrt 25.12"
    ask_menu ARCH "Container architecture:" "$ARCH" "amd64" "x86-64" "arm64" "ARM 64-bit"

    ask_input LXC_ID "LXC ID (must be unused):" "$LXC_ID" valid_lxc_id \
        "Use a number >= 100 that is not used by another container or VM."

    if [ "$HOSTNAME_GIVEN" != "1" ]; then
        HOSTNAME="openwrt-${OPENWRT_VERSION}"
    fi
    ask_input HOSTNAME "Hostname:" "$HOSTNAME" valid_hostname \
        "Use letters, digits, dots and hyphens only."

    local storages=() storage_name
    while read -r storage_name; do
        [ -n "$storage_name" ] && storages+=("$storage_name" "Storage")
    done < <(pvesm status --content rootdir 2>/dev/null | awk 'NR>1 {print $1}')
    if [ ${#storages[@]} -gt 0 ]; then
        ask_menu STORAGE "Storage for the container root disk:" "$STORAGE" "${storages[@]}"
    else
        ask_input STORAGE "Storage for the container root disk:" "$STORAGE" valid_not_empty \
            "The value must not be empty."
    fi

    while true; do
        ask_bridge OPENWRT_LAN_INTERFACE "LAN bridge (eth0 in the container):" "$OPENWRT_LAN_INTERFACE"
        ask_bridge OPENWRT_WAN_INTERFACE "WAN bridge (eth1 in the container):" "$OPENWRT_WAN_INTERFACE"
        [ "$OPENWRT_LAN_INTERFACE" != "$OPENWRT_WAN_INTERFACE" ] && break
        wt --title "Invalid value" --msgbox "LAN and WAN must use different bridges." 8 60 || true
    done

    ask_input LAN_NETMASK "LAN netmask:" "$LAN_NETMASK" valid_netmask \
        "Use a contiguous dotted netmask, for example 255.255.255.0."
    while true; do
        ask_input LAN_IP "LAN IP address of the router:" "$LAN_IP" valid_ipv4 \
            "Use an IPv4 address, for example 10.0.0.1."
        valid_lan_host "$LAN_IP" "$LAN_NETMASK" && break
        wt --title "Invalid value" --msgbox "The address must not be the network or broadcast address for netmask $LAN_NETMASK." 9 70 || true
    done
    ask_input DNS "DNS server:" "$DNS" valid_ipv4 "Use an IPv4 address, for example 9.9.9.9."

    local summary
    summary="OpenWrt version : $OPENWRT_VERSION
Architecture    : $ARCH
LXC ID          : $LXC_ID
Hostname        : $HOSTNAME
Storage         : $STORAGE
LAN (eth0)      : $OPENWRT_LAN_INTERFACE
WAN (eth1)      : $OPENWRT_WAN_INTERFACE
LAN IP          : $LAN_IP
LAN netmask     : $LAN_NETMASK
DNS             : $DNS

Create the container with these values?"
    wt --title "$FORM_TITLE" --yesno "$summary" 22 70 || cancel_form
}

# ----------------------------------------------------------------------------------------------------------------------
# Use Input Parameters. Otherwise, if not present, use default values
INTERACTIVE=0
for arg in "$@"; do
    if [[ "$arg" == "interactive" || "$arg" == "-i" ]]; then
        INTERACTIVE=1
    fi
done

OPENWRT_VERSION=$(get_parameter_value "openWrtVersion" "25.12" "$@")
LXC_ID=$(get_parameter_value "lxcId" "10000" "$@")
HOSTNAME_GIVEN=0
if get_value "hostname" "$@" > /dev/null; then
    HOSTNAME_GIVEN=1
fi
HOSTNAME=$(get_parameter_value "hostname" "openwrt-${OPENWRT_VERSION}" "$@")
STORAGE=$(get_parameter_value "storage" "local-lvm" "$@")
OPENWRT_WAN_INTERFACE=$(get_parameter_value "wanInterface" "vmbr0" "$@")
if [ "$INTERACTIVE" = "1" ]; then
    OPENWRT_LAN_INTERFACE=$(get_value "lanInterface" "$@" || true)
else
    OPENWRT_LAN_INTERFACE=$(get_parameter_value "lanInterface" "" "$@")
fi
ARCH=$(get_parameter_value "arch" "amd64" "$@")
DNS=$(get_parameter_value "dns" "9.9.9.9" "$@")
LAN_IP=$(get_parameter_value "lanIp" "10.0.0.1" "$@")
LAN_NETMASK=$(get_parameter_value "lanNetmask" "255.255.255.0" "$@")

if [ "$INTERACTIVE" = "1" ]; then
    run_interactive_form "$@"
fi
# ----------------------------------------------------------------------------------------------------------------------

if [[ "$ARCH" != "amd64" && "$ARCH" != "arm64" ]]; then
    echo "Error: Parameter 'arch' must be 'amd64' or 'arm64'." >&2
    exit 1
fi
if ! valid_ipv4 "$DNS"; then
    echo "Error: Parameter 'dns' must be a valid IPv4 address." >&2
    exit 1
fi
if ! valid_ipv4 "$LAN_IP"; then
    echo "Error: Parameter 'lanIp' must be a valid IPv4 address." >&2
    exit 1
fi
if ! valid_netmask "$LAN_NETMASK"; then
    echo "Error: Parameter 'lanNetmask' must be a contiguous dotted netmask, for example 255.255.255.0." >&2
    exit 1
fi
if ! valid_lan_host "$LAN_IP" "$LAN_NETMASK"; then
    echo "Error: Parameter 'lanIp' must not be the network or broadcast address for netmask $LAN_NETMASK." >&2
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

pct set "$LXC_ID" -net0 name=eth0,bridge="$OPENWRT_LAN_INTERFACE",type=veth
pct set "$LXC_ID" -net1 name=eth1,bridge="$OPENWRT_WAN_INTERFACE",ip=dhcp,type=veth

# The image's default network config binds WAN to eth0. Point it to eth1 before the first boot.
pct mount "$LXC_ID"
sed -i 's/eth0/eth1/g' "/var/lib/lxc/${LXC_ID}/rootfs/etc/config/network"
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

if pct exec "$LXC_ID" -- ping -c 1 -W 10 "$DNS" > /dev/null 2>&1; then
    # Set the DNS server first, otherwise the container cannot resolve the download host
    echo "Setting DNS server to $DNS..."
    pct exec "$LXC_ID" -- sh -c "uci set network.wan.peerdns='0'; uci -q delete network.wan.dns; uci add_list network.wan.dns='$DNS'; uci commit network; /etc/init.d/network reload"
    sleep 5

    if ! pct exec "$LXC_ID" -- sh -c "wget -qO /tmp/setup.sh https://raw.githubusercontent.com/homelab-toolchain/proxmox-openwrt/refs/heads/main/setup.sh && ash /tmp/setup.sh dns=$DNS lanIp=$LAN_IP lanNetmask=$LAN_NETMASK"; then
        echo "Error: setup.sh could not be downloaded or failed!"
        exit 1
    fi
else
    echo "Check internet connection in container!"
    exit 1
fi

# Finish
OPENWRT_IP=""
for _ in $(seq 1 20); do
    OPENWRT_IP=$(pct exec "$LXC_ID" -- sh -c "ifstatus wan | jsonfilter -e '@[\"ipv4-address\"][0].address'" 2>/dev/null || true)
    [ -n "$OPENWRT_IP" ] && break
    sleep 3
done

if [ -n "$OPENWRT_IP" ]; then
    echo "You can open GUI in your browser with http://${OPENWRT_IP} without password."
else
    echo "Could not determine the OpenWrt IP address. Check the container console or your DHCP leases."
fi
echo "Done."