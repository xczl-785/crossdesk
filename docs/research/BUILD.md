# 本机研究版构建与检查

[研究分支入口](README.md) · [通用构建指南](../BUILD.md)

本页用于现有工作区的 Apple Silicon 研究构建。命令在仓库根目录的 Bash 中执行；本次只整理文档，没有重新构建、运行采集或更换已安装应用。

## 复用现有环境

本机环境脚本 `build/research-app/env.sh` 会引用 `build/research-env/env.sh`，配置工程内工具、包缓存、编译目录和临时目录。它们是忽略的本地准备成果，并未随 Git 分发；先确认文件存在，不能把以下步骤理解成任意新克隆均可直接运行的一键脚本。

```bash
cd '/Volumes/新加盘/Program/CrossDesk'
source build/research-app/env.sh
```

已准备的工具为 Xmake 3.1.3、Xcode/SDK 26.4；依赖配方含 Rust 1.92.0、CMake 3.x。环境脚本目前设置本机代理 `127.0.0.1:7890`。换机器或代理不可用时应先检查，不能把依赖下载失败认作代码编译失败。中文卷路径的 pkg-config 包装器在 `build/research-env/tools/pkg-config`，保留它直到确认工具链已不再需要。

本地缓存可复用；首次 Slint 依赖构建耗时较长。失败重试并不保证复用 Slint 内部增量结果。新环境需结合通用指南准备工具，并将 TMPDIR、Xmake 配置/包目录、Cargo/Rustup 和其他工具实际输出都设在工程内；本页没有提供完整的无缓存引导脚本。

## 配置、编译、打包

下列配置对应已安装研究版的选项。已有配置无须每次重新执行 `xmake f`；只是看文档也无需执行这些命令。

```bash
xmake f -p macosx -a arm64 -m release \
  -o build/research-app/build --target_minver=14.0 \
  --CROSSDESK_BUILD_DESKTOP=y --CROSSDESK_BUILD_CLI=n \
  --CROSSDESK_RESEARCH_BUILD=y --CROSSDESK_PORTABLE=n \
  --CROSSDESK_VERSION=1.7.8-research-20261203 --USE_CUDA=n \
  --MINIRTC_ENABLE_AOM=n --MINIRTC_INCLUDE_VIRTUAL_ICE_INTERFACES=n \
  --require=n -y
xmake require -j4 -y
xmake build -j4 crossdesk
bash apps/desktop/scripts/macos/pkgresearch.sh
```

MiniRTC 必须是仓库固定子模块提交，缺失时在已配置工程内输出的环境中运行 `git submodule update --init --depth=1 deps/submodules/minirtc`。不要为了本实验升级依赖版本。

程序输出在 `build/research-app/build/macosx/arm64/release/`；打包输出为 `build/research-app/dist/CrossDesk Research.app`。脚本只生成研究 `.app`、修正 Slint 依赖并做 ad-hoc 签名校验，不安装到 `/Applications`，不做正式 `.pkg` 的安装钩子、升级器或虚拟麦克风安装。重新安装前先退出研究版，目标只使用 `/Applications/CrossDesk Research.app`，保留正式版路径。重新签名后权限是否仍有效需实际确认。

包版本当前固定在 `pkgresearch.sh`，UI 版本由构建参数给定。以后恢复开发并发布新研究包时，应同时检查二者及源码提交记录，不能只改文档版本号。此包未作 Developer ID 签名和公证。

## 按改动选择检查

仅在恢复相关代码开发时运行适用项目，无需因文档修改重跑：

| 变动 | 检查入口 | 会做什么 |
| --- | --- | --- |
| 采集选择规则 | `bash apps/desktop/scripts/macos/testmacoscapturebackend.sh` | 普通/研究默认值、显式值、未知值和首次选择固定 |
| 帧适配与内存管理 | `bash apps/desktop/scripts/macos/testcgdisplayframe.sh` | NV12 stride、边界、范围转换和异步租约 |
| 采集生命周期、硬件编码 | `bash apps/desktop/scripts/macos/testcgdisplaystream.sh --hevc` | 实际录屏、停止/重启和 VideoToolbox HEVC |
| 研究隔离 | `bash apps/desktop/scripts/macos/testresearchprofile.sh` | 路径、端口和研究锁/IPC 等 |
| 最小 API 探针 | `bash apps/desktop/scripts/macos/probe_cgdisplaystream.sh` | 默认只检查 API/权限；加 `--capture` 才开始采集 |

这些脚本把输出放到各自工程内 `build/` 子目录。真实采集检查需要调用应用已有屏幕录制权限；缺权限不等于 backend 不可用。实际 backend 测试默认使用 `build/research-env/deps/spdlog-1.14.1/include`，也可通过 `SPDLOG_INCLUDE_DIR` 指向真实依赖。检查计数和编码字节，不保存截图或视频；它们不代替完整远程试用。

## 目录与证据保留

`build/research-app/logs/` 保留本机构建日志；`build-summary.json`、`installed-summary.json`、`official-before.json` 是本地摘要与安装前基线。它们不是冷启动必须存在的版本控制资料。已确认的结果与对应提交保存在[状态与验证](STATUS.md)，避免删除缓存后丢失全部解释。

保留后续可复用的工具和依赖缓存。清理前先确认没有构建进程或引用；正在运行研究版时不要清理 `.research/`。本次没有删除缓存。
