# TCG 性能调优

> **本页大部分是待验证项。** 只有标注「已实测」的才是我们自己在设备上量过的。
> 不把别人的说法当成自己的结论。

---

## 1. 现状基线

还没建立。**第一件要做的事是拿到基线数字**，否则所有「优化」都是猜。

建议基线指标（三档，从便宜到贵）：

| 指标 | 怎么量 | 说明 |
|---|---|---|
| TCG 翻译速度 | guest 内 `dhrystone` / `sysbench cpu` | 纯 CPU，不受 GPU 影响 |
| 内存带宽 | guest 内 `sysbench memory` | TCG 的内存瓶颈通常是主因 |
| 端到端 | 开机到桌面时间 + 一个固定程序完成时间 | 最有说服力 |

---

## 2. 已知线索（来源：QQ 群「宛」，2026-12-05，**未实测**）

原话摘录：

- 「我一次做了**六个补丁**给 tcg」
- 「之前大概 **8%** …… 现在 **10%** 肯定有了」
- 「**理论上 tcg 可以达到 60% 的速度**，但是最完美的很难达到」
- 「**cpu 内存瓶颈又拖慢 gpu**」
- 「说实话要**剥离 tcg** 就能很快了，我正在剥离一些用不到的地方直接原生运行」
- 「我已经把 **STRL** 全都改了一遍了」

解读：

1. 他那 6 个补丁带来的是 **8% → 10%** 量级，**不是翻倍**。别期待奇迹。
2. 「剥离 TCG、能原生的部分直接原生跑」是比微调补丁更大的杠杆
   —— 本质上是把跨架构翻译的面积缩小。
3. 「CPU 内存瓶颈拖慢 GPU」意味着：**TCG 下 GPU 加速的收益会被 CPU 翻译吃掉**。
   这也是为什么 GPU 要先做对，再谈快。

---

## 2.5 AtlasVM 的实际配置（已知基线，2026-12-11）

从 DEX 还原出的真实参数（详见 [`01-atlasvm-analysis.md`](01-atlasvm-analysis.md) §3.4）：

```
-accel tcg,thread=multi,split-wx=off,tlb-initial-entries=1024
-cpu   Skylake-Client
-smp   6,cores=6,threads=1,sockets=1
-m     1024
```

**这是一条已经验证过「能跑起来」的基线**，比从零试参数高效得多。

### 值得注意的三个选择

| 选择 | AtlasVM 的值 | 为什么值得关注 |
|---|---|---|
| `split-wx` | **off** | 安全上 on 更好，性能上 off 可能更快（少一次内存映射切换）。AtlasVM 选了 off |
| `tlb-initial-entries` | **1024** | 默认通常更小，加大能减少 TLB 未命中 |
| `-cpu` | **Skylake-Client** | 不用 `max`、不用 `qemu64`，选具体型号 |

### 我们的实测应该从这条基线开始

不要从默认参数开始试，而是：

1. 先跑一次 AtlasVM 的这套参数，拿基线数字
2. 然后逐项改动，看每一项的增量
3. 只保留有正向收益的改动

这样每一步都有对照，不是盲试。

---

## 3. 值得试的 QEMU 开关（待逐项实测）

按预期收益排序。**每项都要单独测，不要一次改一堆。**

### 3.1 多线程 TCG

```sh
-accel tcg,thread=multi
```

ARM 上 MTTCG 是默认，但**显式写出来**能避免不同版本行为差异。
`thread=single` 用于对照。

**AtlasVM 用的是 `thread=multi`。** 可以先沿用，再测 `single` 看差多少。

⚠️ 已知限制（QEMU 二进制里的报错文本）：
`No MTTCG when icount is enabled` —— **`-icount` 与 `thread=multi` 互斥**。

### 3.2 翻译缓存大小

```sh
-accel tcg,tb-size=512        # 默认 32（MB）
```

TB 缓存越大，重复翻译越少。代价是内存。
**建议梯度实测：32 / 128 / 256 / 512 / 1024。**

**AtlasVM 的 UI 里有 `tbSizeMiB` 这个可调项**（从 DEX 字符串池提取到），
说明他们认为这一项值得让用户调 —— 优先级高。

⚠️ 注意区分两个不同的东西：
- `tb-size` —— 翻译缓存（TB = translation block）
- `tlb-initial-entries` —— TLB 条目数（地址翻译缓存）

**AtlasVM 把 `tlb-initial-entries` 设成了 1024**，这是另一项独立调优。

### 3.3 CPU 型号

```sh
-cpu Skylake-Client   # AtlasVM 的选择
-cpu max              # 对照
-cpu qemu64           # 对照
```

`-cpu max` 暴露全部特性，可能让 guest 走更慢的代码路径；
固定一个具体型号有时反而更快。

**AtlasVM 选的是 `Skylake-Client`**，不是 `max`。
这印证了「具体型号可能比 max 快」的猜测 —— 但仍需实测对比三个选项。

### 3.3b split-wx

```sh
-accel tcg,split-wx=off    # AtlasVM 的选择
-accel tcg,split-wx=on     # 更安全，可能更慢
```

`split-wx` 把可写页和可执行页分开（W^X），更安全但可能有性能代价。

**AtlasVM 选了 `off`。** 这是安全与性能的权衡，
我们复现时可以先跟随，但要知道这个取舍。

### 3.4 内存后端

```sh
-m 4096 -mem-prealloc
-object memory-backend-ram,size=4G,prealloc=on
```

TCG 下缺页开销被放大，预分配常常有收益。

### 3.5 半虚拟化设备

```sh
-device virtio-blk-pci,...        # 而不是 ide/sata
-device virtio-net-pci,...
-device virtio-gpu-pci,...
```

virtio 的 MMIO 次数远少于模拟硬件，TCG 下收益比 KVM 下更明显。

### 3.6 icount（慎用）

```sh
-icount shift=auto
```

让时间确定化，**通常会变慢**。只在需要复现问题时用。

---

## 4. 非 QEMU 层面的杠杆（可能比调参更大）

1. **减少翻译面积**：能跑原生 ARM64 的就别走 x86。
   Windows 11 ARM64 guest + x64 程序走系统自带 Prism 模拟，
   可能比「整个 x86_64 Windows 全走 TCG」快得多 —— **值得实测对比**。
2. **减少内存拷贝**：TCG 下每次跨架构内存访问都是开销。
   GPU 呈现路径上的 CPU 回读要尽量避免（这也是 MaliBridge 用 AHB 而不是 `wl_shm` 的原因）。
3. **降低分辨率与色深**：GPU 侧的固定开销在 TCG 下占比更小，反而是 CPU 侧的合成开销更痛。

---

## 5. 实测记录表（填空用）

| 日期 | 配置变更 | 指标 | 数值 | 相对基线 |
|---|---|---|---|---|
| | 基线 | | | 1.00× |
| | | | | |

**规则：一次只改一项，改完必须量，量完必须记。**
没有对照数字的「优化」一律不算。
