#!/bin/bash
# ZT9612U (350b:9612) Linux 驱动通用安装脚本 — 幂等、失败可回滚
# 用法: sudo bash install.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
SRC="$HERE/zt9612-linux"
DRV="$SRC/driver"
KVER=$(uname -r)
KDIR="/lib/modules/$KVER/build"
KO="/lib/modules/$KVER/extra/zt9612.ko"
FW_NAME=zt9612_fw.bin
BK=""

say() { echo "[install] $*"; }
die() { echo "[install] ERROR: $*" >&2; rollback; exit 1; }
rollback() {
  if [ -n "$BK" ] && [ -f "$BK" ]; then
    cp -f "$BK" "$KO" 2>/dev/null; depmod -a 2>/dev/null
    say "已回滚到安装前的 zt9612.ko（$BK）"
  fi
}

# 1) 内核头 / mac80211 兼容检查
[ -d "$KDIR" ] || die "找不到内核头 $KDIR（安装 kernel-devel / kernel-headers 后重试）"
[ -f "$KDIR/include/net/mac80211.h" ] || die "缺少 mac80211 头文件（内核未带 cfg80211/mac80211）"
if grep -q 'int radio_idx, u32 changed' "$KDIR/include/net/mac80211.h" 2>/dev/null; then
  say "mac80211 .config 签名: (hw, radio_idx, changed) 新式 — 本驱动直接支持"
elif grep -q '(\*config)(struct ieee80211_hw \*hw, u32 changed)' "$KDIR/include/net/mac80211.h" 2>/dev/null; then
  say "mac80211 .config 签名: (hw, changed) 旧式 — 使用驱动内兼容封装"
else
  say "WARN: 未识别 mac80211 .config 签名，尝试编译…"
fi
grep -q 'ieee80211_alloc_hw' "$KDIR/include/net/mac80211.h" || die "mac80211 头异常（无 ieee80211_alloc_hw）"

# 2) 固件检查（不打包固件）
if [ ! -f "$SRC/firmware/$FW_NAME" ]; then
  if [ ! -f "/lib/firmware/$FW_NAME" ]; then
    echo "[install] ERROR: 缺少固件 $FW_NAME（本包不打包固件）"
    echo "  请自行从 ZT9612U 的 Windows 驱动包（usbwifi_ndis650.sys 同目录/固件文件）提取，"
    echo "  或向厂商获取，放到 /lib/firmware/$FW_NAME（或 $SRC/firmware/$FW_NAME）后重跑本脚本。"
    exit 1
  fi
  say "使用系统已有 /lib/firmware/$FW_NAME"
else
  install -D -m644 "$SRC/firmware/$FW_NAME" "/lib/firmware/$FW_NAME" || die "固件安装失败"
  say "固件已安装: /lib/firmware/$FW_NAME"
fi

# 3) 编译
[ -f "$DRV/Makefile" ] || die "找不到 $DRV/Makefile"
( cd "$DRV" && make -j"$(nproc 2>/dev/null || echo 2)" ) || die "驱动编译失败"
[ -f "$DRV/zt9612.ko" ] || die "未生成 zt9612.ko"

# 4) 备份旧 ko（用于失败回滚）
if [ -f "$KO" ]; then
  BK="/root/zt9612.ko.bak-$(date +%Y%m%d-%H%M%S)"
  cp -f "$KO" "$BK" && say "旧 ko 已备份: $BK"
fi

# 5) 安装 ko + depmod
install -D -m644 "$DRV/zt9612.ko" "$KO" || die "安装 ko 失败"
depmod -a "$KVER" || say "WARN: depmod 返回非 0"

# 6) udev 光盘模式自动切换规则（350b:f179 → eject）
RULES="$HERE/99-zt9612-autoswitch.rules"
if [ -f "$RULES" ]; then
  install -m644 "$RULES" /etc/udev/rules.d/99-zt9612-autoswitch.rules || say "WARN: udev 规则安装失败"
  command -v udevadm >/dev/null && udevadm control --reload 2>/dev/null
  say "udev eject 规则已安装"
fi
# 解除可能存在的 zt9612 blacklist（旧方案遗留会阻止自动加载）
for f in /etc/modprobe.d/*blacklist*zt9612* /etc/modprobe.d/zt9612-blacklist.conf; do
  [ -f "$f" ] || continue
  if grep -qE '^[[:space:]]*blacklist[[:space:]]+zt9612' "$f"; then
    cp -f "$f" "$f.bak-install-$(date +%H%M%S)"
    sed -i -E 's/^([[:space:]]*blacklist[[:space:]]+zt9612)/#\1/' "$f" && say "已注释 $f 的 blacklist zt9612"
  fi
done
if [ -d /etc/modules-load.d ]; then
  echo zt9612 > /etc/modules-load.d/zt9612.conf 2>/dev/null && say "已写 /etc/modules-load.d/zt9612.conf"
fi

# 7) DKMS 注册（可选；有 dkms 且源码带 dkms.conf 时）
if command -v dkms >/dev/null 2>&1 && [ -f "$SRC/dkms.conf" ]; then
  VER=$(grep -m1 '^PACKAGE_VERSION' "$SRC/dkms.conf" | cut -d= -f2 | tr -d '" ')
  NAME=$(grep -m1 '^PACKAGE_NAME' "$SRC/dkms.conf" | cut -d= -f2 | tr -d '" ')
  VER=${VER:-0.3.4-vht}; NAME=${NAME:-zt9612}
  if [ -d /usr/src/$NAME-$VER ]; then dkms remove -m $NAME -v $VER --all >/dev/null 2>&1; rm -rf /usr/src/$NAME-$VER; fi
  mkdir -p /usr/src/$NAME-$VER && cp -r "$SRC"/. /usr/src/$NAME-$VER/ 2>/dev/null
  if dkms add -m $NAME -v $VER >/dev/null 2>&1 && dkms build -m $NAME -v $VER >/dev/null 2>&1 && dkms install -m $NAME -v $VER >/dev/null 2>&1; then
    say "DKMS 注册完成: $NAME/$VER"
  else
    say "WARN: DKMS 注册失败（忽略；手动 ko 已安装可用）"
    dkms remove -m $NAME -v $VER --all >/dev/null 2>&1
    rm -rf /usr/src/$NAME-$VER
  fi
elif [ -f "$SRC/dkms.conf" ]; then
  say "未检测到 dkms 工具，跳过 DKMS 注册（手动 ko 已安装）"
fi

# 8) initramfs 加速：装「仅 initrd 生效」的 udev 规则 + 重建 initramfs
#    规则只在 initrd 阶段把 350b:f179(光盘模式) 的 MODALIAS 清空，阻止 initrd 的 udev 加载
#    usb-storage（假 CD-ROM 的 SCSI 超时/USB 复位会把 dracut-initqueue 拖住约 43 s）；
#    真实系统该规则不生效（/usr/lib/initrd-release 不存在）。
RULES_IR="$HERE/50-zt9612-initrd.rules"
if [ -f "$RULES_IR" ]; then
  if install -m644 "$RULES_IR" /etc/udev/rules.d/50-zt9612-initrd.rules; then
    say "已安装 /etc/udev/rules.d/50-zt9612-initrd.rules（仅 initrd 生效）"
    if [ -d /etc/dracut.conf.d ] && ! grep -qs '50-zt9612-initrd.rules' /etc/dracut.conf.d/*.conf; then
      echo 'install_items+=" /etc/udev/rules.d/50-zt9612-initrd.rules "' > /etc/dracut.conf.d/99-zt9612-initrd.conf \
        && say "已写 /etc/dracut.conf.d/99-zt9612-initrd.conf"
    fi
    if command -v dracut >/dev/null 2>&1; then
      IIMG="/boot/initramfs-$KVER.img"
      if [ -f "$IIMG" ]; then
        IRBK="${IIMG}.pre-zt9612-$(date +%Y%m%d-%H%M%S)"
        if cp -a "$IIMG" "$IRBK"; then
          say "initramfs 已备份: $IRBK"
          if dracut --force --kver "$KVER" >/dev/null 2>&1; then
            say "initramfs 已重建（包含 initrd-only 跳过规则）"
          else
            cp -a "$IRBK" "$IIMG" && say "WARN: initramfs 重建失败，已恢复原镜像 $IRBK"
          fi
        else
          say "WARN: initramfs 备份失败，跳过重建"
        fi
      fi
    else
      say "未检测到 dracut，跳过 initramfs 重建（可手动执行 dracut -f 让开机加速规则生效）"
    fi
  else
    say "WARN: 安装 50-zt9612-initrd.rules 失败（initrd 加速规则未生效）"
  fi
fi

say "安装完成。重载：modprobe -r zt9612; modprobe zt9612"
say "提示：请把网卡直插主板 USB 口，勿经无源 hub（hub 口实测 1~2 分钟断连循环）。"
exit 0