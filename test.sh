#!/bin/bash
# ============================================================================
# test.sh - ZT9612U 驱动验证脚本
#
# 输出: iw link 协商速率 / 扫描结果 / iperf3 吞吐 / dmesg 关键日志
# 汇总成报告，可直接贴回给开发者迭代
#
# 用法:
#   ./test.sh              # 仅本地测试（扫描/link/dmesg）
#   ./test.sh 1.2.3.4     # 含 iperf3 吞吐测试（IP 为对端服务器）
#   ./test.sh 1.2.3.4 5   # iperf3 持续 5 秒（默认 10）
# ============================================================================
set -uo pipefail

IPERF3_SERVER="${1:-}"
IPERF3_DURATION="${2:-10}"

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; CYAN='\033[0;36m'; NC='\033[0m'
hr()   { echo -e "${CYAN}=== $* ===${NC}"; }
ok()   { echo -e "${GREEN}[PASS]${NC} $*"; }
fail() { echo -e "${RED}[FAIL]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }

REPORT="zt9612-test-report-$(date +%Y%m%d-%H%M%S).txt"
exec > >(tee "$REPORT") 2>&1

echo "=========================================="
echo " ZT9612U 驱动验证报告"
echo " 时间: $(date '+%Y-%m-%d %H:%M:%S')"
echo " 内核: $(uname -r)"
echo "=========================================="
echo ""

# --- 自动检测接口和 phy（问题4: 不写死 wlan0/phy0）---
IFACE=""
PHY=""
for devpath in /sys/class/net/*; do
    devname=$(basename "$devpath")
    driver=$(readlink "$devpath/device/driver" 2>/dev/null || true)
    case "$driver" in
        *zt9612*) IFACE="$devname"; break ;;
    esac
done

# 备用检测：iw dev 里找驱动
if [ -z "$IFACE" ]; then
    IFACE=$(iw dev 2>/dev/null | grep "Interface" | awk '{print $2}' | head -1)
fi

if [ -z "$IFACE" ]; then
    warn "未找到 zt9612 接口，脚本部分测试将跳过"
    IFACE="wlan0"  # 回退，后续命令会容错
fi

# 自动检测 phy 编号
PHY=""
for p in /sys/class/ieee80211/*; do
    phyname=$(basename "$p")
    # 不用 `iw ... | grep -q`：脚本开了 pipefail，grep -q 提前退出会让 iw 吃 SIGPIPE → 误判
    phyinfo=$(iw phy "$phyname" info 2>/dev/null || true)
    case "$phyinfo" in
        *zt9612*) PHY="$phyname"; break ;;
    esac
done

# 备用：按接口名反查 phy
if [ -z "$PHY" ] && [ -n "$IFACE" ] && [ "$IFACE" != "wlan0" ]; then
    PHY=$(iw dev "$IFACE" info 2>/dev/null | grep "wiphy" | awk '{print $2}')
fi

if [ -z "$PHY" ]; then
    PHY="phy0"  # 回退
fi

echo "检测到接口: $IFACE"
echo "检测到 phy:  $PHY"
echo ""

# --- 辅助函数：容错 grep（问题4: set -e 下 grep 无匹配会退出）---
safe_grep() { grep "$@" 2>/dev/null || true; }
safe_grep_count() { local n; n=$(grep "$@" 2>/dev/null | wc -l); echo "${n:-0}"; }

# --- 基本信息 ---
hr "1. 基本信息"
echo "主机名: $(hostname)"
echo "内核:   $(uname -r)"
echo "驱动:   $(modinfo zt9612 2>/dev/null | grep -E '^(name|version|description)' | head -3 | tr '\n' ' ' || echo 'N/A')"
echo "接口:   $IFACE $(ip addr show "$IFACE" 2>/dev/null | grep 'inet ' | awk '{print $2}' || echo '未连接')"
echo ""

# --- 模块参数 ---
hr "2. 模块参数（当前生效值）"
for param in vht_cap_en he_cap_en ht_cap_2g_en ht_cap_enable ht_width40 \
             scan_probe ampdu_en sta_add_en key_en sta_add_fmt \
             do_init do_boot tx_prep tx_staidx pre_assoc_en vendor_tmpl \
             hw_iv_gen hw_mic_pad hw_rx_dec tx_class_en key_grp_b2 ba_add_fmt; do
    val=$(cat /sys/module/zt9612/parameters/$param 2>/dev/null || echo "N/A")
    printf "  %-16s = %s\n" "$param" "$val"
done
echo ""
echo "--- 第10轮硬件加密路径计数（debugfs，key_en=1 时有意义）---"
for f in tx_mic_pad tx_mic_pad_fail rx_hw_dec; do
    printf "  %-16s = %s\n" "$f" "$(cat /sys/kernel/debug/zt9612/$f 2>/dev/null || echo N/A)"
done
echo ""
echo "--- 密钥协商方式（判断是否 WPA2/RSN：wpa_cli 可用时）---"
if command -v wpa_cli >/dev/null 2>&1; then
    wpa_cli -i "$IFACE" status 2>/dev/null | grep -E "^(wpa_state|key_mgmt|pairwise_cipher|group_cipher|proto)=" || warn "wpa_cli status 无输出（可能由 NetworkManager 托管）"
fi
nmcli -t -f GENERAL.CONNECTION,ACTIVE device show "$IFACE" 2>/dev/null | head -5 || true
echo ""

# --- VHT/HT cap 检查 ---
hr "3. 无线能力（iw phy）"
iw phy "$PHY" info 2>/dev/null | safe_grep -A2 -E "VHT|HT|HE|capabilities" | head -30 || warn "iw phy 不可用"
echo ""

# --- 信道表 ---
hr "4. 信道表"
echo "2.4GHz 信道数: $(iw phy "$PHY" info 2>/dev/null | safe_grep -c 'MHz.*\[.*\]$' || echo 'N/A')"
echo "5GHz 信道数:  $(iw phy "$PHY" info 2>/dev/null | safe_grep 'MHz' | safe_grep -c '5[0-9][0-9][0-9]' || echo 'N/A')"
echo ""

# --- 扫描测试 ---
hr "5. 扫描测试"
echo "触发扫描（双频）..."
SCAN_FILE="/tmp/zt9612-scan-$$.txt"
iw dev "$IFACE" scan > "$SCAN_FILE" 2>&1 || warn "扫描失败"
sleep 2

SSID_COUNT=$(safe_grep_count "SSID:" "$SCAN_FILE")
SSID_24G=$(safe_grep -B20 "SSID:" "$SCAN_FILE" 2>/dev/null | safe_grep_count "2412\|2417\|2422\|2427\|2432\|2437\|2442\|2447\|2452\|2457\|2462\|2467\|2472\|2484")
SSID_5G=$(safe_grep -B20 "SSID:" "$SCAN_FILE" 2>/dev/null | safe_grep_count "5180\|5200\|5220\|5240\|5260\|5280\|5500\|5520\|5540\|5560\|5580\|5600\|5620\|5640\|5660\|5680\|5700\|5720\|5745\|5765\|5785\|5805\|5825")

echo "扫描结果: $SSID_COUNT 个 SSID"
echo "  2.4GHz BSS: $SSID_24G"
echo "  5GHz  BSS: $SSID_5G"
echo ""

if [ "${SSID_5G:-0}" -gt 0 ] 2>/dev/null; then
    ok "5GHz 扫描成功（找到 $SSID_5G 个 BSS）"
else
    fail "5GHz 扫描无结果"
fi

echo ""
echo "扫描日志:"
dmesg | safe_grep -E "scan:|5G信道|beacon|probe" | tail -15
echo ""

# --- 连接状态 ---
hr "6. 连接状态（iw link）"
LINK_FILE="/tmp/zt9612-link-$$.txt"
if iw dev "$IFACE" link > "$LINK_FILE" 2>&1; then
    cat "$LINK_FILE"
    echo ""
    RX_RATE=$(safe_grep "tx bitrate" "$LINK_FILE" | awk '{print $3, $4, $5}')
    SIGNAL=$(safe_grep "signal" "$LINK_FILE" | awk '{print $2}')
    echo "协商速率: ${RX_RATE:-N/A}"
    echo "信号强度: ${SIGNAL:-N/A}"
    echo ""

    if safe_grep -q "VHT" "$LINK_FILE"; then
        ok "已协商 VHT 速率 ✓"
    elif safe_grep -q "HT" "$LINK_FILE"; then
        warn "已协商 HT 速率（未到 VHT）"
    elif safe_grep -q "54 MBit" "$LINK_FILE"; then
        fail "仅 legacy 54 Mbps（未协商 HT/VHT）"
    else
        warn "速率类型未知"
    fi
else
    warn "未连接或无 iw link 输出"
fi
echo ""

# --- iperf3 吞吐 ---
hr "7. iperf3 吞吐测试"
if [ -z "$IPERF3_SERVER" ]; then
    warn "未指定 iperf3 服务器 IP，跳过吞吐测试"
    warn "用法: ./test.sh <服务器IP> [持续秒数]"
elif ! command -v iperf3 >/dev/null 2>&1; then
    warn "未安装 iperf3: sudo dnf install -y iperf3"
else
    echo "服务器: $IPERF3_SERVER  持续: ${IPERF3_DURATION}s"
    echo ""

    echo "--- 下载（服务器 -> 本机）---"
    iperf3 -c "$IPERF3_SERVER" -R -t "$IPERF3_DURATION" -f m 2>&1 | tail -5 || warn "下载测试失败"

    echo ""
    echo "--- 上传（本机 -> 服务器）---"
    iperf3 -c "$IPERF3_SERVER" -t "$IPERF3_DURATION" -f m 2>&1 | tail -5 || warn "上传测试失败"

    echo ""
    echo "--- UDP 下载 ---"
    iperf3 -c "$IPERF3_SERVER" -R -u -b 200M -t "$IPERF3_DURATION" -f m 2>&1 | tail -5 || warn "UDP 测试失败"
fi
echo ""

# --- dmesg 关键日志（问题4: 不清日志）---
hr "8. dmesg 关键日志"
echo "=== 固件加载 ==="
dmesg | safe_grep -E "firmware loaded|M1\+M2|init done|FW is running" | tail -5
echo ""
echo "=== VHT/HT cap ==="
dmesg | safe_grep -E "VHT cap|HT cap|2.4GHz HT" | tail -5
echo ""
echo "=== 扫描统计 ==="
dmesg | safe_grep "scan:" | tail -10
echo ""
echo "=== 异常/错误 ==="
dmesg | safe_grep -iE "error|fail|warn|assert|timeout|disconnect" | safe_grep -i zt9612 | tail -15
echo ""
echo "=== TX/RX 统计 ==="
dmesg | safe_grep -E "tx_frames|rx_frames|tx_legacy|tx_agg" | tail -5
echo ""
echo "=== [诊断] set_key 调用 ==="
dmesg | safe_grep "set_key:" | tail -10
echo ""
echo "=== [诊断] TX 帧详情 ==="
dmesg | safe_grep "tx: len=" | tail -20
echo ""
echo "=== [诊断] TX 路径 ==="
dmesg | safe_grep -E "tx_work:|wake_tx_queue:" | tail -10
echo ""

# --- 汇总 ---
hr "9. 汇总"
echo ""
echo "项目                    状态    详情"
echo "-------------------------------------------"

# 同上：避免 `dmesg | grep -q` 在 pipefail 下的 SIGPIPE 误判，先取到变量再匹配
DMESG_OUT=$(dmesg 2>/dev/null || true)
case "$DMESG_OUT" in
    *"VHT cap"*) echo "VHT cap 声明           PASS    已声明 VHT80 MCS0-9" ;;
    *)           echo "VHT cap 声明           INFO    默认关（vht_cap_en=0，需手动开启）" ;;
esac

if [ "${SSID_5G:-0}" -gt 0 ] 2>/dev/null; then
    echo "5GHz 扫描              PASS    找到 ${SSID_5G} 个 BSS"
else
    echo "5GHz 扫描              FAIL    无 5G BSS"
fi

if safe_grep -q "VHT" "$LINK_FILE" 2>/dev/null; then
    echo "速率协商               PASS    VHT 模式"
elif safe_grep -q "HT" "$LINK_FILE" 2>/dev/null; then
    echo "速率协商               WARN    HT 模式（未到 VHT）"
elif [ -s "$LINK_FILE" ]; then
    echo "速率协商               FAIL    legacy 模式"
else
    echo "速率协商               N/A    未连接"
fi

if iw dev "$IFACE" link >/dev/null 2>&1; then
    GW=$(ip route show default 2>/dev/null | awk '{print $3; exit}')
    if [ -n "${GW:-}" ]; then
        GW_LOSS=$(ping -c 10 -W 2 "$GW" 2>/dev/null | safe_grep "packet loss" | awk -F, '{print $3}' | awk '{print $1}' || echo "N/A")
        echo "网关 ping 丢包($GW)     $GW_LOSS"
    fi
    PING_LOSS=$(ping -c 10 -W 2 8.8.8.8 2>/dev/null | safe_grep "packet loss" | awk -F, '{print $3}' | awk '{print $1}' || echo "N/A")
    echo "外网 ping 丢包(8.8.8.8) $PING_LOSS"
fi

echo ""
echo "=========================================="
echo " 报告已保存: $REPORT"
echo "=========================================="
echo ""
echo "请将 $REPORT 的内容贴回给开发者迭代。"
echo ""
echo "如 5GHz 吞吐仍 < 50 Mbps，下一步排查:"
echo "  1. USBPcap 抓 Windows 下 settings 块 212 字节，与 Linux 对比"
echo "  2. USBPcap 抓 Windows 下 IPC 初始化消息序列，与 Linux diff"
echo "  3. 尝试 he_cap_en=1 + ht_cap_enable=1 + ampdu_en=1"

# 清理临时文件
rm -f "$SCAN_FILE" "$LINK_FILE" 2>/dev/null || true
