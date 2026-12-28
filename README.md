# ZT9612U（ZTOP 兆通 ACEV100）Linux Wi‑Fi 6 驱动 0.3.4-vht 发布说明

USB Wi‑Fi 6 网卡 ZT9612U（USB ID `350b:9612`，光盘模式 `350b:f179`）的开源 Linux 驱动，
基于 [Spkicn/zt9612-linux](https://github.com/Spkicn/zt9612-linux) v0.3.2 完整源码树修改（不是 patch），
遵循原 GPL 许可（源码树保留原 `LICENSE`）。

相对上游，本版在 **6.12 内核（RHEL 回移植 mac80211）** 上把「扫描 → 关联 → WPA2 加密 → DHCP → 稳定收发 → VHT80 吞吐 → IPv6」全链路走通，
并把实测有效的配置**内置为驱动默认值**，安装后无需任何手改参数。

---

## 一、包内容

| 文件/目录 | 说明 |
|---|---|
| `zt9612-linux/` | 完整驱动源码树（`driver/zt9612.c` 为主） |
| `install.sh` | 通用安装脚本：内核头/mac80211 兼容检查 → 编译 → 备份旧 ko → 安装 → depmod → udev 规则 → 可选 DKMS → initrd-only 规则 + 重建 initramfs（开机加速）；幂等，失败自动回滚旧 ko / 原 initrd |
| `99-zt9612-autoswitch.rules` | udev 规则：插入光盘模式（`350b:f179`）自动 `eject` 切到网卡模式（`350b:9612`） |
| `50-zt9612-initrd.rules` | 仅 initrd 生效的 udev 规则：initramfs 阶段跳过对 `350b:f179` 的 usb-storage 探测（修开机 initrd 48 s 延迟，见 §八） |
| `zt9612-modprobe.conf` | 可选参数模板（照着改内置默认值用；不装也能工作） |
| `zt9612-dkms.conf` | DKMS 配置（由 `install.sh` 在有 `dkms` 时自动注册） |
| `dual-nic-routing.sh` | **可选**：同子网双网卡（内置 Wi‑Fi + ZT9612U）共存时的 ARP/策略路由修正；按驱动名自动找 `zt9612` 接口，单网卡用户不要运行 |
| `test.sh` | 诊断脚本：`iw link` / 扫描 / ping / iperf3 / dmesg 汇总 |
| `gen_settings.py` | 实验性：由 `rwnx_settings.ini` 生成 `zt9612_settings.bin`（212B，偏移为推测，未纳入默认流程） |

---

## 二、环境要求

- Linux 内核 **6.12 及以上**（源码使用 `linux/unaligned.h`），内核需带 `cfg80211/mac80211`；
  实测环境：AlmaLinux 10.3，`6.12.0-264.16.1.el10_3.x86_64_v2`（RHEL 回移植 mac80211）。
- 已安装与当前内核匹配的内核头：`/lib/modules/$(uname -r)/build`
  （例如 `dnf install -y kernel-devel kernel-headers`）。
- **固件需自备**（本包不打包固件）：把 `zt9612_fw.bin` 放到 `/lib/firmware/zt9612_fw.bin`
  （或源码树的 `zt9612-linux/firmware/` 下）。来源：从 ZT9612U 的 Windows 驱动包中提取，或向厂商获取。
- `eject` 命令（光盘模式自动切换规则用）：`dnf install -y eject`。
- 需要 root 权限安装；联网管理推荐 NetworkManager。

---

## 三、安装

```bash
git clone https://github.com/li-yunxiang/zt9612u-linux-driver.git
cd zt9612u-linux-driver
# 1) 先把固件放到 /lib/firmware/zt9612_fw.bin
sudo bash install.sh
# 2) 重载驱动（若网卡已插着，重载后会回到光盘模式，约 15–25 秒后 udev 自动切回网卡模式）
sudo modprobe -r zt9612 && sudo modprobe zt9612
```

`install.sh` 做了这些事：
1. 检查内核头与 mac80211 `.config` 签名（新式 `(hw, radio_idx, changed)` 直接支持；旧式走驱动内兼容封装）；
2. 检查固件存在（缺失时给出提取/获取提示并退出，不会装半截）；
3. 编译 `zt9612.ko`；备份旧 ko 到 `/root/zt9612.ko.bak-<时间>`（任何一步失败自动回滚）；
4. 安装 ko 到 `/lib/modules/$(uname -r)/extra/` 并 `depmod -a`；
5. 安装 udev eject 规则；注释掉遗留的 `blacklist zt9612`；写 `/etc/modules-load.d/zt9612.conf`；
6. 若系统有 `dkms`，注册 DKMS（无则跳过并提示）；
7. 安装 `50-zt9612-initrd.rules` 与 `/etc/dracut.conf.d/99-zt9612-initrd.conf`，备份原 initrd 后执行 `dracut --force --kver $(uname -r)` 重建 initramfs（开机慢修复，见 §八；失败自动还原，无 dracut 则跳过并提示）。

**物理安装提示**：请把网卡**直插主板 USB 口**，**不要经无源 hub**（实测 hub 口会出现 1~2 分钟一次的断连循环，直插后 30 分钟零断连）。

---

## 四、连接 Wi‑Fi（NetworkManager）

驱动加载后卡会以无线网卡出现在 NetworkManager 中（接口名由系统分配，如 `wlp*`），直接用 NM 扫描/连接即可：

```bash
nmcli device wifi list ifname <ZT接口名>
nmcli device wifi connect "<SSID>" password "<密码>" ifname <ZT接口名>   # 由 NM 保存密码，勿写入脚本
```

- 连接成功后 IP 由 DHCP 分配（IPv4 + IPv6 SLAAC 均可拿到）；状态查看：
  `nmcli -t -f DEVICE,STATE,CONNECTION device | grep <ZT接口名>`，`ip -4 addr show dev <ZT接口名>`。
- **多无线网卡注意**：若本机还有内置无线网卡，为 ZT 建的 NM profile 应**绑定 ZT 网卡的 MAC**，
  否则重启时 NM 可能拿这个 profile 去激活另一张卡（相同 SSID 时尤其容易）：
  ```bash
  nmcli connection modify "<ZT的profile名>" 802-11-wireless.mac-address <ZT网卡MAC>
  ```
  （**不要**给该 profile 写 `connection.interface-name`：接口名会随 USB 口变化。）
- 驱动参数已内置默认值，一般无需 `/etc/modprobe.d/`；确需调整时参考包内 `zt9612-modprobe.conf`。

可选：同子网双网卡（内置 Wi‑Fi 与 ZT 连到同一个路由器，两个接口都拿到同网段 IP）时，再跑：

```bash
sudo bash dual-nic-routing.sh
```

它会按驱动名找到 ZT 接口，设置 `arp_ignore/arp_announce`、`rp_filter=2`、ZT 子网 metric 700 以及 `from <ZT_IP> lookup 200` 策略路由（回程不串）；单网卡用户不要运行。

---

## 五、相对上游 v0.3.2 的改动摘要

- **硬件加密路径修复（`key_en=1` 为默认）**：`set_key` 置 `GENERATE_IV | RESERVE_TAILROOM`，mac80211 生成 8B CCMP 头、驱动预留并补 8B MIC 空间（固件加密 TX）；
  RX 侧单播固件解密帧标 `DECRYPTED|MIC_STRIPPED`，组播/广播帧交 mac80211 用 GTK 软件解密；组密钥 `KEY_ADD` `+0x02=0x02`（`key_grp_b2=1`）。
- **连接序列 / 描述符 / 32B→48B STA_ADD 对齐 Windows 抓包**：`sta_add_fmt=7`、`sa_win_sel=6`、`pre_assoc_en=1`、`tx_staidx=1`、`vendor_tmpl=1`、`ba_add_fmt=2`，VHT80 80MHz 可用。
- **信道/HT/VHT 能力**：`ht_cap_enable=1`、`ht_width40=1`、`vht_cap_en=1`；信道切换载荷对齐后 80MHz 数据面可用。
- **下行停摆修复**：`tid_force_be=1`（单播 TID 压成 BE + 驱动接管 TID0 序号）+ `tx_ba_tid0_only=1`（仅对 TID0 做 TX BA）。
- **RX 组播过滤修复（IPv6 必需）**：关联/加站点后重下发 `0x000e SET_FILTER` 为 `0x1502869c`（基线置 bit2），固件才会把 `33:33` 组播交给主机；另增 debugfs 节点 `/sys/kernel/debug/zt9612/set_filter` 供调试。
- **看门狗**：只对「持续 TX 需求」触发，退避 5/10/20/40/80 s、每小时 ≤5 次，避免空闲误判重连。
- **参数默认值内置**：移除对 `/etc/modprobe.d/zt9612.conf` 的依赖（仍可用 `modprobe zt9612 参数=…` 覆盖）。
- **安装/配套**：`install.sh` 通用化（幂等、失败回滚、固件不打包、可选 DKMS）；新增 `dual-nic-routing.sh`（按驱动名识别接口）。
- 驱动版本号 `0.3.4-vht`（`zt9612-linux/dkms.conf`）。

---

## 六、内置默认参数（均可用 `modprobe zt9612 参数=值` 或 `/etc/modprobe.d/` 覆盖）

```
key_en=1 sta_add_en=1 sta_add_fmt=7 pre_assoc_en=1 tx_staidx=1 sa_win_sel=6
ht_cap_enable=1 ht_width40=1 vht_cap_en=1 scan_probe=2 tx_class_en=1
key_grp_b2=1 vendor_tmpl=1 ampdu_en=1 agg_block=1 rx_ba_en=1 ba_add_fmt=2
tid_force_be=1 tx_ba_tid0_only=1 tx_log=0
```

其余参数见 `zt9612-linux/PARAMETERS.md` 与 `driver/zt9612.c`。

---

## 七、实测结果（测试用主机/AP 的具体标识已略）

- 测试环境：AlmaLinux 10.3 / `6.12.0-264.16.1.el10_3.x86_64_v2`；ZT9612U（USB 2.0 480M，直插主板 xHCI 口）；5GHz 80MHz VHT 家用 AP。
- 连接后 30 分钟持续在线（1 分钟采样）：link 全程 Connected、`usb_disc/wd` 增量 0、carrier 变化恒为 2。
- ping 200 包 0% 丢失（max 10.3 ms）；`ping -Q 0xc0`（DSCP 高优先级）200 包 0% 丢失（max 5.6 ms）。
- iperf3 10 s：**上 91.9 / 下 84.4 Mbit/s**（对端为经 AP 二次转发的 Windows 无线客户端，属受限结果）。
- IPv6：连接后通过 SLAAC 拿到 `/64` 全局地址与默认路由；单网卡实测 `ping6` 外网、`curl -6`（HTTP 200）、AAAA 解析均通。
- 换 SSID：切换到手机热点后 DHCP 正常拿到热点网段地址，IPv4 外网 ping 通，并拿到运营商 IPv6 前缀地址。
- 重启验证：重启后 NetworkManager 自动连接（双无线网卡场景各自连各自 profile）；DHCP、IPv6 均自动恢复。
- 开机（修复后）：kernel 1.5 s + initrd 4.9–5.1 s + userspace 24.7–24.9 s ≈ 31.1–31.6 s（修复前 77.9 s，详见 §八）。
- `install.sh` 在测试机干净环境跑通，可重复执行。

---

## 八、开机慢修复：initrd 48.1 s → 4.9–5.1 s（2026-12-28 实测）

**现象**：`systemd-analyze` 显示 kernel 1.5 s + **initrd 48.1 s** + userspace 28.2 s = 1 min 17.9 s。

**定位（实测）**：
- initrd 开始后 ~4.2 s 就已找到根设备（SATA 磁盘的 `/dev/disk/by-uuid/…`），`dracut-initqueue` 却到 47.7 s 才结束；
- 期间内核每 ~7.3 s 出现一次 `usb 2-x: reset high-speed USB device number 2 using xhci_hcd`（11.1/18.4/25.7/32.9/40.3/47.6 s，共 6 次）；假 CD-ROM 的 `sr0` 到 18.5 s 才 attach；
- 原因：initrd 里的 udev 对光盘模式 `350b:f179` 自动加载 usb-storage → sr/CD-ROM 探测 + `cdrom_id` 反复对假光驱下 SCSI 命令 → 命令超时 → USB 复位重试，`dracut-initqueue` 等 udev settle 被卡住约 43 s；
- 进入真实系统后 `99-zt9612-autoswitch.rules` 很快 eject 切回网卡模式，所以慢只慢在 initrd（与 DHCP 无关）。

**修法（三选一中选 b，单变量实测通过）：initrd 阶段跳过对 `350b:f179` 的 usb-storage 探测**
- 新增 `/etc/udev/rules.d/50-zt9612-initrd.rules`（包内同名文件，`install.sh` 安装）：
  `ACTION=="add", SUBSYSTEM=="usb", ATTRS{idVendor}=="350b", ATTRS{idProduct}=="f179", TEST=="/usr/lib/initrd-release", ENV{MODALIAS}=""`
  ——`TEST=="/usr/lib/initrd-release"` 只在 initramfs 里成立（真实系统没有该文件），因此只在 initrd 清空该 USB 设备的 MODALIAS、阻止 udev 自动加载 usb-storage；规则号 50 排在 `60-cdrom_id.rules` / `80-drivers.rules` 之前。
- 新增 `/etc/dracut.conf.d/99-zt9612-initrd.conf`：`install_items+=" /etc/udev/rules.d/50-zt9612-initrd.rules "`，重建 initramfs 后该规则随 initrd 打包（`lsinitrd` 可见）。
- 真实系统里此规则不匹配：系统 udev 照常加载 usb-storage，随后 `99-zt9612-autoswitch.rules` 执行 eject 切到网卡模式，行为和修复前一致。
- 为什么不选 a（把 eject 规则打进 initramfs）：udev 的 `RUN` 要等该事件全部规则（含 `60-cdrom_id.rules` 的 `IMPORT{program}="cdrom_id…"`）处理完才执行，而卡点正是 cdrom_id/SCSI 探测本身，eject 会被拖到 ~47 s 才轮到，治不了 43 s 等待；
  为什么不选 c（缩短 USB reset 超时）：没有对应的可调参数（超时由 SCSI 命令 + USB 复位链决定），且只是缩短每次超时，不可能把 43 s 降到 5 s。
- `install.sh` 第 7 步自动做上述安装与 initramfs 重建：安装规则与 dracut 配置 → 备份原 initrd 到 `/boot/initramfs-<kver>.img.pre-zt9612-<时间>` → `dracut --force --kver $(uname -r)`；失败自动还原；无 dracut 则跳过并提示。

**实测（同一台 AlmaLinux 10.3 / 6.12，驱动不变，连续重启 2 次）**：

| 阶段 | 修复前 | 修复后·重启 1 | 修复后·重启 2 |
|---|---|---|---|
| kernel | 1.537 s | 1.521 s | 1.543 s |
| initrd | 48.132 s | **5.101 s** | **4.850 s** |
| userspace | 28.223 s | 24.948 s | 24.703 s |
| **合计** | **1 min 17.892 s** | **31.572 s** | **31.097 s** |

- 修复后 initrd 阶段内核日志不再出现 usb-storage / sr0 / `reset high-speed`；usb-storage 改为进系统后（约 12.7–12.8 s 处）加载，之后 eject 切网卡模式（~45 s）、固件加载（~45.7 s 拿到 MAC、~52.4 s init done）、NM 自动关联（~58.7–59.1 s），全程无需手工操作；
- 两次重启均自动连上（ZT profile 与内置无线网卡 profile 各自激活）；IPv4 DHCP、IPv6 全局地址 + RA 路由、双路 ping（0% 丢包）、ping6 网关（3/3）正常；`carrier_changes=2`；
- 连接持续：重启 1 关联于 ~59.1 s，之后持续在线至下一次重启（约 3 分钟）；重启 2 关联于 ~58.9 s，约 3 分钟后遇一次设备自重枚举（当时正在跑 `install.sh` / 大量 SSH 会话，前几秒刚出现 500+ 次 `TX_START tid=3 rejected`；设备先回光盘模式，~33 s 内 udev eject + 固件重载自动恢复并重新关联），之后 soak 采样 `connected_s` 0→422 s 持续增长、`usb_disc/wd` 增量 0；单独重跑 `dracut` / `udevadm control --reload` 均未复现该重置，原因未定位，恢复全自动；
- 说明：本次修复只是把假光驱探测从 initrd 挪到进系统后；ZT 无线接口在开机约 59 s 完成关联（与修复前同量级），系统本身 31 s 已达 multi-user。

**回滚**：原 initrd 备份为 `/boot/initramfs-<kver>.img.pre-zt9612-<时间>` 及 `/root/zt9612-bootfix-backup-<时间>/`；测试机 GRUB 菜单另加了一项「pre-bootfix initrd rollback」（指向原 initrd 副本 `/boot/initramfs-<kver>.img.orig-bootfix`），rescue 项也在；或删除 `/etc/udev/rules.d/50-zt9612-initrd.rules`、`/etc/dracut.conf.d/99-zt9612-initrd.conf` 后 `dracut -f` 即恢复原行为。

---

## 九、已知问题与限制

1. `tid_force_be=1` 会把单播 QoS TID 压成 BE（非 BE TID 会触发下行停摆/永久停摆，当前为规避方案）；高优先级 QoS 未实现。
2. `iw link` 的 tx bitrate 显示 MCS0 是假象：固件无 tx_status 反馈。
3. 未声明 HE（Wi‑Fi 6）能力，仅 VHT（Wi‑Fi 5）80MHz。
4. **勿经无源 hub**：hub 口实测 1~2 分钟断连循环；直插主板口正常。
5. 同子网双网卡时 IPv6 出站需另做策略路由（`dual-nic-routing.sh` 目前只处理 IPv4）；单网卡 IPv6 实测全通。
6. 仅验证于 AlmaLinux 10.3（6.12 RHEL 回移植内核）；其它发行版/内核未测（源码含旧签名兼容封装与 RHEL 签名检测）。
7. 固件不在包内，需自行获取；`gen_settings.py` 的 212B 布局为推测，未验证。
8. 本包不含 `host-config/` 示例目录、不含发送方主机/网络配置（本机 SSID、网卡 MAC、IP、密钥、抓包文件均不在包内）。
9. 开机加速后，假光驱探测（~33 s）从 initrd 挪到进系统后执行：系统 31 s 已到 multi-user，但 ZT 无线接口约到上电后 ~59 s 才完成关联（与修复前同量级，并非回退）；开机后前 ~1 分钟 ZT 未就绪属正常。
10. 测试中观察到 1 次 ZT 设备自重枚举（重启后约 3 分钟、恰在执行 `install.sh`/大量 SSH 流量且刚出现 500+ 次 `TX_START tid=3 rejected` 之后）：设备回光盘模式，~33 s 内 udev eject + 自动重连恢复；单独重跑 `dracut` / `udevadm reload` 未复现，原因未定位（推测与拒绝风暴后固件复位有关）。

---

## 十、故障排查

- `dmesg | grep zt9612`：看固件加载/扫描/关联/收发的驱动日志；临时 `tx_log=1` 可逐帧打印（诊断用，用完关）。
- `iw dev <接口> link`：看是否关联、协商速率；`nmcli device status` 看 NM 是否接管。
- `test.sh` 可一键收集：`sudo bash test.sh`（或 `sudo bash test.sh <iperf3服务器IP> 10`）。
- 连接不上：确认固件在 `/lib/firmware/zt9612_fw.bin`、接口已从光盘模式切到网卡模式（`lsusb | grep 350b`）、
  NetworkManager 未把接口标为 unmanaged、且 ZT profile 绑定了正确的 MAC。
- 卸载：`sudo make -C zt9612-linux/driver uninstall`（移除已装 ko 并 depmod）；若曾注册 DKMS，再 `sudo dkms remove -m zt9612 -v 0.3.4-vht --all`；最后删除 `/etc/udev/rules.d/99-zt9612-autoswitch.rules`、`/etc/udev/rules.d/50-zt9612-initrd.rules`、`/etc/dracut.conf.d/99-zt9612-initrd.conf`、`/etc/modules-load.d/zt9612.conf`，并执行 `sudo dracut -f` 还原 initramfs。
- 开机仍慢（initrd 很长）时：`lsinitrd /boot/initramfs-$(uname -r).img | grep 50-zt9612` 确认规则已随 initrd 打包；`udevadm verify /etc/udev/rules.d/50-zt9612-initrd.rules` 检查规则语法；`journalctl -b -k | grep 'reset high-speed'` 看是否仍有 USB 复位循环。

---

## 十一、许可与致谢

- 基于 **Spkicn/zt9612-linux**（v0.3.2）修改，感谢原作者；沿用原 **GPL** 许可，`zt9612-linux/LICENSE` 原样保留。
- 驱动版本：`0.3.4-vht`。

