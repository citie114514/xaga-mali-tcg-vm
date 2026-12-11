# 进度与待办（诚实版）

> 最后更新：2026-12-11
>
> 规则：**没实测的不写「已完成」**。宁可写「待验证」，也不要让人照着做然后失败。

---

## 当前阶段

**情报收集完成，代码未开始。**

| 项 | 状态 |
|---|---|
| AtlasVM APK 逆向 | ✅ 完成，见 [`01-atlasvm-analysis.md`](01-atlasvm-analysis.md) |
| AtlasVM 启动命令还原 | ✅ 完成（从 classes3.dex 挖出完整参数） |
| AtlasVM GPU 架构还原 | ✅ 完成（三层工程，见 §3.6） |
| 确定 Mali 上可行的 Vulkan 后端 | ✅ 厂商 Mali + dma_heap 导入式分配 |
| 确定 TCG 性能天花板的大致量级 | 🟡 只有群内说法（8% → 10%+，理论 60%），未自测 |
| 打包形态设计 | ⬜ 未开始 |
| TCG 基线数字 | ⬜ 未开始 |
| 一键启动脚本 | ⬜ 未开始 |

---

## 路线选型：vmvga 还是 venus（2026-12-11 新增）

挖穿 AtlasVM 的 GPU 架构后，出现了两条可选路线。这是目前最重要的决策点。

| 维度 | vmvga + 宿主 DXVK（AtlasVM 路线） | venus + guest Vulkan（我们原计划） |
|---|---|---|
| DXVK 跑在哪 | 宿主（Android 侧，glibc） | guest（Windows） |
| 呈现通道 | vmvga 2D | virtio-gpu blob |
| 需要 udmabuf | **否** | 是 |
| 需要 guest Vulkan 驱动 | **否** | 是 |
| 需要换内核 | **否** | 是（CONFIG_UDMABUF） |
| Vulkan 后端 | Turnip（骁龙专属） | 厂商 Mali |
| **Mali 可用性** | ❌ 需换后端 | ✅ |

### vmvga 路线的障碍

AtlasVM 的宿主侧 DXVK 是 **glibc**，而 Mali 的 Vulkan 驱动是 **bionic**。
两者 ABI 不通，不能直接链接。

**三条可能的解法**：

1. **libhybris 桥接** —— MaliBridge / Mavk 用的就是这条。
   在 glibc 进程里加载 bionic 的 `libGLES_mali.so`。
   有现成实现可参考，但集成工作量大。
2. **宿主侧自己实现 Vulkan** —— 不现实。
3. **放弃 vmvga，走 venus** —— 就是原计划，需要解决 udmabuf。

### 当前倾向

**保持 venus 路线**，理由：

- 内核侧的障碍已经收敛到单一问题（`CONFIG_UDMABUF`），且找到了低风险解法（模块）
- vmvga 路线虽然架构简单，但 libhybris 桥接是全新的不确定性
- 已经积累的 venus 成果（设备枚举、内存分配、blob 协议全通）不会白费

**但如果 udmabuf 模块路线失败**，vmvga + libhybris 是明确的备选，
且 AtlasVM 的实现细节（三层架构）已经摸清，不是从零开始。

---

## 依赖项（来自 xaga 仓库，尚未完成）

本仓库的 GPU 部分**阻塞在** xaga 那边的一个问题上：

| 依赖 | 状态 |
|---|---|
| venus 设备内存分配 | ✅ 已通（`vkAllocateMemory` 三种类型全部成功） |
| venus 协议链路 | ✅ 已通（CREATE_BLOB / MAP_BLOB / SUBMIT_3D 全部正常） |
| venus 内存映射 | ❌ 只有第一页有 backing（边界精确在 4096 字节） |
| **根因** | ✅ **已定位**：宿主内核 `CONFIG_UDMABUF` 未开 |
| 渲染器侧准备 | ✅ 已修：需 API≥30 编译才会编进 udmabuf 路径 |
| venus 出帧率 | ❌ 等内核换好 |

详见 xaga 仓库的 `gpu/FINDING-venus-needs-udmabuf.md`、`gpu/PLAN-enable-udmabuf.md`。

**在映射问题修好之前，本仓库的 GPU 部分无法验证。**
可以先做 CPU 侧的 TCG 基线，那部分不依赖 GPU。

---

## 待办（按可并行性分组）

### A. 不依赖 GPU，可以立刻做

1. 搭 TCG 基线：`dhrystone` / `sysbench cpu` / `sysbench memory` / 开机到桌面耗时
2. 逐项试 `docs/02-tcg-tuning.md` §3 的开关，填实测表
3. 对比「x86_64 Windows 全 TCG」vs「Windows ARM64 + Prism 跑 x64」两条路
4. 设计打包形态：APK 壳 + assets zip + launcher + 首启解压

### B. 依赖 xaga 的 venus 修复

5. 把 xaga 的 venus-only virglrenderer 接进 TCG 的 QEMU 配置
6. guest 内跑 `vkcube` / `vkmark`，拿 TCG 下的帧率
7. 对比 KVM 与 TCG 的 GPU 帧率差（用来判断 CPU 侧吃了多少）

### C. 之后

8. DXVK 落地（D3D9 → D3D11 逐级）
9. 无 root 部署验证
10. 多机型适配（不同 Mali 代次的 heap 名称与 Vulkan 版本差异）

---

## 已知风险

| 风险 | 影响 |
|---|---|
| TCG 性能天花板可能远低于「能用」的门槛 | 群里说理论 60%，实际 10% 左右；这决定了产品是否成立 |
| Mali 的 Vulkan 版本因机型/驱动而异 | G610 是 1.4，老机型可能只有 1.1，DXVK 2.x 跑不了 |
| 内存 | TCG 下 guest 内存 + 翻译缓存 + GPU buffer 同时吃内存 |
| SELinux | 不同 ROM 策略不同，`/dev/dma_heap/*` 权限不一定一致 |
