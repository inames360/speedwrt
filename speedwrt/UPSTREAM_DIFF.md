# Differences from upstream

What this fork carries on top of `naoki66/ImmortalWrt-for-Gemtek-brightspeed`,
for use at the next upstream sync. The commit messages have the details.

## Keep

| Change | Where |
| --- | --- |
| Lean seed: overlay and generator | `speedwrt/`, `1710-lean.config` (generated) |
| `mt7996e dl_ofdma=0` on XR1710G, until openwrt/mt76#1204 is fixed | `package/kernel/mt76` (`Makefile`, `999zzz-*.patch`) |
| Probe error and thermal query fixes, until upstream has them | `package/kernel/mt76/patches/999zzzz-*.patch` |
| MIB query timeout exemption and NPU/HWRRO full-reset re-init (ring resets deferred until after firmware load and `mt7996_rro_hw_init()`), until upstream has them | `package/kernel/mt76` (`Makefile` r33, `patches/999zzzzz-*.patch`) |
| Preamble puncturing control sent only when the channel is punctured (openwrt/mt76#1204, openwrt/mt76#1229), from upstream PR #159. `dl_ofdma=0` stays until this is confirmed on hardware | `package/kernel/mt76` (`Makefile` r34, `patches/999zzzzzz-*.patch`; `999o-*.patch` in the PR) |
| WM RAM hotpatch for the EHT/HE MURU fall-through (openwrt/mt76#1220), from upstream PR #160. Only for `mt7996_wm.bin` build `20260721003035`, applied on every firmware load including full reset; off with `mt7996e wm_hotpatch_mask=0` | `package/kernel/mt76` (`Makefile` r34, `patches/999zzzzzzz-*.patch`; `999zzz-*-wm-1220-hotpatch.patch` in the PR) |
| No XR1710G `max_ppdu_us` cap: the 650 us cap on band 2 stalled 6 GHz (`e1db7ae`). **Do not let a sync bring the patch back** | `package/kernel/mt76/patches/999z-wifi-mt76-mt7996-xr1710g-ppdu-cap.patch` (deleted) |
| `hwmon.lua` nil/tonumber guard for `-EBUSY` reads (Lua 5.1 `rtrim` single return value), until upstream has it | `patches/feeds/packages/utils/prometheus-node-exporter-lua/` (`PKG_RELEASE:=3`) |
| Sanitized XR1710G Wi-Fi guard scripts (`wifi6g-guard`, `wifi-chip-guard`) | `files/usr/bin/`, `files/etc/uci-defaults/98-xr1710g-wifi-guards`, `files/lib/upgrade/keep.d/wifi-guards` |
| `wifi-chip-guard`: an error is settled after 2 minutes of client traffic and only a newer `dmesg` line starts the watch again; without clients the chip counts as dead only if the firmware does not answer a temperature read; a band without beacons after a chip error gets its radio restarted once, then the router reboots; the kernel log is saved to `/etc/wifi-chip-guard-last-dmesg.txt` before the reboot (root only, lists client MACs, not kept by sysupgrade) | `files/usr/bin/wifi-chip-guard`, test: `scripts/tests/test-wifi-chip-guard.sh` |
| `wifi6g-guard`: no width toggle after boot, only when 6 GHz is stuck for 2 minutes; after a toggle each 6 GHz client is disconnected once, as it stays slow until it connects again | `files/usr/bin/wifi6g-guard`, `scripts/tests/test-wifi6g-guard.sh` |
| `99-ppe-reload` waits for the bridge ports before the fw4 reload, from upstream PR #152 | `package/network/config/airoha-an7581-mt7996-board` (`PKG_RELEASE:=3`), `scripts/tests/test-ap-isolation.sh` |
| Stock watchcat stays disabled across sysupgrades (`e3b8ca4`) | `target/linux/airoha/an7581/base-files/etc/uci-defaults/98-watchcat-defaults` |
| NPU ping monitor off by default | `patches/feeds/naoki66_app/` |
| `kernel.panic=10` | `target/linux/airoha/an7581/base-files/etc/sysctl.d/` |
| Wi-Fi settings kept on sysupgrade, no PON watchdog on XR1710G | `03_wireless`, `17-xr1710g-wifi-defaults`, `99-pon-link-watchdog` |
| LuCI ubus connection leak fix, until upstream has it | `patches/feeds/luci/modules/luci-base/` |
| Pinned feeds | `feeds.conf` |
| CI: caches and parallel build | `.github/workflows/build-firmware.yml` |
| No sponsor text in the release body | `.github/workflows/build-firmware.yml` |
| `*-guard*` files below `files/` are not ignored | `.gitignore` |

After a sync run `bash speedwrt/gen-lean-config.sh` and commit the result.

## Drop once upstream has the same or a newer version

| Change | Version here |
| --- | --- |
| Linux | 6.18.68; keep the rebase of `675-07-*.patch` until upstream's own |
| mt76 | 2026-12-17 (`8ff5a5a13a`); `999zz-*.patch` lists which local fixes it replaced |
| mt76 PR #159 and PR #160 | drop our copies when the sync brings in the upstream files; drop the hotpatch when the WM firmware is newer than `20260721003035` |
| `99-ppe-reload` | PR #152, identical to the upstream branch |
| openssl | 3.5.10 |
| pcre2 | 10.50 |
| ustream-ssl | 2026-12-16 |
| uclient | 2026-12-14 |
| iwinfo | 2026-12-16 |
| ca-certificates | 20261130 |
| dnsmasq | 2.93 with patches 016 to 036 |
| dropbear | 2026.95 |
| hostapd: `050-Fix-OpenWrt-13156.patch` dropped | openwrt `514ed9c98ec`; bring it back if roaming between 5 and 6 GHz stalls |
| procd | 2026-12-14 (GHSA-mj72-jhc6-x82j, GHSA-prm4-4v9v-r56r) |
| Flowtable: offload bit cleared once | openwrt `e8dd3e1e151`, `707-v7.5-*.patch` |
| Unwired RTD2 sensor disabled | openwrt `6189edf2ca2`; `an7581-xr1710g.dts` has its own `hwmon@2e` node, so keep the change there until upstream has it |
| LuCI fixes in `patches/feeds/luci/`: firewall tooltip, apk `--rdepends` | drop when the luci hash in `feeds.conf` is newer than 2026-12-22 |
