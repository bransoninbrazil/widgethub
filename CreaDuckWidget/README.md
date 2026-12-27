# CreaDuck 余额（CREADUCK-API 余额）

WidgetHub 基础组件包的一员，在本仓库里就能编译。

| 文件 | 做什么 |
|---|---|
| `main.swift`、`BalanceTile.swift` | 组件窗口和余额界面 |
| `CDShared.swift` | 文件位置、设置、余额读取 |
| `LowBalance.swift` | 积分不够时的提醒 |
| `Support.swift` | 界面用到的最少类型 |
| `Assets/Duck.png` | 图案 |

没装 CREADUCK-API 时显示“先安装 CREADUCK-API”，点一下打开 WidgetHub 设置。

**和 CREADUCK-API 的关系**

- CREADUCK-API 自己也带着这个组件，标识相同（`com.creaduck.widget`）。两边都开时，WidgetHub 只留一个。
- 「是否显示」存在 `~/Library/Application Support/CreaDuck/hub.json` 的 `showWidget`，两个软件共用。
- 登录由 CREADUCK-API 完成，没装它时余额组件只显示「登录」。WidgetHub 的设置里可以下载安装它。
