# 实现与能力边界

[研究分支入口](README.md) · [构建操作](BUILD.md)

## 改动目标和选择规则

在已有 `ScreenCapturer` 接口后增加独立 CGDisplayStream 实现，复用 MiniRTC 编码与传输；原 ScreenCaptureKit 实现保留。研究版用于本机比较两种采集方式，没有复制 UU 实现，也未确认 UU 当前实际使用哪种方式。

`CROSSDESK_MACOS_CAPTURE_BACKEND` 精确区分大小写，进程首次读取后固定：

| 环境变量 | 普通构建 | `CROSSDESK_RESEARCH_BUILD=y` 研究构建 |
| --- | --- | --- |
| 未设置或空字符串 | ScreenCaptureKit | CGDisplayStream |
| `cgdisplaystream` | CGDisplayStream | CGDisplayStream |
| `screencapturekit` | ScreenCaptureKit | ScreenCaptureKit |
| 其他值 | ScreenCaptureKit | ScreenCaptureKit |

未知值会回到 SCK；它不是选择 CG 失败后的自动恢复机制。仅设置采集变量不会将普通应用变成隔离研究版。

## 画面如何进入原有编码链路

CGDisplayStream 通过串行回调提供 IOSurface，帧适配器包装成 NV12 CVPixelBuffer，交给原有 MiniRTC / VideoToolbox。使用有限范围 BT.601、sRGB 和现有 4K 像素预算；流队列深度为 5，最多保留 3 个活动 surface 租约。4K 像素预算不等于已验证持续 4K60 性能。

租约随 CVPixelBuffer 最终释放而结束，因为异步编码器可能只保留像素缓冲。停止会隔离拥有者回调并等待停止事件和队列排空；超时延迟清理只保留 session，避免回调访问已销毁 backend。实现覆盖停止/重启、暂停/恢复、帧率变更及同会话屏幕选择；选中屏幕回来或物理尺寸变化时重试，新屏幕通过既有空闲刷新约定加入。完整系统场景的验证范围见[状态与验证](STATUS.md)。

旧 API 函数和键通过动态符号查找使用，避免新 SDK 对废弃声明的直接依赖。早期探针使用 macOS 14 部署目标；实际应用也以 14.0 为最低目标。API 在本机可用不代表未来系统兼容，也不代表绕过 WindowServer。

## 用户能观察到的差异

| 能力 | 研究版情况 |
| --- | --- |
| 画面采集 | 默认 CG，可显式切回 SCK |
| 隐私屏、本地输入屏蔽 | CG 模式明确不支持；原 SCK 行为保留 |
| 系统音频 | 仍使用独立 SCK 流 |
| 虚拟麦克风输出和共享驱动安装 | 研究 profile 禁用 |
| 自动启动、后台 daemon、自动更新安装、正式版权限迁移 | 研究 profile 禁用 |
| 数据、设备身份、实例锁、激活 IPC | 使用工程内独立目录与命名 |

隔离是为了避免试用触碰已安装正式版。包名和进程名独立不代表已经验证所有双应用并发场景；不要将研究打包改成正式安装器。

## 键盘输入

Mac 被控端将远程 Caps Lock 按下、松开转换为原生 `NX_SYSDEFINED` 辅助键事件，由 macOS 按当前输入法设置解释，不直接强制翻转 HID 大写锁定。启用 Caps Lock 切换输入源时，短按用于中英文切换、长按仍由系统决定是否开启大写锁定；未启用该设置时不替用户修改设置。按住时的重复 down 和未配对的 up 不产生额外事件，释放与失焦清理仍使用同一接收入口。

原生事件保留 CrossDesk 注入标记和本进程身份，沿用隐私输入过滤规则；没有为了这次修复放行本地系统键。普通字符和其他修饰键的注入路径保持原有实现。

实现由 [SendKeyboardCommand](../../apps/desktop/src/platform/macos/input/keyboard/keyboard_capturer.cpp) 和 [CreateMacCapsLockEvent](../../apps/desktop/src/platform/macos/input/keyboard/macoscapslockevent.mm) 负责；[回归检查](../../apps/desktop/tests/macoscapslocktest.mm) 检查事件协议及身份。真实系统和远程链路的验证范围见[状态页](STATUS.md)。

## 代码入口

以下相对链接均指向仓库源码；修改机制时先核对实现，再更新本页。

- [选择规则](../../apps/desktop/src/platform/macos/screen_capturer/macoscapturebackend.h)与[工厂](../../apps/desktop/src/platform/macos/screen_capturer/screen_capturer_factory.cpp)。
- [CG 采集实现](../../apps/desktop/src/platform/macos/screen_capturer/screencapturercgdisplaystream.mm)与[帧生命周期](../../apps/desktop/src/platform/macos/screen_capturer/cgdisplayframe.mm)。
- [隐私能力限制](../../apps/desktop/src/platform/macos/privacy/privacy_backend_mac.mm)。
- [研究 profile](../../apps/desktop/src/common/researchprofile.h)与[Xmake 开关](../../apps/desktop/xmake/options.lua)。
- [路径管理](../../apps/desktop/src/path_manager/path_manager.cpp)、[macOS 路径](../../apps/desktop/src/platform/macos/path_backend.cpp)、[实例锁](../../apps/desktop/src/platform/common/posix_single_instance.cpp)、[激活 IPC](../../apps/desktop/src/platform/common/posix_instance_activation.cpp)。
- [研究打包](../../apps/desktop/scripts/macos/pkgresearch.sh)。

配置与身份、自动启动、更新、权限迁移及虚拟麦克风的 research 条件散布在对应原模块；可搜索 `CROSSDESK_RESEARCH_BUILD` 追踪，不要只改包名就认为隔离完整。上游 GUI 和连接架构参见[文档导航](../README.md)。
