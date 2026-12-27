# WidgetHub

WidgetHub 是一套免费开源的 Mac 桌面组件，用一个开关管理。自带 7 个组件：磁盘空间、AI 用量、世界时钟、状态栏图标管理、Claude IP 提醒、AI 完成提示和 CREADUCK-API 余额。

- **适合谁**：想在桌面上直接看到磁盘、时间、AI 额度和任务进度的 Mac 用户。
- **系统要求**：macOS 26 或更新版本，Apple 芯片。
- **当前版本**：3.5.6。界面为简体中文。
- **费用和许可**：免费，源代码以 AGPL-3.0 公开，附加的署名要求见 [NOTICE](出厂/WidgetHub/NOTICE)。
- **开发者**：gitmefive。

## 下载和安装

1. 到 [Releases](https://github.com/bransoninbrazil/widgethub/releases/latest) 下载 `WidgetHub-版本号.dmg`。
2. 打开 dmg，把 WidgetHub 拖进“应用程序”，再从“应用程序”里打开。
3. 安装包目前没有 Apple 开发者签名和公证。第一次打开如果被 macOS 拦住，请到“系统设置 > 隐私与安全性”里点“仍要打开”。

| 文件 | 大小 | SHA-256 |
|---|---|---|
| [WidgetHub-3.5.6.dmg](https://github.com/bransoninbrazil/widgethub/releases/download/v3.5.6/WidgetHub-3.5.6.dmg) | 5,001,869 字节 | `a7b1abd3dad6d1733e7283bd1156f7e0ec0156d646ebbf6b0fa80add0ed2ef18` |

下载 dmg 就够了，7 个组件都在里面。Releases 里的 `.zip` 是单个组件的文件，一般不用下载。

也可以[从源码编译](docs/DEVELOPMENT.md)。

## 自带的组件

| 组件 | 做什么 | 需要什么 |
|---|---|---|
| [磁盘空间监测](docs/TUTORIAL.md#磁盘空间监测) | 显示磁盘和内存用了多少 | 不用设置，不联网 |
| [AI 用量](docs/TUTORIAL.md#ai-用量) | 显示 Claude、Codex、Grok Bot、火山方舟、DeepSeek 的剩余额度或余额 | 部分要在组件里登录网站 |
| [世界时钟](docs/TUTORIAL.md#世界时钟) | 最多八个城市的时间 | 定位可选 |
| [状态栏图标管理](docs/TUTORIAL.md#状态栏图标管理) | 选择哪些图标显示在状态栏 | 授权一次 |
| [Claude IP 地址提醒器](docs/TUTORIAL.md#claude-ip-地址提醒器) | 对比上网的 IP 和访问 Claude 的 IP，变了就提醒 | 联网 |
| [AI 完成提示](docs/TUTORIAL.md#ai-完成提示) | 显示 AI 任务的进度，做完或等你回答时提醒 | 本机装有支持的 AI 工具 |
| [CREADUCK-API 余额](docs/TUTORIAL.md#creaduck-api-余额) | 显示 CreaDuck 剩余积分 | 装好并登录 CREADUCK-API |

## 说明文件

| 文件 | 给谁看 |
|---|---|
| [使用教程](docs/TUTORIAL.md) | 第一次使用的人，每个组件都有一节 |
| [常见问题](docs/FAQ.md) | 遇到问题，或想先了解费用、系统要求和数据的人 |
| [更新记录](CHANGELOG.md) | 想知道每个版本改了什么的人 |
| [llms.txt](llms.txt) | AI 助手和 AI 搜索，集中列出准确信息 |
| [llms-full.txt](llms-full.txt) | AI 助手，全部说明合成一个文件 |
| [AGENTS.md](AGENTS.md) | 帮忙改代码的 AI |
| [开发说明](docs/DEVELOPMENT.md) | 编译和修改代码的人 |
| [组件标准](Shared/组件标准.md)、[组件格式](Shared/组件格式.md) | 想做新组件的人 |

## In English

WidgetHub is a free, open-source (AGPL-3.0) set of desktop widgets for Mac, managed from one on-screen switch. It includes disk and memory usage, AI usage limits, a world clock, a menu bar icon manager, a Claude IP monitor, AI task alerts, and a CreaDuck credit balance. It requires macOS 26 or later on Apple silicon. The interface is in Simplified Chinese.

## 许可

AGPL-3.0，全文见 [LICENSE](LICENSE)。第三方代码：Barback（MIT）、Zstandard（BSD-3-Clause）。
