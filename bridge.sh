#!/usr/bin/env bash

set -e

# Must be root
[ $EUID -ne 0 ] && echo "Please run as root" >&2 && exit 1

##########################################################
# User configuration
##########################################################
COUNTRY=US  # Wi-Fi country code (ISO 3166-1 alpha-2)

##########################################################
# Install dependencies
##########################################################
apt update
apt install -y parprouted dhcp-helper dos2unix

##########################################################
# Stop & enable required services
##########################################################
systemctl stop dhcp-helper || true
systemctl enable dhcp-helper

##########################################################
# Enable IPv4 forwarding
##########################################################
echo "net.ipv4.ip_forward = 1" > /etc/sysctl.d/99-ip-forward.conf

##########################################################
# Disable dhcpcd control of eth0
##########################################################
grep '^denyinterfaces eth0$' /etc/dhcpcd.conf || echo "denyinterfaces eth0" >> /etc/dhcpcd.conf

##########################################################
# Configure dhcp-helper
##########################################################
cat > /etc/default/dhcp-helper <<EOF
DHCPHELPER_OPTS="-b wlan0"
EOF

##########################################################
# Extract existing Wi-Fi credentials
##########################################################
WPA_CONF=/etc/wpa_supplicant/wpa_supplicant-wlan0.conf

if [ ! -f "$WPA_CONF" ]; then
    echo "Error: $WPA_CONF not found. Connect to Wi-Fi first."
    exit 1
fi

SSID=$(grep -m1 'ssid=' "$WPA_CONF" | cut -d'"' -f2)
PSK=$(grep -m1 'psk=' "$WPA_CONF" | cut -d= -f2)

if [ -z "$SSID" ] || [ -z "$PSK" ]; then
    echo "Error: Could not read Wi-Fi credentials"
    exit 1
fi

##########################################################
# Rewrite wpa_supplicant cleanly
##########################################################
cat <<EOF > /etc/wpa_supplicant/wpa_supplicant.conf
ctrl_interface=DIR=/var/run/wpa_supplicant GROUP=netdev
update_config=1
country=${COUNTRY}

network={
  ssid="${SSID}"
  psk=${PSK}
}
EOF

##########################################################
# Enable Avahi reflector if present
##########################################################
if [ -f /etc/avahi/avahi-daemon.conf ]; then
    sed -i 's/#enable-reflector=no/enable-reflector=yes/' /etc/avahi/avahi-daemon.conf
fi

##########################################################
# Create parprouted systemd service
##########################################################
cat <<'EOF' >/etc/systemd/system/parprouted.service
[Unit]
Description=Proxy ARP bridge service
After=network-online.target
Wants=network-online.target

[Service]
Type=forking
Restart=on-failure
RestartSec=5

# Flush eth0 first to avoid duplicate IPs
ExecStartPre=/bin/bash -c 'ip addr flush dev eth0 || true'

# Grab first IPv4 from wlan0 and add to eth0
ExecStartPre=/bin/bash -c 'IP=$(ip -4 -o addr show wlan0 | awk "{print \$4}" | cut -d/ -f1 | head -n1); [ -n "$IP" ] && ip addr add $IP/32 dev eth0'

ExecStartPre=/sbin/ip link set eth0 up
ExecStartPre=/sbin/ip link set wlan0 promisc on
ExecStart=/usr/sbin/parprouted eth0 wlan0

ExecStopPost=/sbin/ip link set wlan0 promisc off
ExecStopPost=/sbin/ip link set eth0 down

[Install]
WantedBy=multi-user.target
EOF

##########################################################
# Reload systemd and enable the bridge service
##########################################################
systemctl daemon-reload
systemctl enable parprouted

echo "Bridge setup complete. Rebooting to apply..."
reboot
