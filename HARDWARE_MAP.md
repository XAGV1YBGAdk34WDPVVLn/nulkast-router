# GL.iNet Flint 2 (`GL-MT6000`) — Verified Hardware & Port Map

> **Unit:** GL.iNet Flint 2 (`glinet,gl-mt6000`)
> **SoC:** MediaTek MT7986 (Filogic 830, quad-core ARMv8 Cortex-A53)
> **RAM / Storage:** 1 GB RAM / 8 GB eMMC (`7.2 GB` `/overlay`)
> **OS:** Vanilla OpenWrt `25.12.6` (`mediatek/filogic`, Linux `6.12`, `mt76` / `mt7915e` + WED offload)

---

## 1. Physical Port Map (DSA)

| Chassis Label | OpenWrt DSA Device | PHY / Speed | Dumb AP Role |
| :--- | :--- | :--- | :--- |
| **WAN (2.5G)** | `eth1` | Realtek RTL8221B `2.5 GbE` | Bridged into `br-lan` — **Recommended 2.5GbE Uplink to upstream firewall** |
| **LAN 1 (2.5G)** | `lan1@eth0` | `2.5 GbE` | Bridged into `br-lan` — High-speed wired client / switch |
| **LAN 2–5 (1G)** | `lan2`–`lan5@eth0` | `1 GbE` (MT7530 DSA) | Bridged into `br-lan` — Wired LAN clients (also used for U-Boot recovery) |

> **Note:** All 6 ports are bridged in `br-lan` with `stp='0'` and `igmp_snooping='1'`. Do **not** use the side USB 3.0 port for flashing — it is a host port only.

---

## 2. Wireless Radios (`mt7915e` + WED Hardware Offload)

| Radio | Band | Interface | Default Channel | Width | Tx Power (US) | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `radio0` | 2.4 GHz | `phy0-ap0` (+ optional `phy0-ap1` IoT) | `11` (or quietest of `1/6/11`) | `HE20` | `20 dBm` | `legacy_rates=0`; lower Tx power naturally steers dual-band clients onto 5 GHz |
| `radio1` | 5 GHz | `phy1-ap0` | `149` / `153` (UNII-3) | `HE80` | `30 dBm` | Non-DFS (0-second boot) + full US FCC `30 dBm` (`1000 mW`) vs `23 dBm` on Ch 36–48 |

- **Hardware Offload:** `/etc/modules.d/99-mt7915e-wed` sets `mt7915e wed_enable=Y` (verified via `/sys/module/mt7915e/parameters/wed_enable`).
- **Security:** `sae-mixed` (WPA2/WPA3 Transitional) with `ieee80211w=1` (PMF optional), `ieee80211k=1`, `bss_transition=1`, and `ieee80211r=0` (avoids single-AP FT auth loops on mixed/IoT clients).

---

## 3. Verified Footprint (OpenWrt `25.12.6` Dumb AP)

- **Firmware image size:** `~11 MB` SquashFS sysupgrade
- **RAM usage:** `~124 MB` used / `1,010 MB` total (`>840 MB` free)
- **CPU load:** `~0.01–0.04` (WED offloads Wi-Fi↔Ethernet forwarding in silicon)
- **Thermal:** `43–49°C` at `30 dBm` 5 GHz Tx power (`cpu-thermal`, MT7986 rated to `105°C`)
- **Open listening ports:** Only `22/tcp` (Dropbear key-only SSH) and `80/443/tcp` (`uhttpd` LuCI with HTTP→HTTPS `307` redirect)
