# Pulse · macOS 原生 Navidrome 音乐播放器

[English](README.md) · **简体中文**

Pulse 是一款轻量级 Mac 音乐客户端。用熟悉的 Apple Music 风格界面，听自己收藏在 NAS 或服务器上的音乐。出门前下载喜欢的歌，听到想重温的一句就点歌词跳回去，工作时从 Mac 菜单栏切歌。

**[下载 Apple Silicon 版](https://github.com/rmfish/Pulse/releases/latest)** · macOS 26 及以上 · 简体中文界面 · 需要 Navidrome 服务器

![Pulse 主页展示专辑封面、最近播放和浮动播放条](docs/screenshots/home.png)

## 用 Pulse 听歌

- **把熟悉的歌单带过来。** 从 Mac 上的 Apple「音乐」导出 XML 播放列表，在 Pulse 中导入并核对匹配结果。找不到或匹配到多首的曲目会自动跳过。歌单也能导出为 XML。
- **没网也能听。** 提前下载曲目，服务器离线或暂时无法读取钥匙串时，依然能浏览和播放已下载的音乐。
- **点哪句，听哪句。** 沉浸播放页的背景随专辑封面变色。只要 Navidrome 提供带时间戳的歌词，就能逐行高亮、同步滚动，点击任意一句即可跳转。
- **工作时随手控制播放。** 用菜单栏迷你播放器调节进度和音量，或直接使用 macOS 系统播放控件。打开队列就能查看下一首和播放历史。
- **快速找到想听的版本。** 按 ⌘F 同时搜索艺人、专辑和歌曲，也可以按流派浏览、查看收藏，或按播放次数给歌曲排序。

![沉浸播放页以专辑封面为背景色](docs/screenshots/immersive.png)

## 下载并连接音乐库

1. 从 [GitHub Releases](https://github.com/rmfish/Pulse/releases/latest) 下载 `Pulse-*-macos-arm64.dmg`，打开后将 **Pulse.app** 拖入「应用程序」。安装包使用 ad hoc 签名。如果 macOS 阻止打开，请先确认下载来源可信，再到「系统设置 → 隐私与安全性」选择「仍要打开」。
2. 点击「连接音乐库」，填写 Navidrome 的 HTTPS 地址、用户名和密码。默认将密码保存到 macOS 钥匙串，下次启动时自动连接。只想临时使用时，取消勾选「在钥匙串中记住密码」。
3. 从专辑或搜索结果中选一首歌播放。点击浮动播放条上的歌名，进入「正在播放」，再点歌词图标查看歌词。

侧栏底部的齿轮可以切换服务器或断开连接。网络恢复后点「重新连接」。如果之前无法读取钥匙串，在连接页点「重试已保存的连接」即可重新读取凭据并恢复队列。

## 播放与音质

Pulse 用 SwiftUI 和 AVFoundation 原生构建，无需 Electron 运行时。浮动导航和播放条采用 Liquid Glass，动画遵循系统的「减少动态效果」设置。

Pulse 通过 Navidrome 的 Subsonic API 优先请求原始音频。播放失败时，如果服务器支持转码，会自动尝试 MP3。音乐来自你自己的服务器，无需订阅 Apple Music。

## 快捷键

| 应用内快捷键 | 操作 |
| --- | --- |
| <kbd>⌘F</kbd> | 搜索 |
| <kbd>空格</kbd> | 播放 / 暂停 |
| <kbd>⌥⌘←</kbd> / <kbd>⌥⌘→</kbd> | 上一首 / 下一首 |

<details>
<summary>更多界面截图</summary>

| <img src="docs/screenshots/album.png" width="480"> | <img src="docs/screenshots/albums.png" width="480"> |
| :--: | :--: |
| **专辑详情** — 大封面、随机 / 播放 / 收藏按钮和完整曲目列表。 | **专辑** — 自适应封面网格，点星标即可收藏。 |

| <img src="docs/screenshots/artists.png" width="480"> | <img src="docs/screenshots/songs.png" width="480"> |
| :--: | :--: |
| **艺人** — 左侧艺人列表、右侧作品，当前曲目以粉色高亮。 | **歌曲** — 可排序的表格：标题、时长、艺人、专辑、类型、评分和播放次数。 |

| <img src="docs/screenshots/search.png" width="480"> | <img src="docs/screenshots/queue.png" width="480"> |
| :--: | :--: |
| **搜索** — 最佳结果卡片，下方按艺人、专辑、歌曲分区。 | **播放队列** — 侧栏展示正在播放、接下来和历史记录。 |

</details>

## 从源码构建

需要 Xcode 或 Command Line Tools 提供的 Swift 6 工具链和 macOS 26 系列 SDK。

```sh
./build.sh
open dist/Pulse.app
```

构建脚本编译 `Sources/Pulse/*.swift`，在 `dist/` 生成本地签名的应用。若钥匙串中只有一个有效的代码签名身份，构建会自动使用它；若存在多个，请用 `PULSE_SIGN_IDENTITY` 指定同一个证书名称或指纹。没有证书时会使用 ad hoc 签名，重新构建后可能再次请求钥匙串授权。`PULSE_SWIFTC` 可覆盖编译器路径。

## 发布

推送 `v*` 标签会触发 GitHub Actions，在 macOS 26 runner 上构建并把 dmg 上传到对应的 Release：

```sh
git tag v0.1.1
git push origin v0.1.1
```

也可以手动运行工作流并指定标签。工作流会安装 Swift 6.4.2 工具链、选择 Xcode 26、使用 ad hoc 签名，并上传 `Pulse-<版本>-macos-<架构>.dmg`。
