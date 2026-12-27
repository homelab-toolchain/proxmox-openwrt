#!/bin/ash
# shellcheck shell=dash

# -----------------------------------------------------------------------------------
# Check internet connection (pings the DNS server, parameter: dns=<ip>, default: 9.9.9.9)
# -----------------------------------------------------------------------------------
DNS="9.9.9.9"
for arg in "$@"; do
    case "$arg" in
        dns=*) DNS="${arg#dns=}" ;;
    esac
done

echo "Checking internet connection..."
if ! ping -c 1 -W 10 "$DNS" > /dev/null 2>&1; then
    echo "Check the internet connection and try again!"
    exit 1
fi
# -----------------------------------------------------------------------------------

# -----------------------------------------------------------------------------------
# Set DNS server (parameter: dns=<ip>, default: 9.9.9.9)
# -----------------------------------------------------------------------------------
CURRENT_DNS=$(uci -q get network.wan.dns)
CURRENT_PEERDNS=$(uci -q get network.wan.peerdns)

if [ "$CURRENT_DNS" = "$DNS" ] && [ "$CURRENT_PEERDNS" = "0" ]; then
    echo "DNS server is already set to $DNS. Skipping."
else
    echo "Setting DNS server to $DNS..."
    uci set network.wan.peerdns='0'
    uci -q delete network.wan.dns
    uci add_list network.wan.dns="$DNS"
    uci commit network
    /etc/init.d/network reload
    sleep 5
fi

if ! nslookup openwrt.org > /dev/null 2>&1; then
    echo "Warning: DNS lookup failed. Check the DNS server $DNS."
fi
# -----------------------------------------------------------------------------------

# -----------------------------------------------------------------------------------
# Set LAN IP address and netmask (parameters: lanIp=<ip>, default: 10.0.0.1; lanNetmask=<mask>, default: 255.255.255.0)
# -----------------------------------------------------------------------------------
LAN_IP="10.0.0.1"
LAN_NETMASK="255.255.255.0"
for arg in "$@"; do
    case "$arg" in
        lanIp=*) LAN_IP="${arg#lanIp=}" ;;
        lanNetmask=*) LAN_NETMASK="${arg#lanNetmask=}" ;;
    esac
done
# -----------------------------------------------------------------------------------

# -----------------------------------------------------------------------------------
# Install first packages
# -----------------------------------------------------------------------------------
if command -v apk > /dev/null 2>&1; then
    apk update && apk add nano curl ca-certificates
else
    opkg update && opkg install nano curl ca-certificates
fi
# -----------------------------------------------------------------------------------

# -----------------------------------------------------------------------------------
# Extend firewall rules
# -----------------------------------------------------------------------------------
uci add firewall rule
uci set firewall.@rule[-1].src='wan'
uci set firewall.@rule[-1].dest_port='80'
uci set firewall.@rule[-1].proto='tcp'
uci set firewall.@rule[-1].target='ACCEPT'
uci set firewall.@rule[-1].name='Enable Web Access'

uci add firewall rule
uci set firewall.@rule[-1].src='wan'
uci set firewall.@rule[-1].dest_port='22'
uci set firewall.@rule[-1].proto='tcp'
uci set firewall.@rule[-1].target='ACCEPT'
uci set firewall.@rule[-1].name='Enable SSH'

uci add firewall rule
uci set firewall.@rule[-1].src='wan'
uci set firewall.@rule[-1].dest='lan'
uci set firewall.@rule[-1].target='ACCEPT'
uci set firewall.@rule[-1].name='Allow parent network access to local devices'

uci commit firewall
/etc/init.d/firewall restart
# -----------------------------------------------------------------------------------

# -----------------------------------------------------------------------------------
# Migrate network: Replace "ifname" with "device"
# -----------------------------------------------------------------------------------
sed -i 's/ifname/device/g' /etc/config/network
/etc/init.d/network restart
# -----------------------------------------------------------------------------------

# -----------------------------------------------------------------------------------
# Enable LAN interface
# -----------------------------------------------------------------------------------
uci set network.lan=interface
uci set network.lan.proto='static'
uci set network.lan.device='eth0'
uci set network.lan.ipaddr="$LAN_IP"
uci set network.lan.netmask="$LAN_NETMASK"
uci set network.lan.delegate='0'
uci commit network
/etc/init.d/network restart
# -----------------------------------------------------------------------------------

# -----------------------------------------------------------------------------------
# Disable IPv6
# -----------------------------------------------------------------------------------
uci set 'network.lan.ipv6=0'
uci set 'network.wan.ipv6=0'
uci set 'network.loopback.ipv6=0'
uci set 'dhcp.lan.dhcpv6=disabled'
/etc/init.d/odhcpd disable
uci commit
uci -q delete dhcp.lan.dhcpv6
uci -q delete dhcp.lan.ra
uci commit dhcp
/etc/init.d/odhcpd restart
uci set network.lan.delegate="0"
uci commit network
/etc/init.d/network restart
/etc/init.d/odhcpd disable
/etc/init.d/odhcpd stop
uci delete network.wan6
uci delete network.globals
uci commit network
/etc/init.d/network restart
# -----------------------------------------------------------------------------------

# -----------------------------------------------------------------------------------
# Reboot the system
# -----------------------------------------------------------------------------------
echo "Rebooting the system..."
reboot -n
# -----------------------------------------------------------------------------------