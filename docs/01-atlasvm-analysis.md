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
