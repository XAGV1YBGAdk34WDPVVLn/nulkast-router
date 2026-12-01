#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ -f "${ROOT_DIR}/config/router.env" ]]; then
  # shellcheck disable=SC1091
  source "${ROOT_DIR}/config/router.env"
fi

ROUTER_HOST="${ROUTER_HOST:-192.168.8.1}"
ROUTER_HOSTNAME="${ROUTER_HOSTNAME:-nulkast-router}"
AP_IP="${AP_IP:-10.100.0.2}"
AP_NETMASK="${AP_NETMASK:-255.255.255.0}"
AP_GATEWAY="${AP_GATEWAY:-10.100.0.1}"
AP_DNS="${AP_DNS:-10.100.0.1}"
WIFI_SSID="${WIFI_SSID:-MyHomeWiFi}"
WIFI_PSK="${WIFI_PSK:-}"
WIFI_ENCRYPTION="${WIFI_ENCRYPTION:-sae-mixed}"
WIFI_COUNTRY="${WIFI_COUNTRY:-US}"
WIFI_2G_HTMODE="${WIFI_2G_HTMODE:-HE20}"
WIFI_5G_HTMODE="${WIFI_5G_HTMODE:-HE80}"

# Auto-detect WSL2 Windows ssh.exe vs native Linux ssh
WIN_USER="${WINDOWS_USER:-$(cmd.exe /c 'echo %USERNAME%' 2>/dev/null | tr -d '\r\n' || true)}"
if command -v ssh.exe >/dev/null 2>&1 && [[ -n "${WIN_USER}" && -f "/mnt/c/Users/${WIN_USER}/.ssh/id_ed25519" ]]; then
  SSH_BIN=(ssh.exe -n -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -i "C:\\Users\\${WIN_USER}\\.ssh\\id_ed25519")
else
  SSH_BIN=(ssh -n -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -i "${HOME}/.ssh/id_ed25519")
fi

rsh() {
  "${SSH_BIN[@]}" "root@${ROUTER_HOST}" "$1" < /dev/null
}

# Services to disable for a clean, telemetry-free Dumb AP behind nulkast-fw
BLOAT_SERVICES=(
  gl-cloud
  netifyd
  gl_dpi
  gl_dpi_flow_statistics
  gl_check_crash
  gl_crash_log
  gl_ddns
  gl-tertf
  gl-portal
  adguardhome
  bark
  parental_control
  tor
  tailscale
  zerotier
  openvpn
  openvpn_init_tap_s2s
  vpn-client
  gl_s2s
  minidlna
  vsftpd
  webdav_ser
  gl_nas_diskmanager
  gl_nas_sys
  gl_nas_sys_dl
  gl_nas_sys_up
  disk_manage
  gl_cellular_manager
  modem_signal
  sms_manager
  smstools3
  gl_tethering
  usbmuxd
  usbmode
  repeater
  kmwan
  edgerouter
  sqm
  gl_eqos
  sip_alg
  fullconenat
  port_forward
  relayd
  avahi-daemon
  dnscrypt-proxy
  dnsproxy
  mpflow
  mpifd
  mptun
  trl-client
)

cmd_backup() {
  mkdir -p "${ROOT_DIR}/backups"
  local ts out
  ts="$(date +%Y%m%d-%H%M%S)"
  out="${ROOT_DIR}/backups/flint2-etc-config-${ts}.tar.gz"
  echo "[backup] Pulling /etc/config + /etc/rc.d list from root@${ROUTER_HOST} -> ${out}"
  "${SSH_BIN[@]}" "root@${ROUTER_HOST}" "tar -czf - /etc/config /etc/dropbear/authorized_keys 2>/dev/null" < /dev/null > "${out}"
  ls -lh "${out}"
}

cmd_audit() {
  rsh '
    echo "=== SYSTEM ==="
    cat /etc/glversion 2>/dev/null; uname -a
    uci get system.@system[0].hostname 2>/dev/null || true
    uci get glconfig.general.mode 2>/dev/null || true
    echo "=== MEMORY ==="
    free -m
    echo "=== INTERFACES ==="
    ip -br addr
    echo "=== BRIDGE PORTS ==="
    brctl show 2>/dev/null || bridge link show 2>/dev/null || true
    echo "=== WIFI (keys redacted) ==="
    uci show wireless | grep -E "(\.ssid=|\.htmode=|\.channel=|\.encryption=|\.disabled=|\.band=|\.ieee80211|\.bss_transition)"
    echo "=== DROPBEAR ==="
    uci show dropbear
    echo "=== LISTENING PORTS ==="
    netstat -tulnp 2>/dev/null || ss -tulnp 2>/dev/null
    echo "=== ENABLED SERVICES COUNT ==="
    ls /etc/rc.d/S* 2>/dev/null | wc -l
  '
}

cmd_debloat() {
  local svc_list="${BLOAT_SERVICES[*]}"
  echo "[debloat] Disabling telemetry, cloud, DPI, VPN, NAS & modem bloat on ${ROUTER_HOST}..."
  rsh "
    set -e
    # Verify SSH key exists before hardening dropbear
    if [ ! -s /etc/dropbear/authorized_keys ]; then
      echo 'ERROR: /etc/dropbear/authorized_keys is empty! Aborting SSH hardening.' >&2
      exit 1
    fi

    disabled_cnt=0
    for svc in ${svc_list}; do
      if [ -x \"/etc/init.d/\$svc\" ]; then
        \"/etc/init.d/\$svc\" stop >/dev/null 2>&1 || true
        \"/etc/init.d/\$svc\" disable >/dev/null 2>&1 || true
        disabled_cnt=\$((disabled_cnt + 1))
      fi
    done
    echo \"Disabled \$disabled_cnt bloat services.\"

    # Set hostname
    uci set system.@system[0].hostname='${ROUTER_HOSTNAME}'
    uci commit system
    echo '${ROUTER_HOSTNAME}' > /proc/sys/kernel/hostname

    # Disable GL.iNet auto-upgrade nag / telemetry checks
    uci -q set upgrade.general.prompt='0' || true
    uci -q set upgrade.general.gray_prompt='0' || true
    uci -q commit upgrade || true

    # Disable GL.iNet DPI auto-upgrades
    uci -q set gl_dpi.dpi_config.lib_auto_upgrade='0' || true
    uci -q set gl_dpi.dpi_config.ota_auto_upgrade='0' || true
    uci -q commit gl_dpi || true

    # Harden Dropbear SSH to key-only
    uci set dropbear.main.PasswordAuth='off'
    uci set dropbear.main.RootPasswordAuth='off'
    uci commit dropbear
    /etc/init.d/dropbear reload

    echo 'Debloat + SSH key-only hardening complete.'
  "
}

cmd_apply_wifi() {
  echo "[apply-wifi] Configuring unified single SSID '${WIFI_SSID}' (2.4GHz ${WIFI_2G_HTMODE} + 5GHz ${WIFI_5G_HTMODE})..."
  local psk_cmd=""
  if [[ -n "${WIFI_PSK}" ]]; then
    psk_cmd="
      uci set wireless.wifi2g.key='${WIFI_PSK}'
      uci set wireless.wifi5g.key='${WIFI_PSK}'
    "
  else
    psk_cmd="
      # Keep existing 2.4GHz passphrase and mirror it to 5GHz so both bands match
      EXISTING_KEY=\$(uci -q get wireless.wifi2g.key)
      if [ -n \"\$EXISTING_KEY\" ]; then
        uci set wireless.wifi5g.key=\"\$EXISTING_KEY\"
      fi
    "
  fi

  rsh "
    set -e
    # 2.4 GHz radio tuning
    uci set wireless.mt798611.country='${WIFI_COUNTRY}'
    uci set wireless.mt798611.htmode='${WIFI_2G_HTMODE}'
    uci set wireless.mt798611.legacy_rates='0'
    uci set wireless.mt798611.disabled='0'

    # 5 GHz radio tuning
    uci set wireless.mt798612.country='${WIFI_COUNTRY}'
    uci set wireless.mt798612.htmode='${WIFI_5G_HTMODE}'
    uci set wireless.mt798612.disabled='0'

    # Unified single SSID across 2.4 GHz and 5 GHz with 802.11k + 802.11v roaming
    uci set wireless.wifi2g.ssid='${WIFI_SSID}'
    uci set wireless.wifi2g.encryption='${WIFI_ENCRYPTION}'
    uci set wireless.wifi2g.ieee80211k='1'
    uci set wireless.wifi2g.bss_transition='1'
    uci set wireless.wifi2g.disabled='0'

    uci set wireless.wifi5g.ssid='${WIFI_SSID}'
    uci set wireless.wifi5g.encryption='${WIFI_ENCRYPTION}'
    uci set wireless.wifi5g.ieee80211k='1'
    uci set wireless.wifi5g.bss_transition='1'
    uci set wireless.wifi5g.disabled='0'

    ${psk_cmd}

    # Ensure guest and IoT SSIDs stay disabled
    for iface in guest2g guest5g iot2g iot5g; do
      uci -q set wireless.\${iface}.disabled='1' || true
    done

    uci commit wireless
    wifi reload
    echo 'Unified Wi-Fi applied and reloaded.'
  "
}

cmd_apply_ap() {
  echo "[apply-ap] Switching ${ROUTER_HOST} to Dumb AP (${AP_IP}/${AP_NETMASK}, GW/DNS ${AP_GATEWAY})..."
  echo "[apply-ap] WARNING: SSH on ${ROUTER_HOST} will drop as br-lan moves to ${AP_IP} and DHCP stops."
  rsh "
    set -e
    # Mark GL.iNet mode as ap
    uci -q set glconfig.general.mode='ap' || true
    uci -q commit glconfig || true

    # Disable DHCP/DNS/firewall on Flint 2 (nulkast-fw owns these)
    for svc in dnsmasq odhcpd firewall; do
      if [ -x \"/etc/init.d/\$svc\" ]; then
        \"/etc/init.d/\$svc\" stop >/dev/null 2>&1 || true
        \"/etc/init.d/\$svc\" disable >/dev/null 2>&1 || true
      fi
    done

    # Mark dhcp.lan ignored in UCI as defense-in-depth
    uci -q set dhcp.lan.ignore='1' || true
    uci -q set dhcp.lan.dhcpv6='disabled' || true
    uci -q set dhcp.lan.ra='disabled' || true
    uci -q commit dhcp || true

    # Disable WAN / secondary WAN / guest / iot interfaces
    for iface in wan wan6 secondwan secondwan6 wwan wwan6 guest iot; do
      uci -q set network.\${iface}.disabled='1' || true
    done

    # Bridge ALL 6 Ethernet ports (eth1 2.5G + lan1 2.5G + lan2-5 1G) into br-lan
    uci -q delete network.@device[0].ports || true
    for p in eth1 lan1 lan2 lan3 lan4 lan5; do
      uci add_list network.@device[0].ports=\"\$p\"
    done

    # Static management IP on nulkast-fw br0 subnet
    uci set network.lan.proto='static'
    uci set network.lan.ipaddr='${AP_IP}'
    uci set network.lan.netmask='${AP_NETMASK}'
    uci set network.lan.gateway='${AP_GATEWAY}'
    uci -q delete network.lan.dns || true
    uci add_list network.lan.dns='${AP_DNS}'
    uci -q delete network.lan.ip6assign || true
    uci commit network

    # Schedule network restart in background so SSH exits cleanly
    (sleep 1 && /etc/init.d/network restart) >/dev/null 2>&1 &
    echo 'Dumb AP configuration committed. Network restarting to ${AP_IP}...'
  "
}

cmd_verify() {
  cmd_audit
}

case "${1:-}" in
  backup)     cmd_backup ;;
  audit)      cmd_audit ;;
  debloat)    cmd_debloat ;;
  apply-wifi) cmd_apply_wifi ;;
  apply-ap)   cmd_apply_ap ;;
  verify)     cmd_verify ;;
  *)
    echo "Usage: $0 {backup|audit|debloat|apply-wifi|apply-ap|verify}" >&2
    exit 1
    ;;
esac
