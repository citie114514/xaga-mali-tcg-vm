#!/system/bin/sh
# detect-device.sh —— 探测设备能力，决定能否跑、用哪套参数
#
# 「开箱即用」的第一步：不假设设备型号，全部实测。
# 输出一份 key=value，供后续脚本 source。
#
# 用法：
#   adb push detect-device.sh /data/local/tmp/
#   adb shell sh /data/local/tmp/detect-device.sh
#
# 设计原则：只读，不改任何东西。

OUT=/data/local/tmp/device-cap.txt
: > "$OUT"

say() { echo "$@" >> "$OUT"; }
kv()  { echo "$1=$2" >> "$OUT"; }
sec() { echo "" >> "$OUT"; echo "# $1" >> "$OUT"; }

sec "基础信息"
kv MODEL      "$(getprop ro.product.model 2>/dev/null)"
kv DEVICE     "$(getprop ro.product.device 2>/dev/null)"
kv ANDROID    "$(getprop ro.build.version.release 2>/dev/null)"
kv SDK        "$(getprop ro.build.version.sdk 2>/dev/null)"
kv ABI        "$(getprop ro.product.cpu.abi 2>/dev/null)"
kv HARDWARE   "$(getprop ro.hardware 2>/dev/null)"
kv KERNEL     "$(uname -r)"
kv CORES      "$(nproc 2>/dev/null || echo 4)"

sec "内存（MB）"
MEM_TOTAL=$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)
kv MEM_TOTAL_MB "$MEM_TOTAL"

sec "GPU 与 Vulkan"
# Mali 设备节点
if [ -e /dev/mali0 ]; then kv HAS_MALI0 yes; else kv HAS_MALI0 no; fi

# 厂商 Vulkan 库
VK_LIB=""
for p in /vendor/lib64/egl/mt6895/libGLES_mali.so \
         /vendor/lib64/libGLES_mali.so \
         /vendor/lib64/egl/libGLES_mali.so \
         /vendor/lib64/hw/vulkan.mali.so; do
  [ -f "$p" ] && { VK_LIB="$p"; break; }
done
kv VULKAN_LIB "$VK_LIB"

# Vulkan 驱动目录
VK_ICD_COUNT=$(ls /vendor/lib64/hw/vulkan.*.so 2>/dev/null | wc -l)
kv VULKAN_ICD_COUNT "$VK_ICD_COUNT"

sec "dma_heap（venus 分配用）"
HEAPS=$(ls /dev/dma_heap/ 2>/dev/null | tr '\n' ' ')
kv DMA_HEAPS "$HEAPS"

# 判断哪个 heap 可用
if echo "$HEAPS" | grep -q "system-uncached"; then
  kv HEAP_COHERENT "system-uncached"
elif echo "$HEAPS" | grep -q "mtk_mm-uncached"; then
  kv HEAP_COHERENT "mtk_mm-uncached"
else
  kv HEAP_COHERENT ""
fi

if echo "$HEAPS" | grep -q "system"; then
  kv HEAP_CACHED "system"
elif echo "$HEAPS" | grep -q "mtk_mm"; then
  kv HEAP_CACHED "mtk_mm"
else
  kv HEAP_CACHED ""
fi

sec "KVM 支持"
if [ -e /dev/kvm ]; then
  kv HAS_KVM yes
  kv KVM_PERM "$(ls -l /dev/kvm 2>/dev/null | awk '{print $1}')"
else
  kv HAS_KVM no
fi

sec "Root"
if command -v su >/dev/null 2>&1; then
  kv HAS_SU yes
  kv SU_TEST "$(su -c 'id -u' 2>/dev/null || echo fail)"
else
  kv HAS_SU no
fi

sec "SELinux"
kv SELINUX "$(getenforce 2>/dev/null)"

sec "udmabuf（venus blob 前提）"
if [ -e /dev/udmabuf ]; then kv HAS_UDMABUF yes; else kv HAS_UDMABUF no; fi
if [ -r /proc/config.gz ]; then
  UD=$(zcat /proc/config.gz 2>/dev/null | grep -E "^CONFIG_UDMABUF=" | head -1)
  kv CONFIG_UDMABUF "$UD"
fi

sec "virtio 模块（若有，说明可跑 VM）"
VMOD=$(ls /vendor/lib/modules/ 2>/dev/null | grep -iE "^virtio.*\.ko$" | tr '\n' ' ')
kv VIRTIO_MODULES "$VMOD"

sec "结论"
# 给出建议
CAN_VM=no
if [ -n "$VK_LIB" ] || [ "$HAS_MALI0" = yes ]; then CAN_VM=yes; fi
kv CAN_RUN_VM "$CAN_VM"

if [ "$CAN_VM" = yes ]; then
  if [ "$HAS_KVM" = yes ] && [ "$(su -c 'id -u' 2>/dev/null)" = "0" ]; then
    kv RECOMMEND_ACCEL "kvm"
  else
    kv RECOMMEND_ACCEL "tcg"
  fi
else
  kv RECOMMEND_ACCEL "none"
fi

# GPU 路线建议
if [ -n "$HEAP_COHERENT" ] && [ "$HAS_UDMABUF" = yes ]; then
  kv RECOMMEND_GPU "venus"
elif [ -n "$HEAP_COHERENT" ]; then
  kv RECOMMEND_GPU "venus-needs-udmabuf"
else
  kv RECOMMEND_GPU "gl-only"
fi

echo "已写入 $OUT"
echo ""
cat "$OUT"
