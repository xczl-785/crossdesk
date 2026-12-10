# CrossDesk macOS 研究分支

这里维护我们在 CrossDesk 上增加的 CGDisplayStream 采集和独立研究版说明。通用产品资料仍由[上游文档导航](../README.md)承载；本目录说明研究分支的差异，不代表上游已接受或发布这些功能。

| 你要做的事 | 从这里开始 |
| --- | --- |
| 使用已安装的研究版、切回旧链路、找日志 | [试用指南](USAGE.md) |
| 理解采集链路、隔离边界和代码位置 | [实现与能力边界](CAPTURE.md) |
| 复用本机环境构建、打包和运行针对性检查 | [研究版构建](BUILD.md) |
| 看当前进度、已有证据、还没验证什么、何时继续 | [状态与验证](STATUS.md) |
| 追溯早期探针数值和当时的说明 | [历史笔记](history/2026-12-03-notes.txt) |

2026-12-08 用户反馈最近几天试用不错；2026-12-10 明确授权同步上游并修复 Mac Caps Lock 中英文切换、推送和替换研究版。当前交付状态、验证范围及其他研究的恢复条件统一在[状态与验证](STATUS.md)维护。

## 工作区与来源

- 本地工程：`/Volumes/新加盘/Program/CrossDesk`。
- 自己的 fork：[xczl-785/crossdesk](https://github.com/xczl-785/crossdesk)，`origin` 指向它。
- 上游：[kunkundi/crossdesk](https://github.com/kunkundi/crossdesk)，`upstream` 指向它。
- 研究分支：`codex/macos-cgdisplaystream-research`。已安装研究版对应的代码提交见[状态与验证](STATUS.md)。
- 崩溃问题报告：[上游 issue #564](https://github.com/kunkundi/crossdesk/issues/564)。问题报告和代码 PR 是两件事；当前约定为验证后再申请 PR。

## 文档如何维护

使用步骤归 USAGE，机制和限制归 CAPTURE，构建操作归 BUILD，证据、反馈和后续条件归 STATUS。变动时修改对应正文，其他文件只保留导航，避免多份“当前状态”。历史笔记保留当时原文，不追加最新操作步骤。

根 README 和 `docs/README.md` 是入口；上游通用指南保持原有职责。研究构建的默认值、安装方式、数据目录和受限功能与上游指南不同，先看本目录。移动端、CLI、MCP、翻译和第三方子模块文档仍在各自模块，本次没有改写或重新验证它们的实现。

构建产物与本地证据留在工程 `build/`，运行数据留在 `.research/`，都不作为公共文档提交。设备 ID、密码、配对密钥、原始运行日志不得直接放进仓库。
