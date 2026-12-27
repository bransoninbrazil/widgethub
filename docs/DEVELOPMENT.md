# WidgetHub 开发说明

给编译和修改代码的人看。普通用户请看[使用教程](TUTORIAL.md)。文中的路径都从仓库根目录算起。

Mac 桌面组件合集。对外只有一个软件 WidgetHub（组件开关），其他组件都装在它内部，由它统一启动、关闭和记住设置。

## 目录

| 文件夹 | 是什么 |
|---|---|
| `WidgetHub/` | 主程序（桌面开关、设置窗口）、基础组件包清单 `BasePack.json`、编译打包脚本 |
| `WidgetHub/Icons/` | 组件和软件自己的图标，文件名是程序名，`_default` 是备用 |
| `VERSION` | 版本号，只改这一处 |
| `StorageWidget/` | 储存空间（新名字：磁盘空间监测） |
| `ClockWidget/` | 世界时钟（最多八个城市，自己选）。城市库 `CityData.swift` 由 `城市库/生成.mjs` 生成 |
| `AIUsageWidget/` | AI 用量（Codex、Claude、Grok Bot 等），`AI用量.js` 是 iPhone 端 Scriptable 小组件 |
| `MenuBarWidget/` | 状态栏（新名字：状态栏图标管理）。部分代码改编自 Barback（MIT，见 `LICENSE-Barback.txt`） |
| `TaskWidget/` | 任务监测（新名字：AI 完成提示；Codex、OpenMausBot、Claude 的任务进度和闹钟） |
| `IPWidget/` | Claude IP 地址提醒器：上网的主 IP 和访问 Claude 时用的 IP，一眼看出一不一致 |
| `CreaDuckWidget/` | CreaDuck 余额（新名字：CREADUCK-API 余额），说明见文件夹里的 README |
| `Shared/` | 共用代码：`DesktopWindow.swift`（窗口、拖动、网格吸附）、`WidgetStyle.swift`（样式）、`WidgetHubInduction.swift`（WidgetHub Induction：每个组件都带，见到 WidgetHub 就收纳进去）；做新组件先读 `组件标准.md`；单独发布的组件另读 `组件格式.md`。`WidgetHubInduction.swift` 和 `Modules/` 是编译用的副本，不在这里改，见下面“出厂模块” |
| `UsageRelay/` | 可选的 Cloudflare Worker，把 AI 用量传给 iPhone |
| `PhoneClock/` | iPhone 端世界时钟（Scriptable） |

设置窗口里显示「新名字」。文件夹和程序名没有改。

各文件夹必须保持并排，安装脚本用 `../Shared` 这样的相对路径找源码。

## 编译和安装

需要：Apple 芯片的 Mac、macOS 26 或更新、Xcode 命令行工具（`xcode-select --install`）。没有第三方依赖，也没有 Xcode 工程。

```bash
git clone https://github.com/bransoninbrazil/widgethub.git
cd widgethub
zsh WidgetHub/install.sh      # 或者双击「安装WidgetHub.command」
```

三个脚本：

| 脚本 | 做什么 |
|---|---|
| `WidgetHub/build.sh` | 只编译，生成 `build/WidgetHub.app`，不碰正在用的版本 |
| `WidgetHub/package.sh` | 编译并生成安装包 `build/WidgetHub-版本.dmg` |
| `WidgetHub/install.sh` | 编译并装到 `/Applications/WidgetHub.app`。源码没变的组件沿用已装好的程序，避免重新授权。旧版改名后放在 `~/Library/Application Support/WidgetHub/旧版本` |

## 使用

- 装好打开后，桌面上就是组件开关，开机自动打开（可以在设置里关）。
- 电源圆环只管收起或显示全部组件，不会弹出设置。
- 开关右上角的方格图标打开气泡框：一个组件一个圆按钮，点一下显示或隐藏。
- 旁边的齿轮、右键开关选「设置…」，或者再打开一次 WidgetHub，会出现设置窗口：决定哪些组件放进气泡框，还有开机启动、CREADUCK-API。
- 设置里「AI 用量」那行有「一键配置」：依次打开还没登录的网页，登录好一个自动开下一个，不用 AI，不扣用量。
- 另外下载的组件放进 `~/Library/Application Support/WidgetHub/Widgets/`，会出现在设置的列表里，第一次使用要确认。齿轮上有白点表示有组件等确认。
- CREADUCK-API 已经装了就显示「打开」，没装才显示「下载并安装」。发布信息读 `https://api.creaduck.com/downloads/creaduck-api/latest.json`（`version`、`url`、`sha256`），校验通过后放进「应用程序」。
- 3.0 之前装在 `~/Applications`、用 LaunchAgent 开机启动。新版第一次打开会退出旧版并停用旧的开机启动，设置沿用。

## 注意

- 不要单独运行各组件自己的 `install.sh`，那会多装出一个独立软件。
- AI 完成提示可以读云端对话自己写的状态文件，文件夹要自己设：`defaults write local.taskwidget cloudTasksFolder <文件夹>`，没设就不读。
- 刚克隆时文件时间都是新的，所以第一次会全部重新编译，状态栏等组件可能需要重新授权。
- 自己电脑上的签名是临时签名（ad-hoc），没有 Apple 开发者证书和公证。DMG 发给别人时，第一次打开会被系统拦下。

检查用脚本：`检查状态栏.command`（只读）、`TaskWidget/检查任务监测.command`（会响一次测试闹钟）。

### 可选：iPhone 显示 AI 用量

1. 用 Cloudflare 部署 `UsageRelay/worker.js`，绑定一个名为 `USAGE` 的 KV。
2. 把 Worker 地址填进 Mac 的 `~/Library/Application Support/AIUsageWidget/relay.json`。里面的 `id` 相当于密码，不要提交到仓库。
3. iPhone 装 Scriptable，使用 `AIUsageWidget/AI用量.js`。

不部署也能用，数据改走 iCloud。新安装时手机同步默认关闭，在 AI 用量的右键菜单里打开“同步到 iPhone”。

## 出厂模块

编译不依赖别的仓库。下面几个文件是 gitmefive 出厂模块的副本，几款软件共用同一份，请不要只在这里改：

| 文件 | 做什么 |
|---|---|
| `Shared/WidgetHubInduction.swift` | 让 WidgetHub 认出并收纳组件 |
| `Shared/Modules/Charter.swift` | 章程：核对作者、许可和法律文件 |
| `Shared/Modules/Adslot.swift` | 广告位 |
| `Shared/Modules/Induction.swift` | 让 CREADUCK-API 认出并收纳软件 |
| `CreaDuckWidget/CDK/` | 登录 CREADUCK 账号、读取余额和模型 |

`出厂/生成.mjs` 要用到没有放在这里的章程工具，平时编译用不到它。

## 许可

AGPL-3.0，全文见 `LICENSE`，署名要求见 `出厂/WidgetHub/NOTICE`。第三方代码：Barback（MIT，`MenuBarWidget/LICENSE-Barback.txt`）、Zstandard（BSD-3-Clause，`TaskWidget/zstd/LICENSE-zstd.txt`）。

## 不进仓库的内容

安装和诊断结果（`*结果.txt`）、`TaskWidget/云端任务/`、各组件在本机生成的用量缓存和日志、编译产物、密钥。前几项含本机软件清单、任务名称和使用记录。
