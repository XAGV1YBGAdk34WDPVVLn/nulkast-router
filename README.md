# NulKast-Router (`nulkast-router`)

Reproducible, Docker-built **OpenWrt `25.12.6`** custom firmware image and management toolkit that turns a **GL.iNet Flint 2 (`GL-MT6000`)** into a debloated, zero-telemetry **Pure L2 Dumb AP + 2.5GbE Switch** with MediaTek WED hardware offload.

Designed as the wireless/switching companion to [`nulkast-fw`](https://github.com/XAGV1YBGAdk34WDPVVLn/nulkast-fw) (running on a GEEKOM iX12), and works equally well behind **any** upstream router/firewall (OPNsense, pfSense, OpenWrt, MikroTik, Debian/nftables).

---

## Verified Target Hardware

| Component | Exact Model / Spec | Notes |
| :--- | :--- | :--- |
| **Access Point / Switch** | **GL.iNet Flint 2 (`GL-MT6000`)** | MediaTek MT7986 (Filogic 830, quad-core Cortex-A53), 1 GB RAM, 8 GB eMMC (`7.2 GB` overlay), 2× 2.5GbE + 4× 1GbE, AX6000 Wi-Fi 6 |
| **Upstream Firewall (Companion)** | **GEEKOM iX12** (`nulkast-fw`) | Intel N95, 4× Intel I226-V 2.5GbE — handles routing, DHCP, DNS sinkhole, IDS/IPS, and CAKE SQM (any upstream router works) |

See [HARDWARE_MAP.md](./HARDWARE_MAP.md) for the full port layout, radio map, and verified RF tuning.

---

## Network Architecture

```text
[ISP Modem (DOCSIS 3.1 / Fiber ONT)]
            │
            ▼ (WAN 2.5GbE)
┌──────────────────────────────────────────────────────────┐
│           Upstream Firewall (e.g. nulkast-fw)            │
│  LAN Bridge : 10.100.0.1/24 (DHCP, DNS, IDS/IPS, SQM)   │
└─────────────────────────┬────────────────────────────────┘
                          │ (2.5GbE LAN Uplink)
                          ▼ (eth1 / 2.5G WAN port, bridged into br-lan)
┌──────────────────────────────────────────────────────────┐
│      GL.iNet Flint 2 / GL-MT6000 (nulkast-router)        │
│  Mode       : Pure L2 Dumb AP + 6-Port 2.5GbE Switch     │
│  Static IP  : 10.100.0.2/24 (GW/DNS/NTP: 10.100.0.1)     │
│  Ports      : eth1 (2.5G) + lan1 (2.5G) + lan2–5 (1G)    │
│  Wi-Fi 6    : Unified 2.4 GHz (HE20) + 5 GHz (HE80)      │
│  Offload    : MediaTek MT7986 WED (mt7915e wed_enable=Y) │
│  Management : Key-only SSH + HTTPS LuCI (HTTP redirects) │
└──────────────────────────────────────────────────────────┘
```

### Why Build a Custom Dumb AP Image?
- **Zero Double-NAT:** Your upstream firewall sees every Wi-Fi and wired client's real IP and MAC address directly.
- **Zero Vendor Bloat or Cloud Telemetry:** Strips GoodCloud, Netify DPI, AdGuard, NAS/Samba, cellular modem daemons, and omits `dnsmasq`, `odhcpd`, and `ppp` from the SquashFS image (~11 MB total, ~840 MB / 1 GB RAM free, ~43–49°C idle).
- **All 6 Ports Bridged:** Bridges `eth1` (2.5G WAN) + `lan1` (2.5G LAN) + `lan2`–`lan5` (1G LAN) into `br-lan`, giving you a full 2.5GbE uplink while keeping the second 2.5G port + 4× 1G ports free for wired devices.
- **Battle-Tested Wi-Fi Defaults:**
  - **5 GHz UNII-3 (Channel 149 / `HE80` / `30 dBm`):** Avoids US FCC `23 dBm` limits on UNII-1 (Ch 36–48) and avoids 60–90s DFS radar lockouts (`HE160` / Ch 52–144).
  - **2.4 GHz (`HE20` / `20 dBm`, `legacy_rates=0`):** Interference-resistant 20 MHz width with lower Tx power than 5 GHz to naturally steer dual-band devices to 5 GHz.
  - **WPA2/WPA3 Transitional (`sae-mixed`, `ieee80211w=1`, `ieee80211r=0`):** Modern phones/laptops negotiate `WPA3-Personal (H2E)` while legacy/IoT devices connect cleanly with WPA2-PSK — without single-AP `802.11r` auth loops.

---

## Quick Start (Zero Host Toolchain Installs)

All builds run inside Docker using the official OpenWrt `25.12.6` (`mediatek/filogic`) ImageBuilder.

### 1. Build Your Custom `sysupgrade.bin`

```bash
# Ensure you have an ED25519 SSH public key (baked into /etc/dropbear/authorized_keys)
ls ~/.ssh/id_ed25519.pub

# Build with your Wi-Fi SSID, passphrase, and LAN addressing
WIFI_SSID="MyHomeWiFi" \
WIFI_PSK="YourStrongPassphraseHere" \
AP_IP="10.100.0.2" \
AP_GATEWAY="10.100.0.1" \
AP_DNS="10.100.0.1" \
WIFI_COUNTRY="US" \
make image-build
```

The built firmware and SHA-256 checksum are written to `dist/`:
- `dist/nulkast-router-flint2-openwrt-25.12.6-sysupgrade.bin`
- `dist/nulkast-router-flint2-openwrt-25.12.6-sysupgrade.bin.sha256`

*(The OpenWrt ImageBuilder tarball is cached in `.image-cache/` so rebuilds take ~20–30 seconds.)*

### 2. Flash From Stock GL.iNet Firmware

> **Important:** On the GL-MT6000, **always** use the `*-sysupgrade.bin` image (never `factory.bin`), even on the first transition from stock GL.iNet firmware, and **do not keep settings** when migrating from stock GL.iNet to vanilla OpenWrt.

1. Connect your computer via Ethernet to any **LAN** port on the Flint 2 (default stock IP: `192.168.8.1`).
2. **Option A — Web UI:** Open `http://192.168.8.1` → **System → Upgrade → Local Upgrade**, upload the `sysupgrade.bin`, and **uncheck "Keep settings"**.
3. **Option B — SSH:**
   ```bash
   scp dist/nulkast-router-flint2-openwrt-25.12.6-sysupgrade.bin root@192.168.8.1:/tmp/sysupgrade.bin
   ssh root@192.168.8.1 'sysupgrade -T /tmp/sysupgrade.bin && sysupgrade -n /tmp/sysupgrade.bin'
   ```
4. Wait ~90 seconds while it writes to eMMC and reboots directly into Dumb AP mode (`10.100.0.2/24`, DHCP off).

### 3. Post-Flash Security Step (Set LuCI Password)

SSH is locked to **key-only** out of the box, but fresh OpenWrt has an empty `root` password for the LuCI HTTPS web UI (`https://10.100.0.2`). Set a strong `root` password immediately after connecting it to your LAN:

```bash
ssh root@10.100.0.2 passwd root
```

### 4. Recommended Zero-Downtime Cutover Tip
If replacing an existing Wi-Fi router:
1. Build or configure with a temporary staging SSID (e.g., `MyHomeWiFi-Test`) first so it doesn't collide with your live Wi-Fi while testing.
2. Plug the Flint 2's **2.5G WAN** port into a free LAN port on your upstream firewall alongside your old AP, verify `10.100.0.2`, `2.5GbE` link speed, and Wi-Fi internet on one device.
3. Unplug your old AP, then rename the SSID to your real SSID over SSH (`uci set wireless.default_radio0.ssid=... && uci set wireless.default_radio1.ssid=... && uci commit wireless && (sleep 1 && wifi reload) &`).

---

## Management Commands

```bash
make image-build                                           # Build custom OpenWrt sysupgrade.bin in Docker
ROUTER_HOST=10.100.0.2 make backup                         # Pull /etc/config tarball to backups/ (gitignored)
ROUTER_HOST=10.100.0.2 make audit                          # Show live firmware, IPs, bridge, Wi-Fi, ports & services
ROUTER_HOST=10.100.0.2 ./scripts/flint2.sh mac-deny <mac>  # Kick & permanently block a MAC from Wi-Fi
```

## Optional Features Included
- **Least-Privilege AP Telemetry (`/usr/sbin/ap-telemetry`):** Pre-baked read-only telemetry helper so an upstream firewall (like `nulkast-fw`) can poll Wi-Fi client bands, RSSI, PHY rates, CPU temp, and uplink speed using a restricted SSH key (`no-port-forwarding,no-pty,command="/usr/sbin/ap-telemetry"`).
- **Isolated IoT VLAN (802.1Q VLAN 20):** Add an unmanaged `br-iot` bridge on `eth1.20` paired with a dedicated 2.4 GHz `psk2` SSID (`isolate='1'`) so IoT devices stay completely isolated from your main LAN over the same 2.5GbE trunk cable.

## Emergency U-Boot Recovery

If a bad config or flash ever locks you out, the Flint 2 has built-in U-Boot web recovery:
1. Set a static IP of `192.168.1.2/24` on your computer's Ethernet adapter and plug into **LAN 2–5** (not WAN/LAN1).
2. Unplug power, **hold the Reset button**, plug power back in, and keep holding Reset for ~10 seconds until the LED flashes/settles.
3. Open `http://192.168.1.1` in a browser and upload any `glinet_gl-mt6000-squashfs-sysupgrade.bin`.

## License

MIT — see [LICENSE](./LICENSE).
