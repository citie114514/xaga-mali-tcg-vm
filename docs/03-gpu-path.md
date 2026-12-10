# GPU 链路（复用 xaga 的 venus + dma_heap 栈）

> GPU 这一段与 KVM 路线**完全共用**。实现、补丁、踩坑记录都在
> [`xaga-windows-arm64-kvm/gpu/`](https://github.com/citie114514/xaga-windows-arm64-kvm/tree/master/gpu)。
> 本页只写「TCG 场景下要注意什么」。

---

## 1. 链路

```
Windows guest（x86_64，TCG 模拟 CPU）
  → DXVK（D3D9/10/11 → Vulkan）
    → virtio-gpu venus 协议
      → 宿主 virglrenderer 的 venus 渲染器
        → 厂商 Mali Vulkan（/vendor/lib64/egl/mt6895/libGLES_mali.so）
          → Mali-G610 / 任意 Mali GPU
```

宿主的 venus 渲染器需要**自己从 `/dev/dma_heap/*` 分配 dma-buf 再导入给驱动** ——
因为 Mali 只能导入、不能导出。

---

## 2. 已确认的事实（实测，可直接引用）

| 事实 | 依据 |
|---|---|
| Mali 能导入 dma-buf，不能导出 | `VkExternalMemoryProperties` dma_buf features = 0x4 |
| `system` / `system-uncached` / `mtk_mm` / `mtk_mm-uncached` 四个 heap 都能用 | `dmabuf_import_test`，**root 与非 root 一致** |
| Mali-G610 是 Vulkan **1.4.363**，DXVK 所需 9 项特性齐备 | 同上（含 `fillModeNonSolid` / `dualSrcBlend` / `textureCompressionBC` 等） |
| venus 设备枚举可以通 | guest 内 `vulkaninfo`：`Virtio-GPU Venus (Mali-G610 MC6)` / api 1.4.307 |
| `vkAllocateMemory` 可以通 | `venus_memtest`：三种内存类型全部 `VK_SUCCESS` |

## 3. 还没解决的（卡在这里）

| 问题 | 现象 |
|---|---|
| `vkMapMemory` 底层无 backing | 地址拿到了，写入即 fault |
| guest 会被打死 | `error: kvm run failed Bad address`，寄存器里能看到测试的填充值 0xA5 |
| 没有帧率数字 | 映射修好前拿不到 |

排查清单见 xaga 仓库的 `gpu/FINDING-venus-mali-import-fix.md` §5.2。

---

## 4. TCG 场景特有的注意点

1. **CPU 侧开销会吃掉 GPU 收益**
   群里那句「CPU 内存瓶颈又拖慢 GPU」在 TCG 下尤其成立。
   呈现路径上任何一次 CPU 回读（`wl_shm` / `memcpy`）都会被放大。
   参考 MaliBridge 的做法：用 AHardwareBuffer 呈现，避免 CPU 回读。

2. **WSI 需要 DRI3，而 Xvfb 没有**
   在 guest 里跑 `vkmark` 会报 `No DRI3 support detected`。
   绕法是 `MESA_VK_WSI_DEBUG=sw`（走软件 WSI 路径），代价是每帧多一次拷贝。

3. **`VN_PERF=no_fence_feedback` 是必需的**
   不加会卡在 ring seqno 等待。

4. **`RENDER_SERVER_EXEC_PATH` 必须设**
   venus proxy 默认 fork `/libexec/virgl_render_server`，Android 上没有这个路径，
   不设会静默失败（日志只有 `proxy: failed to exec ...`）。

---

## 5. 无 root 的边界

| 操作 | 无 root 可否 |
|---|---|
| 调厂商 Mali Vulkan（含 dma_buf 导入） | ✅ 可以 |
| 从 `/dev/dma_heap/*` 分配 | ✅ 可以 |
| 在 `/data/local/tmp` 建 unix socket | ❌ SELinux 拒绝（Enforcing） |
| 起 vtest 服务端 | ❌ 需要 root（因为要建 socket） |

**结论**：venus 走 virtio-gpu 通道时不需要 root；
走 vtest 通道时需要 root（但 vtest 本来也跨不了 VM 边界，见下）。

---

## 6. 一条已证伪的路

想用 DroidDeck 的 **vtest** 传输绕开 virtio-gpu：宿主跑
`virgl_test_server --venus --no-virgl`，guest 用 `VN_DEBUG=vtest` 连过来。

**不行。** vtest 用 `SCM_RIGHTS` 在 unix socket 上传递文件描述符，
而 TCP 中继（`vtcpbridge` + `vtcp2unix.py`）无法携带 fd：

```
MESA-VIRTIO: debug: invalid cmsghdr
```

跨 VM 边界只能走 virtio-gpu 的 blob 资源通道。
