# 开箱即用：从零到能用的四步

> 目标形态对标 AtlasVM：**装上就能用，不需要用户懂 QEMU 参数**。
>
> 当前状态：脚本已就绪，**尚未在真机上验证**（设备离线）。
> 每步都标注了「已验证 / 待验证」。

---

## 整体流程

```
① 探测设备  →  ② 准备运行时  →  ③ 准备磁盘  →  ④ 一键启动
   detect-device.sh    push-qemu.sh     手动或脚本      run-vm.sh
```

---

## ① 探测设备

```sh
adb push scripts/detect-device.sh /data/local/tmp/
adb shell sh /data/local/tmp/detect-device.sh
```

输出 `/data/local/tmp/device-cap.txt`，内容形如：

```
MODEL=Redmi Note 11T Pro+
DEVICE=xagapro
ANDROID=15
SDK=35
ABI=arm64-v8a
HARDWARE=mt6895
KERNEL=5.10.247-android12-9-Pandora-26w08d
CORES=8
MEM_TOTAL_MB=7800

HAS_MALI0=yes
VULKAN_LIB=/vendor/lib64/egl/mt6895/libGLES_mali.so
VULKAN_ICD_COUNT=2

DMA_HEAPS=mtk_2d_fr_region ... system system-uncached
HEAP_COHERENT=system-uncached
HEAP_CACHED=system

HAS_KVM=yes
HAS_SU=yes
SELINUX=Enforcing

HAS_UDMABUF=no
CONFIG_UDMABUF=# CONFIG_UDMABUF is not set

VIRTIO_MODULES=virtio_gpu.ko virtio_pci.ko virtio_blk.ko ...

CAN_RUN_VM=yes
RECOMMEND_ACCEL=kvm
RECOMMEND_GPU=venus-needs-udmabuf
```

**这份文件决定后面所有参数**，不需要用户手填。

### 探测逻辑

| 检查项 | 用途 | 判断 |
|---|---|---|
| `HAS_KVM` | 能否硬件加速 | `/dev/kvm` 存在且有权限 |
| `HAS_SU` | 能否用 KVM（需要 root） | `su -c id -u` 返回 0 |
| `HEAP_COHERENT` | venus 能否分配 dma-buf | `/dev/dma_heap/system-uncached` 等 |
| `HAS_UDMABUF` | venus 的 blob 能否被 KVM 映射 | `/dev/udmabuf` 存在 |
| `VULKAN_LIB` | 厂商 Vulkan 驱动位置 | 按 MTK/Mali 常见路径找 |
| `VIRTIO_MODULES` | VM 需要的内核模块 | `/vendor/lib/modules/virtio*.ko` |

**状态**：脚本已写好（130 行），语法检查通过。**待真机验证**。

---

## ② 准备运行时（QEMU + 库）

这是目前**唯一没有自动化**的一步。三种来源：

### 方式 A：从 AtlasVM 提取（最快，但需注意）

AtlasVM 的 APK 里有完整的 x86_64 QEMU 运行时：

```
assets/qemu-arm64-static.zip (48 MB)
├── qemu-system-x86_64      30 MB
├── qemu-system-i386        30 MB
├── qemu-launcher            0.6 MB  （glibc 动态加载器壳）
├── lib/                     各种 .so
│   ├── libdxvk_d3d9.so.0
│   ├── libvulkan_freedreno.so   ← Turnip，Mali 用不了
│   └── ...
└── edk2-x86_64-code.fd     x86_64 UEFI 固件
```

**能用的**：QEMU 二进制、固件、大部分基础库
**不能用的**：`libvulkan_freedreno.so`（Turnip 是骁龙专属）

提取方法：

```sh
unzip AtlasVM.apk 'assets/qemu-arm64-static.zip'
unzip qemu-arm64-static.zip -d /data/local/tmp/qemu-x86/
```

### 方式 B：自己编 QEMU（可控，但费时）

参考 xaga 仓库的 QEMU 构建流程，目标架构选 x86_64 模拟。

### 方式 C：用现成的其他 QEMU Android 端口

如 QEMUCompanion / Limbo / Vectras 的二进制，但要注意它们的设备支持范围。

**状态**：待实现 `push-qemu.sh` 自动化。

---

## ③ 准备磁盘

需要一个 x86_64 的 Windows 镜像。两条路：

### 路 A：Windows x86_64（配 AtlasVM 式 vmvga）

优点：兼容性最好（所有 x86 程序原生跑）
缺点：TCG 模拟，慢

### 路 B：Windows ARM64（配 venus）

优点：KVM 下接近原生速度
缺点：需要 ARM64 镜像，且 venus 依赖 udmabuf

**对 xaga 的推荐**：路 B（KVM 可用，速度优势明显）。

---

## ④ 一键启动

```sh
adb push scripts/run-vm.sh /data/local/tmp/
adb shell su -c 'sh /data/local/tmp/run-vm.sh'
```

脚本会：

1. 读 `device-cap.txt`
2. 自动算内存（总内存 − 2 GB，限 1–4 GB）
3. 自动算核数（总核数 − 2）
4. 自动选加速方式（有 KVM 用 KVM，否则 TCG）
5. 自动选 GPU 路线（有 udmabuf 用 venus，否则降级 gl/none）
6. 启动 QEMU，打印日志位置与端口

### 可覆盖的参数

```sh
VM_DISK=/path/to/disk.raw     # 磁盘路径
VM_MEM=2048                   # 内存 MB
VM_CORES=6                    # 核数
VM_ACCEL=kvm|tcg|auto         # 加速方式
VM_GPU=venus|gl|none|auto     # GPU 路线
VM_DISPLAY=vnc|none           # 显示方式
```

例：

```sh
adb shell su -c 'VM_MEM=4096 VM_GPU=gl sh /data/local/tmp/run-vm.sh'
```

**状态**：脚本已写好（203 行），语法检查通过。**待真机验证**。

---

## 自动降级逻辑（这是「开箱即用」的核心）

不同设备能力差异很大，脚本按能力自动降级：

### 加速方式

```
有 /dev/kvm 且有 root  →  KVM（硬件加速）
否则                    →  TCG（软件模拟，用 AtlasVM 验证过的参数）
```

### GPU 路线

```
有 /dev/udmabuf + dma_heap  →  venus（Vulkan 直通，最快）
只有厂商 Vulkan 驱动         →  gl（OpenGL 加速）
两者都没有                   →  none（纯软件渲染）
```

**用户不需要知道这些区别**，脚本自己判断。

---

## 与 AtlasVM 的差距

| 项 | AtlasVM | 本方案 | 差距 |
|---|---|---|---|
| 打包形态 | APK（含 UI） | shell 脚本 | 需要 APK 壳 |
| 运行时 | 内置 48 MB zip | 需手动准备 | 需自动化 |
| GPU 加速 | vmvga + 宿主 DXVK | venus + guest Vulkan | 路线不同 |
| 设备适配 | 骁龙专用（Turnip） | 通用 Mali | **本方案更通用** |
| 需要 root | 否 | KVM 需要 | AtlasVM 更省事 |
| 一键启动 | ✅ | ✅（脚本级） | 接近 |

**当前最大的差距是「打包成 APK」** —— 但这需要 Android SDK + Gradle，
本机没有（见下）。

---

## 已知限制

1. **脚本未在真机验证**。所有逻辑基于离线分析，实际可能踩坑。
2. **没有 APK 壳**。本机缺 Android SDK + Gradle，无法构建 APK。
   `run-vm.sh` 目前只能通过 adb 运行。
3. **磁盘需要手动准备**。没有自动下载或生成。
4. **GPU 加速依赖内核支持**。venus 需要 `CONFIG_UDMABUF`，多数原厂内核没有。

---

## 下一步

| 优先级 | 任务 | 依赖 |
|---|---|---|
| 1 | 真机验证 detect-device.sh | 设备 |
| 2 | 写 push-qemu.sh 自动化运行时部署 | 设备 |
| 3 | 真机验证 run-vm.sh | 设备 + 磁盘 |
| 4 | 搭 APK 壳（需装 Android SDK） | 网络 + 磁盘空间 |
| 5 | 打包成可安装的 APK | 4 完成 |
