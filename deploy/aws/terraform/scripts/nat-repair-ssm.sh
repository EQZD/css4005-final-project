#!/bin/bash
set -Eeuo pipefail

if [[ "$(id -u)" -ne 0 ]]; then
  echo 'Run this repair script as root through AWS-RunShellScript.' >&2
  exit 1
fi

exec > >(tee -a /var/log/nat-repair-ssm.log | logger -t nat-repair-ssm -s 2>/dev/null) 2>&1

# Install only missing commands. The native nat-setup.service rebuilds the
# managed chains at boot, so iptables-services and Nginx are not needed here.
DNF_OPTIONS=(--setopt=install_weak_deps=False --setopt=keepcache=False --setopt=max_parallel_downloads=1)
if ! command -v ip >/dev/null 2>&1; then
  dnf "${DNF_OPTIONS[@]}" install -y iproute
fi
if ! command -v iptables >/dev/null 2>&1; then
  dnf "${DNF_OPTIONS[@]}" install -y iptables-nft
fi
command -v ip >/dev/null
command -v iptables >/dev/null

cat >/etc/sysctl.d/99-nat.conf <<'SYSCTL'
net.ipv4.ip_forward = 1
SYSCTL
echo 1 >/proc/sys/net/ipv4/ip_forward

install -d -m 0755 /usr/local/sbin
cat >/usr/local/sbin/nat-setup <<'NAT_SETUP'
#!/bin/bash
set -Eeuo pipefail

APP_CIDR_A='10.126.11.0/24'
APP_CIDR_B='10.126.12.0/24'
DB_CIDR_A='10.126.21.0/24'
DB_CIDR_B='10.126.22.0/24'
IPTABLES="$(command -v iptables)"

# RTF_UP and RTF_GATEWAY must both be set. The low hex nibble is 3 for the
# common route flags 0003; 7/B/F also include both bits plus other flags.
IFACE="$(awk 'NR > 1 && $2 == "00000000" && $3 != "00000000" && tolower(substr($4, length($4), 1)) ~ /^[37bf]$/ { print $1; exit }' /proc/net/route)"
test -n "$IFACE" || { echo 'No default gateway route found in /proc/net/route' >&2; exit 1; }
ip link show dev "$IFACE" >/dev/null
echo 1 >/proc/sys/net/ipv4/ip_forward

# Only these project-owned chains are flushed; all other firewall chains stay intact.
"$IPTABLES" -t nat -N CSS4005_POSTROUTING 2>/dev/null || true
"$IPTABLES" -t nat -F CSS4005_POSTROUTING
"$IPTABLES" -N CSS4005_FORWARD 2>/dev/null || true
"$IPTABLES" -F CSS4005_FORWARD

for subnet_cidr in "$APP_CIDR_A" "$APP_CIDR_B" "$DB_CIDR_A" "$DB_CIDR_B"; do
  "$IPTABLES" -t nat -A CSS4005_POSTROUTING -s "$subnet_cidr" -o "$IFACE" -j MASQUERADE
  "$IPTABLES" -A CSS4005_FORWARD -i "$IFACE" -o "$IFACE" -s "$subnet_cidr" \
    -m conntrack --ctstate NEW,ESTABLISHED,RELATED -j ACCEPT
  "$IPTABLES" -A CSS4005_FORWARD -i "$IFACE" -o "$IFACE" -d "$subnet_cidr" \
    -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
done

"$IPTABLES" -t nat -C POSTROUTING -j CSS4005_POSTROUTING 2>/dev/null || \
  "$IPTABLES" -t nat -I POSTROUTING 1 -j CSS4005_POSTROUTING
"$IPTABLES" -C FORWARD -j CSS4005_FORWARD 2>/dev/null || \
  "$IPTABLES" -I FORWARD 1 -j CSS4005_FORWARD
NAT_SETUP
chmod 0750 /usr/local/sbin/nat-setup

cat >/etc/systemd/system/nat-setup.service <<'UNIT'
[Unit]
Description=Configure persistent NAT forwarding rules
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nat-setup
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable nat-setup.service
# Restart also re-applies the rules when this repair is run more than once.
systemctl restart nat-setup.service

IFACE="$(awk 'NR > 1 && $2 == "00000000" && $3 != "00000000" && tolower(substr($4, length($4), 1)) ~ /^[37bf]$/ { print $1; exit }' /proc/net/route)"
IPTABLES="$(command -v iptables)"
[[ "$(cat /proc/sys/net/ipv4/ip_forward)" == '1' ]]
systemctl is-enabled --quiet nat-setup.service
systemctl is-active --quiet nat-setup.service
"$IPTABLES" -t nat -C POSTROUTING -j CSS4005_POSTROUTING
"$IPTABLES" -C FORWARD -j CSS4005_FORWARD
for subnet_cidr in 10.126.11.0/24 10.126.12.0/24 10.126.21.0/24 10.126.22.0/24; do
  "$IPTABLES" -t nat -C CSS4005_POSTROUTING -s "$subnet_cidr" -o "$IFACE" -j MASQUERADE
done

echo "NAT_REPAIR=SUCCESS interface=$IFACE ip_forward=1 service=enabled,active"
echo 'MASQUERADE rules verified for app A/B and DB A/B; FORWARD chain hook verified.'
