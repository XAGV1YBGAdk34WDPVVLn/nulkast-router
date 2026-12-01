#!/usr/bin/env bash
set -euo pipefail

# Build a clean, debloated OpenWrt sysupgrade image for GL.iNet Flint 2 (glinet_gl-mt6000)
# Configured as a pure L2 Dumb AP + 2.5GbE Switch paired with nulkast-fw (10.100.0.1/24).

OPENWRT_VERSION="${OPENWRT_VERSION:-25.12.6}"
TARGET="mediatek"
SUBTARGET="filogic"
PROFILE="glinet_gl-mt6000"

CACHE_DIR="${CACHE_DIR:-/src/.image-cache}"
DIST_DIR="${DIST_DIR:-/src/dist}"
SSH_PUBKEY_FILE="${SSH_PUBKEY_FILE:-/tmp/ssh_pubkeys.pub}"

ROUTER_HOSTNAME="${ROUTER_HOSTNAME:-nulkast-router}"
ROUTER_TIMEZONE="${ROUTER_TIMEZONE:-UTC}"
AP_IP="${AP_IP:-10.100.0.2}"
AP_NETMASK="${AP_NETMASK:-255.255.255.0}"
AP_GATEWAY="${AP_GATEWAY:-10.100.0.1}"
AP_DNS="${AP_DNS:-10.100.0.1}"

WIFI_SSID="${WIFI_SSID:-MyHomeWiFi}"
WIFI_PSK="${WIFI_PSK:-}"
WIFI_ENCRYPTION="${WIFI_ENCRYPTION:-sae-mixed}"
WIFI_COUNTRY="${WIFI_COUNTRY:-US}"
WIFI_2G_HTMODE="${WIFI_2G_HTMODE:-HE20}"
WIFI_2G_TXPOWER="${WIFI_2G_TXPOWER:-20}"
WIFI_5G_HTMODE="${WIFI_5G_HTMODE:-HE80}"
WIFI_5G_CHANNEL="${WIFI_5G_CHANNEL:-149}"
WIFI_5G_TXPOWER="${WIFI_5G_TXPOWER:-30}"

mkdir -p "${CACHE_DIR}" "${DIST_DIR}"

IB_NAME="openwrt-imagebuilder-${OPENWRT_VERSION}-${TARGET}-${SUBTARGET}.Linux-x86_64"
IB_TAR="${IB_NAME}.tar.zst"
IB_URL="https://downloads.openwrt.org/releases/${OPENWRT_VERSION}/targets/${TARGET}/${SUBTARGET}/${IB_TAR}"

if [[ ! -f "${CACHE_DIR}/${IB_TAR}" ]]; then
  echo "[flint2-builder] Downloading ${IB_URL}..."
  curl -fL --retry 3 -o "${CACHE_DIR}/${IB_TAR}.tmp" "${IB_URL}"
  mv "${CACHE_DIR}/${IB_TAR}.tmp" "${CACHE_DIR}/${IB_TAR}"
fi

WORK_DIR="/tmp/openwrt-ib"
rm -rf "${WORK_DIR}"
mkdir -p "${WORK_DIR}"
echo "[flint2-builder] Extracting ${IB_TAR}..."
tar --zstd -xf "${CACHE_DIR}/${IB_TAR}" -C "${WORK_DIR}"

FILES_DIR="/tmp/overlay-files"
rm -rf "${FILES_DIR}"
mkdir -p "${FILES_DIR}/etc/dropbear" "${FILES_DIR}/etc/uci-defaults" "${FILES_DIR}/etc/modules.d" "${FILES_DIR}/usr/sbin"

# 0. Install read-only AP telemetry helper for least-privilege firewall polling
cat > "${FILES_DIR}/usr/sbin/ap-telemetry" <<'EOF'
#!/bin/sh
echo "HOST:$(uci -q get system.@system[0].hostname || echo ap)"
t=$(cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null || echo "")
[ -n "$t" ] && echo "TEMP:$((t / 1000))"
spd=$(cat /sys/class/net/eth1/speed 2>/dev/null || echo "")
[ -n "$spd" ] && echo "UPLINK:$spd"
echo "BAND:5G"
iwinfo phy1-ap0 assoclist 2>/dev/null || true
echo "BAND:2G"
iwinfo phy0-ap0 assoclist 2>/dev/null || true
echo "BAND:2G-IOT"
iwinfo phy0-ap1 assoclist 2>/dev/null || true
EOF
chmod 755 "${FILES_DIR}/usr/sbin/ap-telemetry"

# 1. Bake SSH public key (required for key-only Dropbear)
if [[ -f "${SSH_PUBKEY_FILE}" && -s "${SSH_PUBKEY_FILE}" ]]; then
  cp "${SSH_PUBKEY_FILE}" "${FILES_DIR}/etc/dropbear/authorized_keys"
  chmod 600 "${FILES_DIR}/etc/dropbear/authorized_keys"
else
  echo "[flint2-builder] WARNING: No SSH public key provided; Dropbear password auth will remain enabled."
fi

# 2. Enable MediaTek MT7986 WED (Wireless Ethernet Dispatch) hardware offload
cat > "${FILES_DIR}/etc/modules.d/99-mt7915e-wed" <<'EOF'
mt7915e wed_enable=Y
EOF

# 3. First-boot UCI configuration script (Dumb AP + 2.5GbE Switch + Unified Wi-Fi 6)
cat > "${FILES_DIR}/etc/uci-defaults/99-nulkast-router" <<EOF
#!/bin/sh
set -e

# System hostname & NTP
uci set system.@system[0].hostname='${ROUTER_HOSTNAME}'
uci set system.@system[0].timezone='${ROUTER_TIMEZONE}'
uci -q delete system.ntp.server || true
uci add_list system.ntp.server='${AP_GATEWAY}'
uci add_list system.ntp.server='0.openwrt.pool.ntp.org'
uci add_list system.ntp.server='1.openwrt.pool.ntp.org'
uci commit system

# Dropbear SSH hardening (key-only if authorized_keys is present; keep listening on all interfaces including IPv6 link-local)
if [ -s /etc/dropbear/authorized_keys ]; then
  uci set dropbear.@dropbear[0].PasswordAuth='off'
  uci set dropbear.@dropbear[0].RootPasswordAuth='off'
  uci -q delete dropbear.@dropbear[0].Interface || true
  uci commit dropbear
fi

# Network: Pure Dumb AP + 2.5GbE Switch (all 6 ports bridged into br-lan)
uci -q delete network.wan || true
uci -q delete network.wan6 || true
uci -q delete network.lan.ip6assign || true
uci -q delete network.globals.ula_prefix || true

# Force HTTPS redirect on LuCI uhttpd
uci -q set uhttpd.main.redirect_https='1' || true
uci -q commit uhttpd || true

# Ensure eth1 (2.5G WAN) + lan1..lan5 are all bridged in br-lan
for dev in \$(uci show network | sed -n "s/^network\.\([^.=]*\)=device$/\1/p"); do
  if [ "\$(uci -q get network.\${dev}.name)" = "br-lan" ]; then
    uci -q delete network.\${dev}.ports || true
    for p in eth1 lan1 lan2 lan3 lan4 lan5; do
      uci add_list network.\${dev}.ports="\$p"
    done
    uci set network.\${dev}.stp='0'
    uci set network.\${dev}.igmp_snooping='1'
  fi
done

uci set network.lan.proto='static'
uci set network.lan.ipaddr='${AP_IP}'
uci set network.lan.netmask='${AP_NETMASK}'
uci set network.lan.gateway='${AP_GATEWAY}'
uci -q delete network.lan.dns || true
uci add_list network.lan.dns='${AP_DNS}'
uci set network.lan.delegate='0'
uci commit network

# Ensure no DHCP/DNS/firewall/radius services start if present
for svc in dnsmasq odhcpd firewall radius; do
  if [ -x "/etc/init.d/\$svc" ]; then
    "/etc/init.d/\$svc" disable || true
  fi
done

# Unified single-SSID Wi-Fi 6 across 2.4 GHz (HE20) and 5 GHz (HE160)
# Dynamically detect band per radio (radio0/radio1 order is never hardcoded)
for radio in \$(uci show wireless | sed -n "s/^wireless\.\([^.=]*\)=wifi-device$/\1/p"); do
  band="\$(uci -q get wireless.\${radio}.band || true)"
  uci set wireless.\${radio}.country='${WIFI_COUNTRY}'
  uci set wireless.\${radio}.channel='auto'
  uci set wireless.\${radio}.disabled='0'
  if [ "\$band" = "2g" ]; then
    uci set wireless.\${radio}.htmode='${WIFI_2G_HTMODE}'
    uci set wireless.\${radio}.txpower='${WIFI_2G_TXPOWER}'
    uci set wireless.\${radio}.legacy_rates='0'
  elif [ "\$band" = "5g" ]; then
    uci set wireless.\${radio}.channel='${WIFI_5G_CHANNEL}'
    uci set wireless.\${radio}.htmode='${WIFI_5G_HTMODE}'
    uci set wireless.\${radio}.txpower='${WIFI_5G_TXPOWER}'
  fi
done

if [ -n '${WIFI_SSID}' ] && [ -n '${WIFI_PSK}' ]; then
  for iface in \$(uci show wireless | sed -n "s/^wireless\.\([^.=]*\)=wifi-iface$/\1/p"); do
    uci set wireless.\${iface}.network='lan'
    uci set wireless.\${iface}.mode='ap'
    uci set wireless.\${iface}.ssid='${WIFI_SSID}'
    uci set wireless.\${iface}.encryption='${WIFI_ENCRYPTION}'
    uci set wireless.\${iface}.key='${WIFI_PSK}'
    uci set wireless.\${iface}.ieee80211w='1'
    uci set wireless.\${iface}.ieee80211k='1'
    uci set wireless.\${iface}.bss_transition='1'
    uci set wireless.\${iface}.ieee80211r='0'
    uci set wireless.\${iface}.disabled='0'
  done
fi
uci commit wireless

exit 0
EOF
chmod 755 "${FILES_DIR}/etc/uci-defaults/99-nulkast-router"

# Debloated Dumb AP package set:
# Strip routing/DHCP/firewall/PPPoE packages; add HTTPS LuCI + full wpad-mbedtls + diagnostics.
PACKAGES=(
  -dnsmasq
  -odhcpd-ipv6only
  -odhcpd
  -firewall4
  -luci-app-firewall
  -nftables
  -kmod-nft-offload
  -ppp
  -ppp-mod-pppoe
  -wpad-basic-mbedtls
  wpad-mbedtls
  luci-ssl
  luci-mod-admin-full
  luci-theme-bootstrap
  iw-full
  ethtool-full
  tcpdump-mini
)

echo "[flint2-builder] Building OpenWrt ${OPENWRT_VERSION} for ${PROFILE}..."
cd "${WORK_DIR}/${IB_NAME}"
make image \
  PROFILE="${PROFILE}" \
  PACKAGES="${PACKAGES[*]}" \
  FILES="${FILES_DIR}" \
  BIN_DIR="${DIST_DIR}"

SYSUPGRADE="$(ls -1 "${DIST_DIR}"/*glinet_gl-mt6000-squashfs-sysupgrade.bin 2>/dev/null | head -n1)"
if [[ -z "${SYSUPGRADE}" || ! -f "${SYSUPGRADE}" ]]; then
  echo "[flint2-builder] ERROR: sysupgrade.bin not found in ${DIST_DIR}" >&2
  ls -la "${DIST_DIR}"
  exit 1
fi

cp -f "${SYSUPGRADE}" "${DIST_DIR}/nulkast-router-flint2-openwrt-${OPENWRT_VERSION}-sysupgrade.bin"
(cd "${DIST_DIR}" && sha256sum "nulkast-router-flint2-openwrt-${OPENWRT_VERSION}-sysupgrade.bin" > "nulkast-router-flint2-openwrt-${OPENWRT_VERSION}-sysupgrade.bin.sha256")
echo "[flint2-builder] Built: ${DIST_DIR}/nulkast-router-flint2-openwrt-${OPENWRT_VERSION}-sysupgrade.bin"
ls -lh "${DIST_DIR}/nulkast-router-flint2-openwrt-${OPENWRT_VERSION}-sysupgrade.bin"
