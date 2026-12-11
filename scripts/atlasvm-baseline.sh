#!/system/bin/sh
# atlasvm-baseline.sh
#
# 复现 AtlasVM 的 TCG 启动参数（从 APK 的 DEX 还原）。
# 用途：作为 TCG 性能调优的**基线**，而不是从默认参数盲试。
#
# 与 AtlasVM 原版的差异（重要）：
#   1. 去掉了自造的 `asus-z170-a` 机型名 → 用标准 q35
#   2. 去掉了自造的 `nvidia-gtx-1060` 设备 → 用 virtio-gpu（Mali 路线需要）
#   3. 去掉了 D-Bus 音频（Android 侧依赖，VM 里用不到）
#   4. 加了串口日志与 monitor，方便调试
#
# 用法：
#   adb push atlasvm-baseline.sh /data/local/tmp/
#   adb shell su -c 'sh /data/local/tmp/atlasvm-baseline.sh [磁盘路径]'
#
# 参数：
#   $1  磁盘镜像路径（默认 /data/local/tmp/vm/win11-x86.raw）
#   $2  内存 MB（默认 1024，与 AtlasVM 一致）
#   $3  核数（默认 6，与 AtlasVM 一致）

DISK="${1:-/data/local/tmp/vm/win11-x86.raw}"
MEM="${2:-1024}"
CORES="${3:-6}"

D=/data/local/tmp
Q=$D/qemu-x86
V=$D/vm
LOG=$V/tcg-baseline.log

# ---------- 前置检查 ----------
[ -f "$DISK" ] || { echo "磁盘不存在: $DISK"; exit 1; }
[ -x "$Q/qemu-system-x86_64" ] || { echo "QEMU 不存在: $Q/qemu-system-x86_64"; exit 1; }

mkdir -p "$V"

# ---------- 清理旧进程 ----------
for p in $(pidof qemu-system-x86_64); do kill -9 "$p" 2>/dev/null; done
sleep 2
rm -f "$LOG" "$V/qtcg.log"

cd "$Q" || exit 1
export LD_LIBRARY_PATH="$Q:$Q/lib"

# ---------- AtlasVM 的 TCG 参数 ----------
# 关键三项（从 DEX 还原，见 docs/01-atlasvm-analysis.md §3.4）：
#   thread=multi          多线程 TCG
#   split-wx=off          不分离可写/可执行页（性能取向）
#   tlb-initial-entries   地址翻译缓存初始条目
TCG_OPTS="tcg,thread=multi,split-wx=off,tlb-initial-entries=1024"

setsid ./qemu-system-x86_64 \
  -name tcg-baseline \
  -machine q35,vmport=on,usb=on \
  -cpu Skylake-Client \
  -m "$MEM" \
  -smp "$CORES,cores=$CORES,threads=1,sockets=1" \
  -accel "$TCG_OPTS" \
  -drive if=none,file="$DISK",format=raw,id=hd0,cache=unsafe \
  -device virtio-blk-pci,drive=hd0,romfile= \
  -vga none \
  -device virtio-gpu-pci,romfile= \
  -netdev user,id=net0,hostfwd=tcp::2222-:22 \
  -device virtio-net-pci,netdev=net0,romfile= \
  -serial file:"$LOG" \
  -monitor tcp:127.0.0.1:4444,server=on,wait=off \
  -display none \
  </dev/null >"$V/qtcg.log" 2>&1 &

sleep 5

echo "=== 已启动 ==="
echo "磁盘    : $DISK"
echo "内存    : ${MEM} MB"
echo "核数    : $CORES"
echo "TCG     : $TCG_OPTS"
echo "CPU     : Skylake-Client"
echo "串口日志: $LOG"
echo "monitor : 127.0.0.1:4444"
echo ""
echo "--- 进程 ---"
ps -A 2>/dev/null | grep qemu-system-x86_64 | grep -v grep
echo ""
echo "--- QEMU stderr（前 20 行）---"
head -20 "$V/qtcg.log" 2>/dev/null
echo ""
echo "--- 串口日志（前 10 行）---"
head -10 "$LOG" 2>/dev/null
