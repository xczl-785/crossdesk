# 本机研究版构建与检查

[研究分支入口](README.md) · [通用构建指南](../BUILD.md)

本页用于现有工作区的 Apple Silicon 研究构建和研究版替换。命令在仓库根目录的 Bash 中执行；当前安装版本与验证结果由[状态页](STATUS.md)维护。

## 复用现有环境

本机环境脚本 `build/research-app/env.sh` 会引用 `build/research-env/env.sh`，配置工程内工具、包缓存、编译目录和临时目录。它们是忽略的本地准备成果，并未随 Git 分发；先确认文件存在，不能把以下步骤理解成任意新克隆均可直接运行的一键脚本。

```bash
cd '/Volumes/新加盘/Program/CrossDesk'
source build/research-app/env.sh
```

已准备的工具为 Xmake 3.1.3、Xcode/SDK 26.4；依赖配方含 Rust 1.92.0、CMake 3.x。环境脚本目前设置本机代理 `127.0.0.1:7890`。换机器或代理不可用时应先检查，不能把依赖下载失败认作代码编译失败。中文卷路径的 pkg-config 包装器在 `build/research-env/tools/pkg-config`，保留它直到确认工具链已不再需要。

本地缓存可复用；首次 Slint 依赖构建耗时较长。失败重试并不保证复用 Slint 内部增量结果。新环境需结合通用指南准备工具，并将 TMPDIR、Xmake 配置/包目录、Cargo/Rustup 和其他工具实际输出都设在工程内；本页没有提供完整的无缓存引导脚本。

## 配置、编译、打包

下列配置对应已安装研究版的选项。已有正确配置无须每次重新执行 `xmake f`；需要改版本或重新配置时，完整传入下面的研究开关和 `-o` 路径。不要只传一个新版本号：本机已观察到这种调用会将研究开关和输出目录重置为默认值。只是看文档无需执行这些命令。

```bash
xmake f -p macosx -a arm64 -m release \
  -o build/research-app/build --target_minver=14.0 \
  --CROSSDESK_BUILD_DESKTOP=y --CROSSDESK_BUILD_CLI=n \
  --CROSSDESK_RESEARCH_BUILD=y --CROSSDESK_PORTABLE=n \
  --CROSSDESK_VERSION=1.7.9-research-20261210 --USE_CUDA=n \
  --MINIRTC_ENABLE_AOM=n --MINIRTC_INCLUDE_VIRTUAL_ICE_INTERFACES=n \
  --require=n -y
xmake require -j4 -y
xmake build -j4 crossdesk
bash apps/desktop/scripts/macos/pkgresearch.sh
```

MiniRTC 必须是仓库固定子模块提交；同步上游后也要先更新子模块工作区，避免用旧依赖打包。缺失时在已配置工程内输出的环境中运行 `git submodule update --init --depth=1 deps/submodules/minirtc`。不要单独升级到子模块远端的最新版本。

程序输出在 `build/research-app/build/macosx/arm64/release/`；打包输出为 `build/research-app/dist/CrossDesk Research.app`。脚本只生成研究 `.app`、修正 Slint 依赖并使用 Apple Development 签名及校验，不安装到 `/Applications`，不做正式 `.pkg` 的安装钩子、升级器或虚拟麦克风安装。重新安装前先退出研究版，目标只使用 `/Applications/CrossDesk Research.app`，保留正式版路径。重新签名后权限是否仍有效需实际确认。

包版本和预期 UI 版本当前固定在 `pkgresearch.sh`，实际 UI 版本由构建参数给定。打包脚本会同时核对研究身份及预期 UI 版本，任一不符即拒绝打包；若配置使用其他输出目录，必须显式向脚本传入该目录。安装后还应从实际运行界面或启动日志核对 UI 版本，不能仅凭 Info.plist 版本和文件复制哈希判断源码已更新。以后恢复开发并发布新研究包时，应同时检查二者及源码提交记录，不能只改文档版本号。此包使用本机 Apple Development 证书，供本机研究试用；没有使用 Developer ID Application 签名或公证，不作为公开分发包。

## 开发证书签名

`pkgresearch.sh` 从钥匙串的有效代码签名身份中选择 Apple Development 证书；仅有一个候选时自动使用。多个候选时，设置 `CROSSDESK_RESEARCH_SIGN_IDENTITY` 为所选证书的 SHA-1 指纹或完整名称，再运行打包脚本。选择信息属于本机环境，不把个人证书名称或私钥写入仓库。

脚本在修改打包输出前确认身份；没有匹配证书、身份不明确、传入 `-` 或其他类型证书时均失败，不回退到临时签名。主应用保持 `cn.crossdesk.research`，Slint 库使用 `cn.crossdesk.research.slint`；二者使用同一证书，签后检查团队一致、签名有效且身份要求不绑定单次代码哈希。

本机环境和应用代码未变时，可直接重新执行打包脚本进行签名更新，无需重跑编译或采集检查。以后更新继续使用同一应用标识和开发团队；首次从临时签名切换到开发证书仍可能需要用户重新授权，不能保证已有权限自动继承。不要为了延续权限而保留临时签名的哈希要求，也不要改写系统授权数据库。

## 替换已安装研究版

先完成构建、打包及签名验证，再通过应用的退出操作关闭 `/Applications/CrossDesk Research.app`，不要仅依赖 `SIGTERM`。退出会中断当前研究版的远程会话；可以提前在本机准备好复制和启动操作。确认研究进程已退出，不停止正式版。

替换前核对新旧包的 `CFBundleIdentifier` 均为 `cn.crossdesk.research`，并将旧包保留到工程内 `build/research-app/` 的明确备份位置。用 `ditto` 将打包成果复制到 `/Applications/CrossDesk Research.app`，复制后重新运行 `codesign --verify --deep --strict`，核对版本及主程序哈希与打包成果一致，然后用 `open '/Applications/CrossDesk Research.app'` 启动。

不要删除或替换 `.research/`，也不要操作 `/Applications/CrossDesk.app`。新包启动失败时，先退出新研究进程，再从工程内备份恢复旧包。旧包仅在确认无需回退后清理。从旧临时签名首次切换到开发证书后，可能需要用户重新允许外置磁盘访问，并在系统设置中重新授予研究版屏幕录制或辅助功能权限；辅助功能开关显示开启但新包仍未获授权时，先确认条目为 `CrossDesk Research`；旧临时签名包的授权记录可能仍指向旧程序，需要用户关闭再开启该条目，必要时移除后重新添加当前安装包。只处理研究版条目，不全局重置权限。旧临时签名的代码身份绑定特定构建，改用一致开发证书的原因见 [Apple TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)。不得绕过 TCC 或借用正式版权限。研究版数据位于外置盘，若启动停在数据目录权限操作且没有新连接日志，先核对系统授权提示，不要直接认作服务或键盘修复失败。

安装摘要记录源码提交、MiniRTC 提交、包版本、主程序哈希、签名和正式版前后比对结果；不记录设备身份或运行凭据。

## 按改动选择检查

仅在恢复相关代码开发时运行适用项目，无需因文档修改重跑：

| 变动 | 检查入口 | 会做什么 |
| --- | --- | --- |
| Mac Caps Lock 注入 | `xmake build macos_caps_lock_test && xmake run macos_caps_lock_test` | 检查原生按下/松开、重复事件抑制、注入身份；不向用户会话发按键 |
| Mac 键盘捕获 | `xmake build macos_keyboard_capturer_test && xmake run macos_keyboard_capturer_test` | 检查 Caps Lock、Fn、Shift 的捕获事件转换 |
| 采集选择规则 | `bash apps/desktop/scripts/macos/testmacoscapturebackend.sh` | 普通/研究默认值、显式值、未知值和首次选择固定 |
| 帧适配与内存管理 | `bash apps/desktop/scripts/macos/testcgdisplayframe.sh` | NV12 stride、边界、范围转换和异步租约 |
| 采集生命周期、硬件编码 | `bash apps/desktop/scripts/macos/testcgdisplaystream.sh --hevc` | 实际录屏、停止/重启和 VideoToolbox HEVC |
| 研究隔离 | `bash apps/desktop/scripts/macos/testresearchprofile.sh` | 路径、端口和研究锁/IPC 等 |
| 最小 API 探针 | `bash apps/desktop/scripts/macos/probe_cgdisplaystream.sh` | 默认只检查 API/权限；加 `--capture` 才开始采集 |

这些脚本把输出放到各自工程内 `build/` 子目录。真实采集检查需要调用应用已有屏幕录制权限；缺权限不等于 backend 不可用。实际 backend 测试默认使用 `build/research-env/deps/spdlog-1.14.1/include`，也可通过 `SPDLOG_INCLUDE_DIR` 指向真实依赖。检查计数和编码字节，不保存截图或视频；它们不代替完整远程试用。

## 目录与证据保留

`build/research-app/logs/` 保留本机构建日志；`build-summary.json`、`installed-summary.json`、`official-before.json` 是本地摘要与安装前基线。它们不是冷启动必须存在的版本控制资料。已确认的结果与对应提交保存在[状态与验证](STATUS.md)，避免删除缓存后丢失全部解释。

保留后续可复用的工具和依赖缓存。清理前先确认没有构建进程或引用；正在运行研究版时不要清理 `.research/`。不因一次替换删除可复用缓存。
