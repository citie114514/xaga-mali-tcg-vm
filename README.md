# xaga-mali-tcg-vm

在 **不依赖 KVM、不依赖 root** 的通用 Mali 机型上，跑一个**开箱即用**的 Windows 虚拟机。

对标目标：[AtlasVM](https://github.com/) 那种「装个 APK、点开就能用」的形态。

> **这是独立仓库。** KVM 路线（硬件加速、需要 root）在
> [`xaga-windows-arm64-kvm`](https://github.com/citie114514/xaga-windows-arm64-kvm)。

---

## 一句话现状

**脚本已可安装并已在真机验证；Windows 磁盘镜像尚未就绪。**

已经确定的三件事：

1. **TCG 是跨架构的唯一途径**。Mali 机型上，想跑 x86 程序只能软件翻译。
2. **AtlasVM 的 GPU 加速在 Mali 上直接用不了** —— 它的 Vulkan 后端是 Turnip（骁龙 Adreno 专属）。
   详见 [`docs/01-atlasvm-analysis.md`](docs/01-atlasvm-analysis.md)。
3. **Mali 上真正验证过的 Vulkan + DXVK 是 MaliBridge / DroidDeck 那条路**
   —— Linux 容器 + Proton + DXVK → venus → **厂商 Mali Vulkan**，无 root。

### 实机验证进度（2026-12-12）

| 脚本 | 状态 |
|---|---|
| `scripts/install.sh` | 新增。PC 侧 adb 一键部署到 `/data/local/tmp/xaga-vm/`，支持 `--uninstall` |
| `scripts/detect-device.sh` | ✅ **真机通过**（xagapro / 22041216UC / Android 15 / MT6895） |
| `scripts/run-vm.sh` | ✅ **参数推导真机通过**；全链路启动待镜像就绪 |
| `scripts/atlasvm-baseline.sh` | 语法通过，待真机 |

真机实测输出（`detect-device.sh`）：

```
MODEL=22041216UC        DEVICE=xagapro          ANDROID=15
HARDWARE=mt6895         KERNEL=5.10.247-android12-9-Pandora-26w08d   CORES=8
MEM_TOTAL_MB=7499       HAS_MALI0=yes           HAS_KVM=yes   IS_ROOT=yes
VULKAN_LIB=/vendor/lib64/egl/mt6895/libGLES_mali.so
DMA_HEAPS=system system-uncached mtk_mm mtk_mm-uncached ...（15 个）
HAS_UDMABUF=no          SELINUX=Enforcing
RECOMMEND_ACCEL=kvm     RECOMMEND_GPU=gl-only
```

> 修过的四处静默错误（都会让建议算错）：`HAS_MALI0`/`HAS_KVM`/`HAS_UDMABUF`
> 只写文件没赋 shell 变量；`su -c 'id -u'` 输出带换行导致 `[ "$x" = "0" ]` 永远不成立
> → 有 root 也被判成 tcg。`run-vm.sh` 的磁盘查找还要用 `awk` 比较大小
> （mksh 下 `[ n -gt 268435456 ]` 会失败）。

### 安装

```bash
cd scripts
./install.sh -s <设备序列号>          # 部署脚本 + 跑探测
./install.sh -s <序列号> --with-qemu  # 顺带推 QEMU
./install.sh -s <序列号> --uninstall  # 卸载（只删 /data/local/tmp/xaga-vm）
```

### 还缺什么

**Windows 磁盘镜像**。没有镜像，`run-vm.sh` 会在「找不到磁盘镜像」处停下。
镜像的构建方案（含 UUP 下载、驱动、QEMU 参数）在 KVM 仓库的
[`gpu/WINDOWS-ARM64-PLAN.md`](https://github.com/citie114514/xaga-windows-arm64-kvm/blob/master/gpu/WINDOWS-ARM64-PLAN.md)。

---

## 路线判断

### 为什么不能照抄 AtlasVM

AtlasVM 的 `qemu-arm64-static.zip` 里装的是：

| 文件 | 用途 | 对 Mali 可用 |
|---|---|---|
| `qemu-system-x86_64` / `i386` | x86 模拟 | ✅ |
| `libvulkan_freedreno.so` | **Turnip**，骁龙 Adreno 的 Vulkan 驱动 | ❌ 只能跑 Adreno |
| `libdxvk_d3d9/d3d10core/d3d11/dxgi/d3d8.so.0` | Linux 版 DXVK | ⚠️ 需要 Linux 侧 Wine |
| `libvirglrenderer.so.1` | GL 渲染 | ✅ |
| `edk2-x86_64-code.fd` | x86_64 UEFI 固件 | ✅ |

群里那句「**目前的方案是一定要用到 turnip 的**」就是实情。
换到 Mali，Vulkan 后端必须换成厂商 Mali 驱动（配 dma_heap 导入式分配）。

### 我们的路线

```
Windows x86_64 guest（TCG 模拟 CPU）
  → DXVK（guest 内，D3D9/10/11 → Vulkan）
    → virtio-gpu venus
      → 宿主 virglrenderer（venus 渲染器）
        → 厂商 Mali Vulkan（libGLES_mali.so）
          → Mali-G610 / 任意 Mali
```

GPU 这一段与 KVM 路线**完全共用**，实现和踩坑记录都在
[`xaga-windows-arm64-kvm/gpu/`](https://github.com/citie114514/xaga-windows-arm64-kvm/tree/master/gpu)。
本仓库只负责 TCG 侧：CPU 翻译性能、打包形态、无 root 部署。

---

## 关键前提（已实测，别再重复踩）

| 事实 | 依据 |
|---|---|
| 厂商 Mali **能导入** dma-buf，不能导出 | `VkExternalMemoryProperties` dma_buf features = 0x4 |
| 宿主可从 `/dev/dma_heap/*` 分配再导入 | 四个 heap 全部 import + map 成功，**不需要 root** |
| Mali-G610 的 Vulkan 是 1.4.363，DXVK 所需 9 项特性齐备 | `dmabuf_import_test` 实测 |
| 无 root 时不能建 unix socket 于 `/data/local/tmp` | SELinux Enforcing；vtest 服务端需 root 启动 |
| vtest 走 TCP 中继**不可行** | `SCM_RIGHTS` 传 fd，TCP 带不了（`invalid cmsghdr`） |

---

## TCG 性能：目前知道的

群内（`宛`）的说法，**未经我实测，标为待验证**：

- 他给 QEMU TCG 提交了 **6 个补丁**，速度从约 **8% → 10%+**（相对原生）
- 理论天花板 **60%**，但「CPU 内存瓶颈又拖慢 GPU」，实际很难接近
- 方向之一是「**剥离用不到的部分直接原生运行**」，而不是全靠翻译
- 「STRL 全都改了一遍」（推测是字符串/内存操作相关路径，待确认）

我们要做的（见 [`docs/02-tcg-tuning.md`](docs/02-tcg-tuning.md)）：

1. 复现 AtlasVM 的 QEMU 启动参数，先拿到基线帧率
2. 逐项试 TCG 相关开关（`tb-size`、`thread=multi`、`mttcg`、`tcg,tb-size`、`-icount` 等）
3. 记录每一项的真实收益，只留有效的

---

## 开箱即用：四步流程

```
① 探测设备  →  ② 准备运行时  →  ③ 准备磁盘  →  ④ 一键启动
   detect-device.sh              手动或脚本      run-vm.sh
```

```sh
# ① 探测（只读，不改任何东西）
adb push scripts/detect-device.sh /data/local/tmp/
adb shell sh /data/local/tmp/detect-device.sh

# ④ 启动（自动读探测结果决定参数）
adb push scripts/run-vm.sh /data/local/tmp/
adb shell su -c 'sh /data/local/tmp/run-vm.sh'
```

**核心是自动降级** —— 用户不需要懂 QEMU 参数：

| 设备能力 | 自动选择 |
|---|---|
| 有 `/dev/kvm` + root | KVM 硬件加速 |
| 否则 | TCG（用 AtlasVM 验证过的参数） |
| 有 `/dev/udmabuf` + dma_heap | venus（Vulkan 直通） |
| 只有厂商 Vulkan 驱动 | gl（OpenGL 加速） |
| 都没有 | none（软件渲染） |

完整说明见 [`docs/05-quickstart.md`](docs/05-quickstart.md)。

---

## 目录

```
docs/
├── 01-atlasvm-analysis.md    AtlasVM APK 逆向结论（含完整启动命令与 GPU 架构）
├── 02-tcg-tuning.md          TCG 性能调优清单与实测记录
├── 03-gpu-path.md            GPU 链路（复用 xaga 的 venus + dma_heap 栈）
├── 04-status.md              进度与待办（含路线选型分析）
└── 05-quickstart.md          开箱即用四步流程

scripts/
├── detect-device.sh          探测设备能力，输出 device-cap.txt
├── run-vm.sh                 一键启动（读探测结果自动选参数）
└── atlasvm-baseline.sh       复现 AtlasVM 的 TCG 参数作为调优基线
```

---

## 当前状态（诚实版）

| 项 | 状态 |
|---|---|
| AtlasVM 逆向（启动命令 / GPU 架构） | ✅ 完成 |
| TCG 参数基线 | ✅ 已有可执行脚本 |
| 设备探测脚本 | ✅ 已写，**待真机验证** |
| 一键启动脚本 | ✅ 已写，**待真机验证** |
| 运行时自动化部署 | ⬜ 未做 |
| APK 打包 | ⬜ 未做（本机缺 Android SDK + Gradle） |

**所有脚本都通过了语法检查，但都还没在真机上跑过。**
这是当前最大的不确定性。

---

## 已还原的 AtlasVM 启动命令

从 APK 的 `classes3.dex` 里挖出来的完整参数（**这是目前最硬的参考**）：

```
-name    AtlasVM-QEMU
-machine asus-z170-a,vmport=on,usb=on
-device  host-battery
-cpu     Skylake-Client
-m       1024
-smp     6,cores=6,threads=1,sockets=1
-accel   tcg,thread=multi,split-wx=off,tlb-initial-entries=1024
-vga     none
-device  nvidia-gtx-1060,vgamem_mb=128,dxvk=on
```

三个值得注意的选择：

| 项 | AtlasVM 的选择 | 含义 |
|---|---|---|
| `split-wx` | **off** | 不分离可写/可执行页，性能取向 |
| `tlb-initial-entries` | **1024** | 地址翻译缓存加大 |
| `-cpu` | **Skylake-Client** | 不用 `max`、不用 `qemu64`，选具体型号 |

`asus-z170-a` 和 `nvidia-gtx-1060` 是 AtlasVM 自造的 QEMU 设备名，
标准 QEMU 不认 —— 复现时换成标准设备（见 `scripts/atlasvm-baseline.sh`）。

完整解读见 [`docs/01-atlasvm-analysis.md`](docs/01-atlasvm-analysis.md) §3.4。

---

## 参考

| 项目 | 价值 |
|---|---|
| [ASEbrahim/MaliBridge](https://github.com/ASEbrahim/MaliBridge) | **Mali 上跑 DXVK 的实证工程**（426★，GPLv3），含 70 台设备实测表 |
| [DroidDeck `mali-venus.md`](https://github.com/Droid-Deck/DroidDeck/blob/main/docs/development/mali-venus.md) | Mali + venus 全链路 + 14 条失败史 |
| [dt0-imsyu/Mavk](https://github.com/dt0-imsyu/Mavk) | 无 root 的 Vulkan 兼容后端（AHB 呈现，避免 CPU 回读） |
| [arehnman/yttrium-virtio-gpu](https://github.com/arehnman/yttrium-virtio-gpu) | Windows ARM64 的 `viogpu3d`（WDDM 2.0 + Venus）预编译包 |

---

## License

待定。
