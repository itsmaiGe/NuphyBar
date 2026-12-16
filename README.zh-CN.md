<p align="center">
  <img src="Design/NuphyBarAppIcon.svg" width="128" height="128" alt="NuphyBar 标志">
</p>

<h1 align="center">NuphyBar</h1>

<p align="center">用兼容键盘的灯光显示本机 AI Agent 的运行状态。</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="https://github.com/itsmaiGe/NuphyBar/releases">下载与版本</a> ·
  <a href="https://x.com/Samoye">作者麦格</a>
</p>

NuphyBar 是一个原生的 macOS 菜单栏应用，用于汇总本机 AI Agent 的生命周期事件，并在兼容键盘上显示工作、等待确认、完成和错误状态。NuPhy 机型由固件本地生成动画；AULA F99 Pro 使用原厂固件显示临时整键纯色背光。

仅在本机运行：不读取按键，不保存提示词或回复，不上传数据，也不含任何统计埋点。

> [!NOTE]
> [最新发布版（`v0.5.13`）](https://github.com/itsmaiGe/NuphyBar/releases/latest)包含 macOS 应用安装包（支持 Air60 以及实验性 Halo75、AULA）和 Air60 `stable-v7` 固件。Halo75 固件需按 [`firmware/halo75-v2-ansi`](firmware/halo75-v2-ansi/README.md) 单独构建。

## 支持的键盘

| 准确型号 | 连接方式 | 固件要求 | 灯光区域 | 状态 |
|---|---|---|---|---|
| NuPhy Air60 V2 ANSI | 低功耗蓝牙 BLE | NuphyBar `stable-v7` | 右侧五颗 LED | 已发布 |
| NuPhy Halo75 V2 ANSI **QMK** | USB Raw HID | Halo75 专用补丁固件 | 左上角五颗 LED | 实验性 |
| NuPhy Halo75 V2 ANSI **QMK** | 低功耗蓝牙 BLE | Halo75 专用补丁固件 | 左上角五颗 LED | 实验性 |
| AULA F99 Pro（`AULA-F99Pro 5.0`） | 低功耗蓝牙 BLE | 原厂固件 | 整键 RGB 背光 | 实验性 |

> [!IMPORTANT]
> 固件与具体型号和 ANSI 布局严格对应。**切勿将 Air60 固件刷到 Halo、其他 Air 尺寸或 ISO 键盘上。** NuPhy IO 与 QMK 属于不同固件体系。AULA 使用原厂固件，无需刷机。

暂不支持 Air75 V2、Air96 V2、其他 Halo 尺寸、Gem80、Air／Halo V1、HE 和 NuPhy IO 机型。不支持 2.4 GHz 接收器；Air60 与 AULA 仅支持蓝牙。多台兼容设备同时连接时，按以下顺序选择一台控制：**Halo USB → Halo 蓝牙 → Air60 蓝牙 → AULA 蓝牙**。仅凭蓝牙设备名无法判断 NuPhy 是否已刷入自定义固件。

## 开始使用

系统要求：**macOS 14 或更新版本**（提供的打包流程面向 **Apple Silicon**）。

1. 从[最新发布版](https://github.com/itsmaiGe/NuphyBar/releases/latest)下载 DMG 安装包，或[从源码构建](#从源码构建)。
2. 将 `NuphyBar.app` 放入“应用程序”。当前构建为 ad-hoc 签名（未公证）；首次启动若被拦截，请通过右键“打开”并在**系统设置 → 隐私与安全性**中批准。
3. 按提示允许**输入监控**权限并重新打开应用。macOS 写入 HID 报告需要此权限；NuphyBar 不读取按键。
4. 连接兼容键盘：NuPhy 需先刷入[对应固件](#键盘固件)，AULA 保持原厂固件即可。
5. 打开菜单栏应用的**键盘**页，确认识别到的型号和连接状态。
6. 在 **Agent** 页启用接入。应用启动时会自动补齐已安装的 Codex 和 Claude Code 新事件；新增或变更的 Codex hooks 仍需在 Codex（`/hooks`）中审核信任后再开始任务。

## 灯光含义

| 状态 | Air60 蓝牙 | Halo75 蓝牙 | Halo75 USB | AULA 蓝牙 |
|---|---|---|---|---|
| 空闲 | 原厂灯效 | 原厂灯效 | 原厂灯效 | 原厂灯效 |
| 工作／思考 | 蓝色流光 | 红色慢呼吸 | 红色慢呼吸 | 红色常亮 |
| 执行工具 | 蓝色流光 | 红色慢呼吸 | 红色常亮 | 红色常亮 |
| 输出文字 | 蓝色流光 | 红色慢呼吸 | 黄色慢呼吸 | 黄色常亮 |
| 等待授权 | 琥珀色双脉冲 | 蓝色快呼吸 | 蓝色快呼吸 | 蓝色常亮 |
| 完成 | 绿色呼吸 | 绿色常亮 | 绿色常亮 | 绿色常亮 |
| 错误 | 琥珀色双脉冲 | 蓝色快呼吸 | 红色快闪 | 红色常亮 |

实际触发取决于各 Agent 提供的事件；普通 Codex hooks 不提供流式文字增量，因此**输出文字**仅支持通过协议或 CLI 触发，不会根据工具结束自动推断。

提交请求时任务开始，Agent 报告停止、完成或失败时任务结束。每个结束的任务都会显示约 15 秒的完成（或错误）灯，即使其他任务仍在工作，因为这正是需要你关注的任务；发出新请求会立即结束这段灯光，让键盘显示刚开始的工作。优先级为 `等待 > 错误 > 完成 > 执行工具 > 输出文字 > 工作中 > 空闲`。不是你发起的回合（例如 Codex 定时自动化）不会亮灯。

## 支持的 Agent

| Agent | 配置位置 |
|---|---|
| Codex | `~/.codex/hooks.json` |
| Claude Code | `~/.claude/settings.json` |
| Antigravity | `~/.gemini/config/plugins/nuphybar` |
| OpenCode | `~/.config/opencode/plugins/nuphybar.js` |
| Grok Build | `~/.grok/hooks/nuphybar.json` |
| Hermes | `~/.hermes/plugins/nuphybar`（`~/.hermes/config.yaml`） |
| OpenClaw | `~/.openclaw/hooks/nuphybar` |

安装器会保留无关的原有设置，遇到没有 NuphyBar 标记的同名文件时不会覆盖。

## 工作方式与已知限制

Agent 事件追加到本机事件日志，菜单栏应用把事件整理为任务后，仅向选中的键盘发送状态指令（不流式传输动画帧；NuPhy 动画在固件中运行，AULA 使用原厂纯色背光）。退出应用时会尽力向 NuPhy 键盘发送一次空闲状态恢复原厂灯效；AULA 键盘在 NuphyBar 停止发送颜色后会自行回到原厂灯效。

活动任务不设固定超时，以保证长任务持续亮灯。所属 Agent 进程退出时，应用会自动结束它的任务；如果进程仍在运行但没有发出结束或中断事件（例如在 Claude Code 中按 Esc），灯光会保持工作状态，直到该会话的下一次请求或 Agent 退出。

通过**键盘 → 恢复诊断 → 导出**可保存有容量上限的本地诊断日志，会话标识已做哈希处理，不含提示词或对话正文。实验性机型的实机验证进度见 [Halo 恢复验证](docs/recovery-validation.md) 和 [AULA 验证](docs/aula-recovery-validation.md)。

## 从源码构建

需要 **Swift 6.1 或更新版本** 及匹配的 macOS SDK：

```bash
git clone https://github.com/itsmaiGe/NuphyBar.git
cd NuphyBar
swift test
swift build -c release
./firmware/air60-v2/test.sh
./firmware/halo75-v2-ansi/test.sh
./script/package_release.sh
```

`./script/package_release.sh` 会在 `dist/` 生成 arm64 `.dmg`。只构建应用包可运行 `./script/build_app.sh`；构建、安装到 `~/Applications` 并启动可运行 `./script/build_and_run.sh`。SDK 与开发排错说明见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 键盘固件

- **Air60 V2 ANSI：** [`firmware/air60-v2`](firmware/air60-v2/README.md)（`stable-v7`，SHA-256 `c573c7939a53994b50f29313744f27f9af30b90cd064f13fc019f87710b89ac0`）。
- **Halo75 V2 ANSI QMK：** [`firmware/halo75-v2-ansi`](firmware/halo75-v2-ansi/README.md)（产物 `NuphyBar-Halo75-V2-ANSI.bin`，不可用 Air60 镜像替代）。
- **AULA F99 Pro：** 保持原厂固件，无需刷机。

刷写 NuPhy 前，请确认准确型号与 ANSI 布局、导出 VIA 键位、保留官方恢复固件并核对哈希。构建不会自动刷机。详见[中文固件指南](docs/AI_FIRMWARE_GUIDE.zh-CN.md)、[英文固件指南](docs/AI_FIRMWARE_GUIDE.en.md)及 [NuPhy 官方更新说明](https://nuphy.com/pages/update-instructions)。

## 贡献与许可

检查命令与新机型移植所需实机证据见 [CONTRIBUTING.md](CONTRIBUTING.md)。

应用代码、普通脚本与文档采用 [MIT](LICENSE) 许可；QMK／NuPhy 衍生固件采用 [GPL-2.0-or-later](firmware/LICENSE-GPL-2.0-or-later.md) 许可。品牌素材归原权利人所有（[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)），隐私与安全说明见 [SECURITY.md](SECURITY.md)。

NuphyBar 为独立社区项目，与 NuPhy、AULA、OpenAI、Anthropic 等厂商无隶属或官方背书关系。
