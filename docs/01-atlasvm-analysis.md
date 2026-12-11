# AtlasVM APK 逆向结论

> 对象：`AtlasVM.apk`（106,873,284 B）+ 解包产物。
> 目的：搞清它「开箱即用」是怎么做的，哪些能抄、哪些抄不了。

---

## 1. APK 结构

APK 本体非常薄，只有一个原生库和一个大 zip：

```
lib/arm64-v8a/libandroidx.graphics.path.so   10,096
assets/qemu-arm64-static.zip             48,121,542   <- 真正的载荷
```

其余（`res/`、`META-INF`）是常规 Android 壳。
**说明：它把整套 QEMU 运行时打成一个 zip 放在 assets 里，首次启动解压。**

解包后共 **175** 个文件，关键几个：

| 文件 | 大小 | 用途 |
|---|---|---|
| `qemu-system-x86_64` | 30,086,696 | x86_64 模拟（TCG） |
| `qemu-system-i386` | 30,018,952 | i386 模拟 |
| `lib/libstdc++.so.6` | 23,455,408 | C++ 运行时 |
| `lib/libvulkan_freedreno.so` | 16,851,440 | **Turnip**（骁龙 Adreno 的 Vulkan 驱动） |
| `lib/libdxvk_d3d11.so.0` | 8,409,272 | DXVK（Linux 版） |
| `lib/libdxvk_d3d9.so.0` | 7,267,504 | DXVK |
| `lib/libdxvk_dxgi.so.0` | 5,575,696 | DXVK |
| `lib/libdxvk_d3d8.so.0` | 2,442,584 | DXVK（D3D8） |
| `lib/libdxvk_d3d10core.so.0` | 1,496,424 | DXVK |
| `edk2-x86_64-code.fd` | 3,653,632 | x86_64 UEFI 固件 |
| `edk2-x86_64-secure-code.fd` | 3,653,632 | 同上（secure） |
| `lib/libvirglrenderer.so.1` | 1,253,520 | GL 渲染 |
| `vulkaninfo` | 658,752 | Vulkan 探测工具 |
| `qemu-launcher` | 597,904 | 启动器（ELF 可执行） |
| `splash.bmp` | 2,359,350 | 启动画面 |

---

## 2. 两个决定性发现

### 2.1 `qemu-launcher` 只是个 exec 包装

```
strings atlas_qemu-launcher | grep -E "qemu|execv|TARGET"
  qemu-system-x86_64
  QEMU_LAUNCH_TARGET
  qemu-launcher: cannot find own directory
  qemu-launcher: execv %s failed: %s
```

它用 `QEMU_LAUNCH_TARGET` 环境变量决定 exec 哪个 QEMU 二进制，
本身不做任何模拟或加速。**没有秘密。**

### 2.2 所有 GPU/DXVK 库都是 **Linux ELF**

`libdxvk_d3d11.so.0`、`libvulkan_freedreno.so`、`libvirglrenderer.so.1`
都是 `.so.N` 命名的 Linux 共享库，**不是 Windows DLL**。

`atlas_icd_turnip.json` 的内容也印证了这点：

```json
{
  "file_format_version": "1.0.1",
  "ICD": {
    "api_version": "1.4.363",
    "library_arch": "64",
    "library_path": "libvulkan_freedreno.so"
  }
}
```

`api_version 1.4.363` 与 freedreno/Turnip 的版本号一致。

**结论：AtlasVM 的 DXVK 跑在 Linux 侧（Wine/Proton），不是 Windows guest 里。
它的 Vulkan 后端是 Turnip，只有骁龙能跑。**

---

## 3. 对 Mali 机型意味着什么

| 组件 | Mali 可用性 |
|---|---|
| `qemu-system-x86_64` + edk2 | ✅ 可直接用 |
| `libvirglrenderer.so.1`（GL） | ✅ 可用（配合厂商 Mali GLES） |
| `libvulkan_freedreno.so`（Turnip） | ❌ 只能跑 Adreno |
| `libdxvk_*.so.0` | ⚠️ 需要 Linux 侧 Wine/Proton |

群里那句「**目前的方案是一定要用到 turnip 的**」和
「**配上软件 vulkan 来实现的 dxvk**」说的就是这个困境：
没有 Turnip 的话，Mali 上要么用软件 Vulkan（lavapipe，极慢），要么另找后端。

**而真正跑通的 Mali 方案是 MaliBridge / DroidDeck：venus → 厂商 Mali Vulkan。**
这条路我们已经在 KVM 路线里把宿主侧打通了一半（分配通、映射待修），
可以直接复用到 TCG。

---

## 3.4 完整启动命令（从 DEX 还原，2026-12-11）

`qemu-launcher` **不是参数包装器**，它只是一个 glibc 动态加载器壳：

```
qemu-system-x86_64
QEMU_LAUNCH_TARGET
/proc/self/exe
%s/lib/ld-linux-aarch64.so.1
--library-path
qemu-launcher: execv %s failed
```

作用仅是用自带的 `ld-linux-aarch64.so.1` + `--library-path` 加载真正的 QEMU。
**真正的 QEMU 参数在 APK 的 Kotlin 代码里**（`classes3.dex`）。

### 还原出的完整命令

```
-name    AtlasVM-QEMU
-machine asus-z170-a,vmport=on,usb=on
-device  host-battery
-cpu     Skylake-Client
-m       1024
-smp     6,cores=6,threads=1,sockets=1
-accel   tcg,thread=multi,split-wx=off,tlb-initial-entries=1024
-audiodev dbus,id=audio0,out.frequency=48000,out.channels=2,out.format=s16,nsamples=480
-device  intel-hda
-device  hda-output,audiodev=audio0
-vga     none
-device  nvidia-gtx-1060,vgamem_mb=128,dxvk=on
```

### 逐项解读

| 参数 | 值 | 说明 |
|---|---|---|
| `-accel` | `tcg,thread=multi,split-wx=off,tlb-initial-entries=1024` | MTTCG 开、**split-wx 关**、TLB 初始条目 1024 |
| `-cpu` | `Skylake-Client` | **不是 `max`，也不是 `qemu64`** —— 选了具体现代型号 |
| `-smp` | `6,cores=6,threads=1,sockets=1` | 6 核不超线程（8 核手机留 2 核给宿主） |
| `-m` | `1024` | 1 GB（可调） |
| `-vga` | `none` | 不用标准 VGA，改用自造设备 |
| `-device` | `nvidia-gtx-1060,vgamem_mb=128,dxvk=on` | **自造设备名** |

### 两个自造标识（标准 QEMU 不认）

| 名称 | 用途 |
|---|---|
| `asus-z170-a` | 自造 machine 名 |
| `nvidia-gtx-1060` | 自造 VGA 设备名，带 `dxvk=on` 属性 |

说明 AtlasVM 给 QEMU 打过补丁，注册了这些伪设备。
**用途推测**：D3D 应用常按显卡名做兼容性判断，用一个真实存在的型号名
可以绕过某些检测。

**复现时的两个选择**：

1. 补 QEMU 源码，注册同名设备（工作量大）
2. 换标准设备名，如 `-device virtio-vga-gl` / `-vga none -device VGA`

### 其他确定信息

```
监控端口：tcp:127.0.0.1:4444（server,nowait）
机型候选：
  Standard PC (Q35 + ICH9, 2009)
  Standard PC (i440FX + PIIX, 1996) (default)
音频：D-Bus 走 Android 侧
```

### 可调参数名（UI 上暴露的）

从 DEX 字符串池里提取到的字段名：

```
tbSizeMiB        splitWx          threads
tlbInitialEntries  vramMiB        vgamem_mb
cores            sockets          dxvk
memory-type      nsamples         serial / speed
```

说明这些不是硬编码，UI 上都可调。

---

## 3.5 QEMU 二进制实测：TCG 调优开关全都在

从 `atlas_qemu-system-x86_64` 的字符串里直接确认可用的 TCG 相关开关：

| 开关 | 是否支持 | 证据 |
|---|---|---|
| `tb-size` | ✅ | 字符串 `tb-size` 存在 |
| `split-wx` | ✅ | 字符串 `split-wx` 存在 |
| `one-insn-per-tb` | ✅ | 字符串 `one-insn-per-tb` 存在 |
| `thread=multi`（MTTCG） | ✅ | `thread=single\|multi (enable multi-threaded TCG)` |
| `-accel tcg` | ✅ | 字符串 `accel` + `tcg-accel-ops-mttcg.c` |

MTTCG 的完整实现也在：

```
../../qemu/accel/tcg/tcg-accel-ops-mttcg.c
mttcg_cpu_thread_fn
```

以及两条已知限制的报错文本：

```
No MTTCG when icount is enabled
Guest not yet converted to MTTCG - you may get unexpected results
```

**第一条很重要**：`-icount` 和 `thread=multi` **互斥**。调优时不能同时开。

### x86 CPU 型号

二进制里带完整型号列表：

```
qemu64  Nehalem  Haswell  Skylake-Client  Skylake-Server
Cascadelake-Server  Cascadelake-Server-Xeon-Gold-6252
Skylake-Server-Xeon-Gold-6132
```

说明它至少支持到 Cascade Lake。TCG 下用哪个型号最快需要实测
（见 [`02-tcg-tuning.md`](02-tcg-tuning.md) §3.3）。

### launcher 的两个环境改动

`qemu-launcher` 的字符串里能看到：

```
--library-path
/proc/sys/vm/overcommit_memory
/proc/meminfo
```

说明它在 exec QEMU 之前会：

1. 用 `--library-path` 指定自带的 `.so`（对应 `lib/` 目录里那堆库）
2. 读 `/proc/meminfo` 决定内存参数
3. 可能写 `/proc/sys/vm/overcommit_memory`（需要 root；或者只读判断）

第 3 点值得注意 —— TCG 下 guest 内存 + TB 缓存 + GPU buffer 容易触发 overcommit 限制。

---

## 3.6 GPU 加速架构：vmvga + 宿主侧 DXVK（2026-12-11 挖到）

之前只看到 `-device nvidia-gtx-1060,vgamem_mb=128,dxvk=on` 这一行，
以为只是「换个设备名绕过检测」。实际挖下去发现是**三层完整工程**。

### 3.6.1 第一层：真实显卡 BIOS 镜像

QEMU 二进制里带的 vgabios 文件列表：

```
vgabios-nvidia-gtx-560-ti.bin
vgabios-nvidia-gtx-750-ti.bin
vgabios-nvidia-gtx-960.bin
vgabios-nvidia-gtx-1060.bin      ← 实际使用的
vgabios-nvidia-gtx-1070.bin
vgabios-amd-radeon-9500.bin
vgabios-amd-radeon-x800-xt.bin
```

**这些是真实的显卡 BIOS 二进制**，不是改个字符串。

guest 里的 Windows 通过读 VGA BIOS 识别显卡型号 —— 有真 BIOS，
识别出来才是「真的」GTX 1060，D3D 应用按显卡名做的兼容性判断才通得过。

### 3.6.2 第二层：自写的 vmvga 2D 加速驱动

从 QEMU 二进制里的源文件路径与日志标签还原：

```
../../qemu/hw/display/vmware_vga_dxvk.c
../../qemu/hw/display/vmware_vga_dxvk_wsi.c
```

日志标签（说明实现范围）：

| 标签 | 含义 |
|---|---|
| `VMVGA-2D-GB-UPDATE` | 2D 更新，分 `DIRECT-MOB` 与 `CPU-SHADOW` 两条路径 |
| `VMVGA-2D-SCREEN-HANDOFF` | 屏幕交接，含 `coverage-check` / `frontend-wait` / `frontend-ready` |
| `VMVGA-2D-MOB-SCANOUT` | mob（memory object）scanout 挂载 |
| `VMVGA-BLIT-FAIL` | blit 失败，11 种原因（INVALID_ID / NO_OBJECT / TYPE_MISMATCH / INVALID_ROP / INVALID_BYPP / INVALID_DEST / INVALID_SOURCE / INCOMPATIBLE_DEPTH …） |
| `VMVGA-OBJECT_BLIT` | 对象 blit |

**这是一整套 VMware SVGA 2D 加速实现**，含 mob 管理、脏区跟踪、
覆盖率检查、屏幕交接。工程量不小。

### 3.6.3 第三层：DXVK headless WSI（最关键）

```
failed to allocate DXVK WSI ELF image
qemu-vmvga-dxvk-wsi
failed to seal DXVK WSI memfd
failed to load DXVK WSI memfd: %s
DXVK headless WSI cannot replace an already loaded %s
DXVK headless WSI requires %s=%s, but it is already %s
failed to allocate DXVK headless WSI state
```

**机制**：把 DXVK 的 WSI 编译成一个 ELF 镜像，放进 **memfd**，
seal 后注入 guest 进程。

关键词 **"headless WSI"** —— 不需要真实窗口系统，
直接把 D3D9/11 的呈现重定向到 vmvga 的 framebuffer。

### 3.6.4 DXVK 调用链

从符号名还原：

```
DXVK_WSI_DRIVER             指定 WSI 驱动
DXVK_FILTER_DEVICE_NAME     设备名过滤
DXVK_FILTER_DEVICE_UUID
DXVK_CONFIG / DXVK_CONFIG_FILE / DXVK_LOG_LEVEL

Direct3DCreate9
libdxvk_d3d9.so.0
  → DXVK D3D9 interface has no CreateDevice entry point
  → DXVK D3D9 device creation failed (HRESULT 0x%08x)

libdxvk_d3d11.so.0          同一套机制也支持 D3D11
```

### 3.6.5 一个细节：安全探针

```
DXVK device filter environment variables are not supported by
the VMVGA safe runtime probe

DXVK_CONFIG device filtering is not supported by the VMVGA safe runtime probe
```

说明他们做了**安全探针**，防止 guest 里的程序通过环境变量探测
或干扰渲染路径。这是防作弊/防干扰的设计。

### 3.6.6 与 venus 路线的对比

| 维度 | AtlasVM（vmvga） | 我们的（venus） |
|---|---|---|
| DXVK 跑在哪 | **宿主**（Android 侧） | guest（Windows） |
| 呈现通道 | vmvga 2D | virtio-gpu blob |
| 需要 udmabuf | **否** | 是 |
| 需要 guest Vulkan 驱动 | **否** | 是 |
| Vulkan 后端 | Turnip（骁龙专属） | 厂商 Mali |
| Mali 可用 | ❌ | ✅ |

**关键结论**：AtlasVM 完全绕开了 venus / blob / udmabuf 这一整套，
代价是绑定 Turnip。**这就是它在 Mali 上不能用的根本原因。**

对我们的启示：

- 如果目标是「通用 Mali + 开箱即用」，vmvga 路线在**架构上更简单**
  （不需要 guest Vulkan、不需要 udmabuf）
- 但需要把 Turnip 换成 Mali Vulkan —— 而 Mali 的 Vulkan 只能在
  Android 侧用（bionic），宿主侧 DXVK 是 glibc，跨不过去
- 除非走 Mavk/MaliBridge 那条 libhybris 路线（跨 ABI 桥接）

---

## 4. 能抄的部分

1. **打包形态**：APK 壳 + assets 里一个 zip，首启解压到私有目录。
2. **`qemu-launcher` 的形态**：一个极小的 exec 包装 + 环境变量选二进制。
   好处是可以随包带多个 QEMU 变体（不同 TCG 调优）。
3. **固件与镜像随包**：`edk2-x86_64-code.fd` 直接放 assets，省掉用户准备步骤。
4. **`splash.bmp`**：启动画面，体验细节。

## 5. 不能抄的部分

1. Turnip 后端（Adreno 专属）。
2. Linux 版 DXVK（架构不同）。
3. 任何假设「GPU 驱动能导出 dma-buf」的逻辑 —— Mali 只能导入。
