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
| 确定 Mali 上可行的 Vulkan 后端 | ✅ 厂商 Mali + dma_heap 导入式分配 |
| 确定 TCG 性能天花板的大致量级 | 🟡 只有群内说法（8% → 10%+，理论 60%），未自测 |
| 打包形态设计 | ⬜ 未开始 |
| TCG 基线数字 | ⬜ 未开始 |
| 一键启动脚本 | ⬜ 未开始 |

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
