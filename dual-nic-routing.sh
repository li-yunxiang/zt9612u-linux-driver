#!/bin/bash
# dual-nic-routing.sh — 可选：同子网双网卡（内置 Wi-Fi + ZT9612U）共存时的 ARP/路由修正
# 单网卡用户不需要运行。
# 按驱动名（zt9612）动态找 ZT 接口，动态取两个接口的 IPv4，不写死接口名/IP/MAC。
set -u
find_zt() {
  for p in /sys/class/net/*; do
    [ -e "$p/device/driver" ] || continue
    drv=$(basename "$(readlink -f "$p/device/driver" 2>/dev/null)" 2>/dev/null)
    [ "$drv" = "zt9612" ] && { basename "$p"; return; }
  done
}
ZT="${ZT_IF:-$(find_zt)}"
[ -n "$ZT" ] || { echo "dual-nic: zt9612 interface not found (is the driver loaded and the device connected?)"; exit 1; }
ZT_IP=$(ip -o -4 addr show dev "$ZT" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
[ -n "$ZT_IP" ] || { echo "dual-nic: iface $ZT has no IPv4 (DHCP/assoc not ready)"; exit 1; }
SUBNET=$(ip route show dev "$ZT" 2>/dev/null | awk '$1 ~ /\// && $1 != "default" {print $1; exit}')
[ -n "$SUBNET" ] || SUBNET=$(echo "$ZT_IP" | awk -F. '{print $1"."$2"."$3".0/24"}')
PFX=$(echo "$ZT_IP" | cut -d. -f1-3)
OTHER=""
for i in $(ls /sys/class/net); do
  [ "$i" = "$ZT" ] && continue
  ip -o -4 addr show dev "$i" 2>/dev/null | grep -q "inet ${PFX}\." && { OTHER="$i"; break; }
done
echo "dual-nic: ZT=$ZT ip=$ZT_IP  OTHER=${OTHER:-<none>}  subnet=$SUBNET"
# 1) ARP 防串答（两个接口同子网时互相应答对方 IP 的 ARP）
/usr/sbin/sysctl -q -w net.ipv4.conf.all.arp_ignore=1 net.ipv4.conf.all.arp_announce=2
for f in "$ZT" $OTHER; do
  [ -n "$f" ] || continue
  /usr/sbin/sysctl -q -w net.ipv4.conf.$f.arp_ignore=1 net.ipv4.conf.$f.arp_announce=2
done
# 2) 宽松回程 (rp_filter=2)：允许从另一接口回包
/usr/sbin/sysctl -q -w net.ipv4.conf.all.rp_filter=2
for f in "$ZT" $OTHER; do
  [ -n "$f" ] || continue
  /usr/sbin/sysctl -q -w net.ipv4.conf.$f.rp_filter=2
done
# 3) ZT 子网路由降到 metric 700（默认路由/网关仍走另一网卡 600 段），并删它自动生成的 metric0 路由
/usr/sbin/ip route replace "$SUBNET" dev "$ZT" proto kernel scope link src "$ZT_IP" metric 700
/usr/sbin/ip route del "$SUBNET" dev "$ZT" 2>/dev/null || true
# 4) 策略路由：源 = ZT_IP 的流量走 table 200（只有这个子网）
/usr/sbin/ip route replace table 200 "$SUBNET" dev "$ZT" proto kernel scope link src "$ZT_IP"
/usr/sbin/ip rule show | grep -q "from $ZT_IP lookup 200" || /usr/sbin/ip rule add pref 1000 from "$ZT_IP" lookup 200
echo "dual-nic: done. rule: $(ip rule show | grep "from $ZT_IP" | head -1)"
echo "routes: $(ip route show dev $ZT | tr '\n' '|')"
exit 0