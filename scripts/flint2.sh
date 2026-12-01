#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ -f "${ROOT_DIR}/config/router.env" ]]; then
  # shellcheck disable=SC1091
  source "${ROOT_DIR}/config/router.env"
fi

ROUTER_HOST="${ROUTER_HOST:-10.100.0.2}"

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

cmd_backup() {
  mkdir -p "${ROOT_DIR}/backups"
  local ts out
  ts="$(date +%Y%m%d-%H%M%S)"
  out="${ROOT_DIR}/backups/flint2-etc-config-${ts}.tar.gz"
  echo "[backup] Pulling /etc/config + authorized_keys from root@${ROUTER_HOST} -> ${out}"
  "${SSH_BIN[@]}" "root@${ROUTER_HOST}" "tar -czf - /etc/config /etc/dropbear/authorized_keys 2>/dev/null" < /dev/null > "${out}"
  ls -lh "${out}"
}

cmd_audit() {
  rsh '
    echo "=== SYSTEM ==="
    cat /etc/openwrt_release 2>/dev/null | grep DISTRIB_DESCRIPTION || true
    uname -a
    uci -q get system.@system[0].hostname || true
    echo "=== MEMORY & THERMAL ==="
    free -m
    for z in /sys/class/thermal/thermal_zone*; do
      [ -e "$z/temp" ] && echo "$(cat $z/type 2>/dev/null): $(($(cat $z/temp)/1000))C"
    done
    echo "=== UPLINK & WED ==="
    ethtool eth1 2>/dev/null | grep -E "Speed|Duplex|Link detected" || true
    echo "wed_enable: $(cat /sys/module/mt7915e/parameters/wed_enable 2>/dev/null || echo N/A)"
    echo "=== BRIDGE ==="
    brctl show 2>/dev/null || true
    echo "=== WIFI ==="
    iwinfo | grep -E "ESSID|Channel:|Tx-Power|Signal|Encryption"
    echo "=== LISTENING PORTS ==="
    netstat -tulnp 2>/dev/null || ss -tulnp 2>/dev/null
  '
}

cmd_mac_deny() {
  local mac="${1:-}"
  if [[ -z "${mac}" ]]; then
    echo "Usage: $0 mac-deny <aa:bb:cc:dd:ee:ff>" >&2
    exit 1
  fi
  mac="$(printf '%s' "${mac}" | tr '[:upper:]' '[:lower:]')"
  echo "[mac-deny] Adding ${mac} to Wi-Fi deny list on ${ROUTER_HOST}..."
  rsh "
    set -e
    for iface in default_radio0 default_radio1; do
      uci set wireless.\${iface}.macfilter='deny'
      uci -q del_list wireless.\${iface}.maclist='${mac}' || true
      uci add_list wireless.\${iface}.maclist='${mac}'
    done
    uci commit wireless
    (sleep 1 && wifi reload) >/dev/null 2>&1 &
    echo 'Added ${mac} to deny list; reloading Wi-Fi detached in 1s.'
  "
}

case "${1:-}" in
  backup)   cmd_backup ;;
  audit)    cmd_audit ;;
  verify)   cmd_audit ;;
  mac-deny) cmd_mac_deny "${2:-}" ;;
  *)
    echo "Usage: $0 {backup|audit|verify|mac-deny <mac>}" >&2
    exit 1
    ;;
esac
