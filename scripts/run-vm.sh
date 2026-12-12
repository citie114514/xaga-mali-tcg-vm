#!/system/bin/sh
# run-vm.sh —— 一键启动 Windows 虚拟机
#
# 「开箱即用」的主入口。读取 detect-device.sh 的探测结果，
# 自动选加速方式（KVM / TCG）与 GPU 路线，然后启动。
#
# 用法：
#   adb push run-vm.sh /data/local/tmp/
#   adb shell su -c 'sh /data/local/tmp/run-vm.sh'
#
# 环境变量（都可覆盖）：
#   VM_DISK      磁盘镜像路径
#   VM_MEM       内存 MB（默认按设备总内存自动算）
#   VM_CORES     CPU 核数（默认按设备核数减 2）
#   VM_ACCEL     kvm | tcg | auto（默认 auto）
#   VM_GPU       venus | gl | none | auto（默认 auto）
#   VM_DISPLAY   vnc | none（默认 vnc）

set -u

# 自定位：脚本可能放在 /data/local/tmp/ 或 /data/local/tmp/xaga-vm/
SELF_DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd) || SELF_DIR=/data/local/tmp
CAP="$SELF_DIR/device-cap.txt"
D=/data/local/tmp
# VM_DIR 可用环境变量覆盖（镜像放在哪）
V="${VM_DIR:-$SELF_DIR/vm}"

# ---------- 读探测结果 ----------
if [ ! -f "$CAP" ]; then
  echo "未找到设备能力文件，先运行 detect-device.sh"
  sh "$(dirname "$0")/detect-device.sh" >/dev/null 2>&1
fi

getcap() {
  [ -f "$CAP" ] || { echo ""; return; }
  sed -n "s/^$1=//p" "$CAP" | head -1
}

MODEL=$(getcap MODEL)
CORES_HW=$(getcap CORES)
MEM_TOTAL=$(getcap MEM_TOTAL_MB)
HAS_KVM=$(getcap HAS_KVM)
IS_ROOT=$(getcap IS_ROOT)
HAS_UDMABUF=$(getcap HAS_UDMABUF)
HEAP_CACHED=$(getcap HEAP_CACHED)
HEAP_COHERENT=$(getcap HEAP_COHERENT)
VULKAN_LIB=$(getcap VULKAN_LIB)
REC_ACCEL=$(getcap RECOMMEND_ACCEL)

echo "=========================================="
echo " 设备: ${MODEL:-未知}"
echo " 核数: ${CORES_HW:-?}   内存: ${MEM_TOTAL:-?} MB"
echo " KVM : ${HAS_KVM:-?}   udmabuf: ${HAS_UDMABUF:-?}"
echo "=========================================="

# ---------- 自动决定参数 ----------
# 内存：留 2GB 给宿主，最少 1GB，最多 4GB
if [ -z "${VM_MEM:-}" ]; then
  if [ -n "$MEM_TOTAL" ] && [ "$MEM_TOTAL" -gt 0 ] 2>/dev/null; then
    VM_MEM=$(( MEM_TOTAL - 2048 ))
    [ "$VM_MEM" -lt 1024 ] && VM_MEM=1024
    [ "$VM_MEM" -gt 4096 ] && VM_MEM=4096
  else
    VM_MEM=1024
  fi
fi

# 核数：留 2 核给宿主
if [ -z "${VM_CORES:-}" ]; then
  VM_CORES=$(( ${CORES_HW:-4} - 2 ))
  [ "$VM_CORES" -lt 1 ] && VM_CORES=1
fi

# 加速方式
if [ -z "${VM_ACCEL:-}" ] || [ "$VM_ACCEL" = "auto" ]; then
  if [ "$HAS_KVM" = "yes" ] && [ "$IS_ROOT" = "yes" ]; then
    VM_ACCEL=kvm
  else
    VM_ACCEL=tcg
  fi
fi

# GPU 路线
if [ -z "${VM_GPU:-}" ] || [ "$VM_GPU" = "auto" ]; then
  if [ "$HAS_UDMABUF" = "yes" ] && [ -n "$HEAP_COHERENT" ]; then
    VM_GPU=venus
  elif [ -n "$VULKAN_LIB" ]; then
    VM_GPU=gl
  else
    VM_GPU=none
  fi
fi

echo ""
echo "启动参数："
echo "  内存  : ${VM_MEM} MB"
echo "  核数  : ${VM_CORES}"
echo "  加速  : ${VM_ACCEL}"
echo "  GPU   : ${VM_GPU}"
echo ""

# ---------- 磁盘 ----------
DISK="${VM_DISK:-}"
if [ -z "$DISK" ]; then
  # 自动找：只认大文件（>256MB），避免把 seed.img / vars 这类小盘当系统盘。
  # 注意：mksh 下 [ "$sz" -gt N ] 对超大数字会失败，统一用 awk 比较。
  for p in "$V"/*.raw "$V"/*.img "$V"/*.qcow2 "$D"/*.raw "$D"/*.img; do
    [ -f "$p" ] || continue
    sz=$(wc -c < "$p" 2>/dev/null | tr -d ' ')
    [ -z "$sz" ] && continue
    big=$(echo "$sz" | awk '{print ($1 > 268435456) ? "yes" : "no"}')
    [ "$big" = "yes" ] && { DISK="$p"; break; }
  done
fi
if [ -z "$DISK" ] || [ ! -f "$DISK" ]; then
  echo "错误：找不到磁盘镜像（需要 >256MB）"
  echo "请指定 VM_DISK=/path/to/disk.raw"
  exit 1
fi
echo "磁盘: $DISK"

# ---------- 找 QEMU ----------
QEMU=""
for p in "$SELF_DIR/qemu/qemu-system-aarch64" \
         "$D/qemu-a64/qemu-system-aarch64" \
         "$D/qemu-x86/qemu-system-x86_64" \
         "$D/qemu/qemu-system-aarch64"; do
  [ -x "$p" ] && { QEMU="$p"; break; }
done
if [ -z "$QEMU" ]; then
  echo "错误：找不到 QEMU"
  exit 1
fi
QDIR=$(dirname "$QEMU")
echo "QEMU: $QEMU"

# ---------- 清理旧进程 ----------
for p in $(pidof qemu-system-aarch64) $(pidof qemu-system-x86_64); do
  kill -9 "$p" 2>/dev/null
done
sleep 1

mkdir -p "$V"

# ---------- 组装参数 ----------
ACCEL_ARG=""
if [ "$VM_ACCEL" = "kvm" ]; then
  ACCEL_ARG="-accel kvm -cpu host"
else
  # AtlasVM 验证过的 TCG 参数
  ACCEL_ARG="-accel tcg,thread=multi,split-wx=off,tlb-initial-entries=1024"
fi

GPU_ARGS=""
case "$VM_GPU" in
  venus)
    GPU_ARGS="-device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M,romfile="
    export QEMU_VENUS_NO_VREND=1
    ;;
  gl)
    GPU_ARGS="-device virtio-gpu-gl-pci,romfile="
    ;;
  *)
    GPU_ARGS="-device virtio-gpu-pci,romfile="
    ;;
esac

DISP_ARGS="-display none"
if [ "${VM_DISPLAY:-vnc}" = "vnc" ]; then
  DISP_ARGS="-display none -vnc :0,password=off"
fi

LOG=$V/vm.log
rm -f "$LOG"

cd "$QDIR" || exit 1
export LD_LIBRARY_PATH="$QDIR:$QDIR/lib:$D/venus2"

echo ""
echo "启动中..."

setsid "$QEMU" \
  -name xaga-vm \
  -machine virt \
  -smp "$VM_CORES" \
  -m "$VM_MEM" \
  $ACCEL_ARG \
  -drive if=none,file="$DISK",format=raw,id=hd0,cache=unsafe \
  -device virtio-blk-pci,drive=hd0,romfile= \
  $GPU_ARGS \
  $DISP_ARGS \
  -netdev user,id=n0,hostfwd=tcp::2222-:22,dns=223.5.5.5 \
  -device virtio-net-pci,netdev=n0,romfile= \
  -serial file:"$LOG" \
  -monitor tcp:127.0.0.1:4444,server=on,wait=off \
  </dev/null >"$V/qemu.err" 2>&1 &

sleep 5

echo ""
echo "=========================================="
echo " 已启动"
echo "=========================================="
ps -A 2>/dev/null | grep -E "qemu-system" | grep -v grep
echo ""
echo "串口日志: $LOG"
echo "QEMU 错误: $V/qemu.err"
echo "VNC      : 127.0.0.1:5900（需 adb forward tcp:5900 tcp:5900）"
echo "SSH      : 127.0.0.1:2222（需 adb forward tcp:2222 tcp:2222）"
echo ""
echo "--- QEMU 错误（前 15 行）---"
head -15 "$V/qemu.err" 2>/dev/null
