#!/usr/bin/env bash
# install.sh —— 把本产品装到手机上（PC 侧运行，需要 adb）
#
# 用法：
#   ./install.sh                   # 自动挑唯一在线设备
#   ./install.sh -s SERIAL         # 指定设备
#   ./install.sh -s SERIAL --with-qemu   # 顺带推送 QEMU（体积大）
#   ./install.sh -s SERIAL --uninstall   # 卸载
#
# 设计：只往 /data/local/tmp/xaga-vm/ 这一个目录写，卸载 = 删这一个目录。
set -euo pipefail

ADB="${ADB:-adb}"
SERIAL=""
WITH_QEMU=0
UNINSTALL=0
DEST=/data/local/tmp/xaga-vm

while [ $# -gt 0 ]; do
    case "$1" in
        -s|--serial) SERIAL="$2"; shift 2 ;;
        --with-qemu) WITH_QEMU=1; shift ;;
        --uninstall) UNINSTALL=1; shift ;;
        -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
        *) echo "unknown arg: $1"; exit 1 ;;
    esac
done

say() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[ERROR]\033[0m %s\n' "$*" >&2; exit 1; }

# ---------- 选设备 ----------
if [ -z "$SERIAL" ]; then
    mapfile -t DEV < <("$ADB" devices | awk 'NR>1 && $2=="device"{print $1}')
    [ "${#DEV[@]}" -eq 0 ] && die "没有在线设备。先连 adb 或传 -s SERIAL"
    [ "${#DEV[@]}" -gt 1 ] && { printf '多台设备，请用 -s 指定：\n'; printf '  %s\n' "${DEV[@]}"; exit 1; }
    SERIAL="${DEV[0]}"
fi
say "设备: $SERIAL"
"$ADB" -s "$SERIAL" get-state >/dev/null 2>&1 || die "设备 $SERIAL 不可用"

SDK=$("$ADB" -s "$SERIAL" shell getprop ro.build.version.sdk | tr -d '\r')
[ -n "$SDK" ] || die "读不到 SDK 版本"
[ "$SDK" -ge 30 ] 2>/dev/null || die "需要 Android 11+ (SDK 30+)，当前 $SDK"

# ---------- 卸载 ----------
if [ "$UNINSTALL" -eq 1 ]; then
    say "卸载：删除 $DEST"
    "$ADB" -s "$SERIAL" shell "su -c 'pkill -f xaga-vm 2>/dev/null; rm -rf $DEST'" 2>/dev/null \
      || "$ADB" -s "$SERIAL" shell "rm -rf $DEST"
    say "已卸载"
    exit 0
fi

# ---------- 推脚本 ----------
HERE=$(cd "$(dirname "$0")" && pwd)
say "推送脚本到 $DEST"
"$ADB" -s "$SERIAL" shell "mkdir -p $DEST" 2>/dev/null || true
for f in detect-device.sh run-vm.sh atlasvm-baseline.sh; do
    [ -f "$HERE/$f" ] || { echo "skip missing $f"; continue; }
    "$ADB" -s "$SERIAL" push "$HERE/$f" "$DEST/$f" >/dev/null
    # 统一换行，避免 CRLF 让 sh 报 "not found"
    "$ADB" -s "$SERIAL" shell "sed -i 's/\\r$//' $DEST/$f 2>/dev/null; chmod 755 $DEST/$f" 2>/dev/null || true
    echo "  ok $f"
done

# ---------- 可选：QEMU ----------
if [ "$WITH_QEMU" -eq 1 ]; then
    QSRC="${QEMU_SRC:-}"
    if [ -z "$QSRC" ]; then
        for c in "$HERE/qemu-a64/qemu-system-aarch64" "$HERE/../qemu-a64/qemu-system-aarch64"; do
            [ -x "$c" ] && { QSRC="$c"; break; }
        done
    fi
    if [ -n "$QSRC" ] && [ -x "$QSRC" ]; then
        QDIR=$(dirname "$QSRC")
        say "推送 QEMU（$QDIR）"
        "$ADB" -s "$SERIAL" shell "mkdir -p $DEST/qemu" >/dev/null
        "$ADB" -s "$SERIAL" push "$QSRC" "$DEST/qemu/qemu-system-aarch64" >/dev/null
        [ -d "$QDIR/share" ] && "$ADB" -s "$SERIAL" push "$QDIR/share" "$DEST/qemu/" >/dev/null
        "$ADB" -s "$SERIAL" shell "chmod 755 $DEST/qemu/qemu-system-aarch64"
        echo "  ok qemu"
    else
        echo "  [跳过] 没找到 QEMU 二进制，用 QEMU_SRC=/path/to/qemu-system-aarch64 指定"
    fi
fi

# ---------- 跑探测 ----------
say "探测设备能力"
"$ADB" -s "$SERIAL" shell "sh $DEST/detect-device.sh" >/dev/null 2>&1 || true
"$ADB" -s "$SERIAL" shell "cat $DEST/device-cap.txt" 2>/dev/null | tr -d '\r' | sed 's/^/  /' || true

# ---------- 结论 ----------
ACC=$("$ADB" -s "$SERIAL" shell "grep '^RECOMMEND_ACCEL=' $DEST/device-cap.txt" 2>/dev/null | cut -d= -f2 | tr -d '\r')
GPU=$("$ADB" -s "$SERIAL" shell "grep '^RECOMMEND_GPU=' $DEST/device-cap.txt" 2>/dev/null | cut -d= -f2 | tr -d '\r')

echo
say "安装完成"
echo "  安装目录 : $DEST"
echo "  加速建议 : ${ACC:-?}"
echo "  GPU 建议 : ${GPU:-?}"
echo
echo "下一步："
echo "  1) 准备 Windows 磁盘镜像，推到 $DEST/vm/win11.raw"
echo "  2) 启动："
echo "       adb -s $SERIAL shell su -c 'VM_DISK=$DEST/vm/win11.raw sh $DEST/run-vm.sh'"
echo "  3) 连 VNC：adb -s $SERIAL forward tcp:5900 tcp:5900 然后连 127.0.0.1:5900"
echo "  4) 卸载：$0 -s $SERIAL --uninstall"
