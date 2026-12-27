# 给 AI 编程助手的说明

WidgetHub 是一套 Mac 桌面组件，用 Swift 和 SwiftUI 写成，没有第三方包，也没有 Xcode 工程。产品信息看 [llms.txt](llms.txt)，全部说明在 [llms-full.txt](llms-full.txt)，目录和编译细节看[开发说明](docs/DEVELOPMENT.md)。

## 编译

需要 Apple 芯片的 Mac、macOS 26 或更新版本、Xcode 命令行工具。

```bash
zsh WidgetHub/build.sh     # 只编译，生成 build/WidgetHub.app，不碰正在用的版本
zsh WidgetHub/package.sh   # 编译并生成 dmg
```

`WidgetHub/install.sh` 会替换用户正在用的 WidgetHub，运行前先问用户。

## 目录

- `WidgetHub/`：主程序、设置窗口和编译脚本
- `StorageWidget/`、`AIUsageWidget/`、`ClockWidget/`、`MenuBarWidget/`、`IPWidget/`、`TaskWidget/`、`CreaDuckWidget/`：7 个组件
- `Shared/`：共用的窗口、拖动和样式
- `VERSION`：版本号，只改这一处

各文件夹必须保持并排，脚本用相对路径找源码。

## 规则

- 做新组件前先读[组件标准](Shared/组件标准.md)，单独发布的组件另读[组件格式](Shared/组件格式.md)。
- 不要单独运行各组件自己的 `install.sh`，那会多装出一个独立软件。
- `Shared/WidgetHubInduction.swift`、`Shared/Modules/` 和 `CreaDuckWidget/CDK/` 是几款软件共用的副本，不要只在这里改。
- 磁盘空间监测、状态栏图标管理和 AI 完成提示不联网，不要给它们加网络请求。
- 密钥、`relay.json`、本机软件清单、任务名称和用量记录不进仓库。
- 修改版要保留 [NOTICE](出厂/WidgetHub/NOTICE) 要求的署名。
- 发布新版要一起更新 README、`docs/TUTORIAL.md`、`docs/FAQ.md`、`CHANGELOG.md` 和 `llms.txt`。`llms-full.txt`、`codemeta.json`、`CITATION.cff` 根据它们生成。
