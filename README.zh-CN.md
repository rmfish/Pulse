# Pulse

用 SwiftUI 和 AVFoundation 构建的轻量级 macOS Navidrome 播放器。最低目标为 macOS 26，浮动导航和播放条使用系统 Liquid Glass。

[English](README.md) | **简体中文**

## 截图

| <img src="docs/screenshots/home.png" width="480"> | <img src="docs/screenshots/albums.png" width="480"> |
| :--: | :--: |
| **主页** — 精选推荐、最近播放和电台推荐，播放条浮在内容之上。 | **专辑** — 自适应封面网格，点星标即可收藏。 |

| <img src="docs/screenshots/artists.png" width="480"> | <img src="docs/screenshots/songs.png" width="480"> |
| :--: | :--: |
| **艺人** — 左侧艺人列表、右侧作品，当前曲目以粉色高亮。 | **歌曲** — 可排序的表格：标题、时长、艺人、专辑、类型、评分和播放次数。 |

| <img src="docs/screenshots/search.png" width="480"> | <img src="docs/screenshots/queue.png" width="480"> |
| :--: | :--: |
| **搜索** — 最佳结果卡片，下方按艺人、专辑、歌曲分区。 | **播放队列** — 侧栏展示正在播放、接下来和历史记录。 |

| <img src="docs/screenshots/album.png" width="480"> | <img src="docs/screenshots/immersive.png" width="480"> |
| :--: | :--: |
| **专辑详情** — 大封面、随机 / 播放 / 收藏按钮和完整曲目列表。 | **沉浸播放** — 封面驱动背景，右侧为自动连播和自动过渡队列。 |

## 功能

- 原生 SwiftUI 应用，单个 Swift 工具链即可构建，不需要 Xcode 工程，也没有 Electron 运行时。
- 从 Navidrome 串流：优先请求原始音频，播放失败时自动尝试 MP3 转码，转码需要服务器支持。
- 下载曲目后可离线播放；服务器或钥匙串暂时不可用时，已下载的曲库仍可浏览。
- 浏览专辑、艺人、歌曲、类型、播放列表与收藏，搜索按最佳结果和分区展示。
- 沉浸播放页：封面颜色驱动背景，带时间戳的歌词随播放高亮滚动，点击歌词可跳转。
- 菜单栏迷你播放器、系统播放控制，以及跟随页面切换的浮动播放条。
- 播放列表导入与导出。
- 密码默认保存在 macOS 钥匙串；取消勾选「在钥匙串中记住密码」可仅在本次运行中连接。
- 浮动导航与播放条使用 Liquid Glass，动画遵循系统的「减少动态效果」设置。

## 下载与安装

从 [Releases](https://github.com/rmfish/Pulse/releases) 下载最新的 `Pulse-*-macos-arm64.dmg`，打开后把 `Pulse.app` 拖入「应用程序」。

当前 Release 为 Apple Silicon 构建，使用 ad hoc 签名；首次打开时请右键选择「打开」，或执行：

```sh
xattr -dr com.apple.quarantine /Applications/Pulse.app
```

## 从源码构建

需要 Xcode 或 Command Line Tools 提供的 Swift 6 工具链和 macOS 26 系列 SDK。

```sh
./build.sh
open dist/Pulse.app
```

构建脚本编译 `Sources/Pulse/*.swift`，在 `dist/` 生成本地签名的应用。若钥匙串中只有一个有效的代码签名身份，构建会自动使用它；若存在多个，请用 `PULSE_SIGN_IDENTITY` 指定同一个证书名称或指纹。没有证书时会使用 ad hoc 签名，重新构建后可能再次请求钥匙串授权。`PULSE_SWIFTC` 可覆盖编译器路径。

## 连接 Navidrome

点「连接音乐库」，填写你自己的 Navidrome 服务器地址、用户名和密码。默认把密码保存在 macOS 钥匙串中。取消勾选「在钥匙串中记住密码」可仅在本次运行中连接，连接和断开都无需访问钥匙串。之前保存的连接仍可在下次启动时恢复。

可通过侧栏底部的齿轮更换 HTTPS 服务器或断开连接。如果暂时无法读取钥匙串，已下载的曲目仍可在离线模式浏览和播放。通过「重新连接」恢复在线功能。连接页的「重试已保存的连接」会再次尝试读取钥匙串并恢复队列。

从专辑或搜索结果选择歌曲即可建立播放队列。菜单栏的 Pulse 图标可打开迷你播放器，调整进度和音量，或重新打开主窗口。

首页的「最近添加」可横向浏览，下方展示全部专辑。点击浮动播放条的歌名或侧栏的「正在播放」可打开沉浸封面，点击歌词图标可打开歌词。Navidrome 返回时间戳时，歌词会随播放进度高亮并滚动，点击一句可跳转到对应位置。普通歌词可手动滚动。封面背景会随播放进度缓慢变化，并遵循系统的「减少动态效果」设置。

## 快捷键

| 应用内快捷键 | 操作 |
| --- | --- |
| <kbd>⌘F</kbd> | 搜索 |
| <kbd>空格</kbd> | 播放 / 暂停 |
| <kbd>⌥⌘←</kbd> / <kbd>⌥⌘→</kbd> | 上一首 / 下一首 |

## 发布

推送 `v*` 标签会触发 GitHub Actions，在 macOS 26 runner 上构建并把 dmg 上传到对应的 Release：

```sh
git tag v0.1.1
git push origin v0.1.1
```

也可以手动运行工作流并指定标签。工作流会安装 Swift 6.4.2 工具链、选择 Xcode 26、使用 ad hoc 签名，并上传 `Pulse-<版本>-macos-<架构>.dmg`。
