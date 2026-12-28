#!/usr/bin/env python3
"""
gen_settings.py - 从 rwnx_settings.ini 生成 zt9612_settings.bin (212 字节)
================================================================================
依据：usbwifi_ndis650.sys 的 zt_ini_file_parse 解析项 + ini 键名顺序
      （sys_ascii.txt 第 9745-9796 行解析顺序 + rwnx_settings.ini 键名）

警告：212 字节精确偏移为推测，需与 Windows 驱动实际生成的块对比验证。
      建议用 USBPcap 抓取 Windows 下固件下载时的 settings 块写入，
      与本脚本生成的文件逐字节对比，修正偏移后定稿。

用法：
  python3 gen_settings.py [ini_path] [output_path]
  默认：rwnx_settings.ini -> zt9612_settings.bin

安装到固件目录：
  sudo cp zt9612_settings.bin /lib/firmware/
  sudo modprobe -r zt9612 && sudo modprobe zt9612
"""
import struct
import sys


def parse_ini(path):
    """简易 INI 解析器（支持 # 和 ; 注释）"""
    sections = {}
    current = None
    with open(path, 'r', encoding='utf-8') as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith('#') or line.startswith(';'):
                continue
            if line.startswith('[') and line.endswith(']'):
                current = line[1:-1].strip().lower()
                sections[current] = {}
            elif '=' in line and current is not None:
                key, val = line.split('=', 1)
                sections[current][key.strip().lower()] = val.strip()
    return sections


def gen_settings(ini_path, out_path):
    sections = parse_ini(ini_path)

    def get(sec, key, default='0'):
        return sections.get(sec, {}).get(key, default)

    def get_int(sec, key, default=0):
        v = get(sec, key, str(default))
        try:
            if v.lower().startswith('0x'):
                return int(v, 16)
            return int(v)
        except ValueError:
            return default

    buf = bytearray(212)  # 212 字节，与社区驱动 zt9612_settings.bin 一致

    # ---- [common] ----
    # 缺省为全 0 占位（不内置任何具体网卡 MAC）；INI 里提供 [common] mac_addr 时以 INI 为准
    mac_str = get('common', 'mac_addr', '00:00:00:00:00:00')
    try:
        mac_bytes = bytes(int(b, 16) for b in mac_str.split(':'))
        if len(mac_bytes) == 6:
            buf[0:6] = mac_bytes
    except (ValueError, AttributeError):
        pass
    buf[6] = get_int('common', 'usb3_0', 0)

    # ---- [platform] ----
    buf[7] = get_int('platform', 'gpio_led_mode', 1)
    buf[8] = get_int('platform', 'cldo_vout_norm_mode', 0)
    buf[9] = get_int('platform', 'cldo_vout_high_mode', 0)
    buf[10] = get_int('platform', 'dis_hif_speed_down', 0)
    buf[11:13] = struct.pack('<H', get_int('platform', 'u3_tx_deemph', 0x118))

    # ---- [business_wifi] ----
    buf[13] = get_int('business_wifi', 'country_code', 0) & 0xFF
    buf[14] = get_int('business_wifi', 'fair_trx', 1)
    buf[15] = get_int('business_wifi', 'narrow_band_support', 0)
    buf[16:18] = struct.pack('<H', get_int('business_wifi', 'tpc_code', 40))

    # ---- [debug] ---- 默认全 0（buf 已初始化为 0）
    # buf[18:24] = dbg_log_on, trace_switch, edca_bk/be/vi/vo (全 0)

    # ---- 射频校准项（ini 未启用，全默认 0）----
    # buf[24:212] = xtal_offset, xtal_temp_threshold, dbb_code_2g/5g,
    #               txlpf_code_2g/5g, txlpf_code_low_temp_2g/5g, dbb_offset
    # 全部保持 0（ini 中这些项被注释，驱动用默认值）

    with open(out_path, 'wb') as f:
        f.write(buf)

    print("Generated %s (%d bytes)" % (out_path, len(buf)))
    print("  MAC       = %s" % mac_bytes.hex())
    print("  USB3_0    = %d" % buf[6])
    print("  gpio_led  = %d" % buf[7])
    print("  country   = 0x%02x" % buf[13])
    print("  fair_trx  = %d" % buf[14])
    print("  tpc_code  = %d" % struct.unpack_from('<H', buf, 16)[0])
    print()
    print("WARNING: 212-byte layout is speculative.")
    print("Verify against Windows driver's actual settings block via USB capture.")


if __name__ == '__main__':
    ini = sys.argv[1] if len(sys.argv) > 1 else 'rwnx_settings.ini'
    out = sys.argv[2] if len(sys.argv) > 2 else 'zt9612_settings.bin'
    gen_settings(ini, out)
