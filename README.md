# KeyGo

一款轻量的 macOS 原生快捷启动器。输入短别名回车即可启动应用、用指定浏览器直达网页或拼接关键词搜索；也支持直接查找已安装 App 与本机文件夹，以及为高频动作绑定全局快捷键。应用、网页、搜索与文件夹统一为「自定义指令」一处管理，新安装即预置百度、Google、GitHub、京东、淘宝搜索指令。

![KeyGo 原生启动器](docs/screenshots/launcher.png)

[官网下载 macOS 版](https://keygo.pages.dev/) · [GitHub Releases](https://github.com/sampoy/KeyGo/releases)

> 支持 macOS 14.0+（Apple Silicon 与 Intel）。当前测试版采用临时签名、尚未通过 Apple 公证；首次打开若被系统拦截，请在「系统设置 → 隐私与安全性」中选择「仍要打开」。

## 主要功能

- **自定义指令，一处管理**：应用、网页、搜索与文件夹统一在「自定义指令」中管理，支持按类型筛选与名称搜索。
- **短别名启动 App**：为常用应用设置短别名（如 `c` 打开 Chrome）；未命中别名时，可直接按名称搜索本机已安装应用。
- **指定浏览器直达网页**：可为每条网页别名单独绑定打开的浏览器，区分工作与个人环境。
- **关键词快速搜索**：内置百度、京东、淘宝、Google、GitHub、拼多多搜索预设，支持自定义 `{query}` 搜索模板；未命中别名和本地条目时自动回退至默认搜索引擎。
- **文件夹指令与本机检索**：通过系统 Spotlight 索引查找本机文件夹，回车用访达打开；也可为固定目录（如 `d` → 下载）设置文件夹指令直接打开，无需依赖索引。
- **新安装默认搜索指令**：预置 `B`（百度）、`G`（Google）、`GH`（GitHub）、`J`（京东）、`T` / `TB`（淘宝），不区分大小写，默认搜索引擎为百度。
- **智能排序与使用习惯记忆**：记录相同输入下的选择，常用结果优先置顶，历史权重逐渐衰减，支持关闭与清除。
- **Spotlight 索引检测**：在「通用设置 → 启动器 → 检测与设置」检测索引可用性，一键打开系统聚焦与键盘设置，并支持自定义文件夹搜索范围（主目录、桌面、下载、文稿、iCloud、外接硬盘及自定义目录）。
- **全局快捷键**：为常用应用、网页、搜索或文件夹指令绑定全局组合键，一键直达或唤起并预填搜索词。
- **输入法自动切换**：唤醒搜索框默认切换为英文输入，也可在设置中切换为中文。
- **纯本地存储与迁移**：全部配置保存在 `~/Library/Application Support/KeyGo/Settings.json`，支持 JSON 导入导出（导入前自动备份）以及基于 Sparkle 的应用内检查更新。

![KeyGo 自定义指令设置窗口](docs/screenshots/settings.png)

## 从源码构建

需要 macOS 14.0 或更高版本，以及包含 Swift 6.0 工具链的 Xcode。

```bash
git clone https://github.com/sampoy/KeyGo.git
cd KeyGo
open app/KeyGo.xcodeproj
```

在 Xcode 中等待 Swift Package Manager 自动拉取 `Sparkle` 依赖后，选择 `KeyGo` Scheme 即可构建并运行。也可通过命令行构建：

```bash
xcodebuild -project app/KeyGo.xcodeproj -scheme KeyGo -configuration Release build
```

## 反馈与许可

使用中遇到问题或有功能建议，欢迎在 [Issues](https://github.com/sampoy/KeyGo/issues) 中附上 macOS 版本与复现步骤。

[MIT License](LICENSE)
