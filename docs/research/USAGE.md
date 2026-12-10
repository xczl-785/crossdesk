# 研究版试用指南

[研究分支入口](README.md) · [当前状态](STATUS.md)

## 启动与权限

打开 `/Applications/CrossDesk Research.app`。它使用独立身份 `cn.crossdesk.research`，可与 `/Applications/CrossDesk.app` 分别安装。当前包使用 Apple Development 签名；首次从旧临时签名包更新后，可能需要重新允许外置磁盘访问、屏幕录制和辅助功能。研究版需要自己的屏幕录制与辅助功能授权；在 macOS 系统设置中认准研究版，不要重置正式版权限。

设备 ID、密码及可信设备来自研究版自己的配置，连接时以研究版界面显示为准。虚拟麦克风安装被禁用，出现相应提示可点“稍后”；具体受限功能见[能力边界](CAPTURE.md)。

数据绑定到编译时的 `/Volumes/新加盘/Program/CrossDesk/.research`，包括 `config/`、`cache/`、`logs/`、`tmp/`、`run/`。使用期间保留工程位置并挂载外置盘；仅复制应用包到另一台电脑不能得到可移植版本。不要清理正在使用的配置、锁和临时文件。

## 切换采集链路

研究版不设变量时默认使用 CGDisplayStream。要比较旧链路，先通过应用菜单退出研究版，再在终端执行：

```bash
CROSSDESK_MACOS_CAPTURE_BACKEND=screencapturekit \
  '/Applications/CrossDesk Research.app/Contents/MacOS/CrossDeskResearch'
```

要显式使用新链路，同样先退出，再执行：

```bash
CROSSDESK_MACOS_CAPTURE_BACKEND=cgdisplaystream \
  '/Applications/CrossDesk Research.app/Contents/MacOS/CrossDeskResearch'
```

变量仅影响这次启动的进程。选择在进程首次使用时固定；已有实例运行时再启动一个进程可能只是激活旧实例，不能据此判定切换成功。退出命令行启动的实例，再从 Finder 正常打开研究版即可恢复研究版默认值。普通构建的默认值不同，见[选择规则](CAPTURE.md)。

系统音频仍走独立 ScreenCaptureKit 流；开启音频时仍可能出现系统共享提示。右上角有没有图标不能单独证明正在使用哪条画面链路。

## 远程键盘

Caps Lock 按 Mac 当前的输入法设置处理；原生中英文切换和长按大写锁定的说明见[输入机制与边界](CAPTURE.md#键盘输入)。试用时在 Windows 远程窗口中连续短按，检查能否双向切换；该使用验证与本机注入实验分别记录在[状态页](STATUS.md)。无需为此更改 Windows 的输入法设置。

## 直连与问题反馈

研究版默认关闭 IP 监听；主动连接其他设备仍保留正常远端默认端口 52888。如果在研究版开启本机监听，默认监听端口为 52889，控制端需指定该端口；已有自定义配置以实际配置为准。设备 ID 连接沿用现有服务。

出现黑屏、断连或桌面重启时，记下发生时间、两端系统和版本、采集变量、分辨率/帧率/编码、是否开启系统音频，以及是否刚锁屏、唤醒或换屏。研究版日志在 `.research/logs/`，系统崩溃报告由 macOS 保存。对外反馈前删除密码、设备标识、地址和密钥等隐私内容。

先前崩溃的解释和验证范围见[状态与验证](STATUS.md)。当前安装版本和待确认事项以状态页为准。
