# Pulse

用 SwiftUI 和 AVFoundation 构建的轻量级 macOS Navidrome 播放器。最低目标为 macOS 26。浮动导航和播放条使用系统 Liquid Glass。

## 下载

从 [Releases](https://github.com/rmfish/Pulse/releases) 下载最新的 `Pulse-*-macos-arm64.dmg`，打开后把 `Pulse.app` 拖入「应用程序」。当前 Release 为 Apple Silicon 构建，使用 ad hoc 签名；首次打开时请右键选择「打开」，或执行：

```sh
xattr -dr com.apple.quarantine /Applications/Pulse.app
```

## 发布

推送 `v*` 标签会触发 GitHub Actions，在 macOS 26 runner 上构建并把 dmg 上传到对应的 Release：

```sh
git tag v0.1.1
git push origin v0.1.1
```

## 构建与运行

需要 Xcode 或 Command Line Tools 提供的 Swift 6 工具链和 macOS 26 系列 SDK。

```sh
./build.sh
open dist/Pulse.app
```

点「连接音乐库」，填写你自己的 Navidrome 服务器地址、用户名和密码。可通过侧栏底部的齿轮更换 HTTPS 服务器或断开连接。默认把密码保存在 macOS 钥匙串中。取消勾选「在钥匙串中记住密码」可仅在本次运行中连接，连接和断开都无需访问钥匙串。之前保存的连接仍可在下次启动时恢复。如果暂时无法读取钥匙串，已下载的曲目仍可在离线模式浏览和播放。通过「重新连接」恢复在线功能。连接页的「重试已保存的连接」会再次尝试读取钥匙串并恢复队列。

从专辑或搜索结果选择歌曲即可建立播放队列。菜单栏的 Pulse 图标可打开迷你播放器，调整进度和音量，或重新打开主窗口。

首页的「最近添加」可横向浏览，下方展示全部专辑。点击浮动播放条的歌名或侧栏的「正在播放」可打开沉浸封面，点击歌词图标可打开歌词。Navidrome 返回时间戳时，歌词会随播放进度高亮并滚动，点击一句可跳转到对应位置。普通歌词可手动滚动。封面背景会随播放进度缓慢变化，并遵循系统的「减少动态效果」设置。

| 应用内快捷键 | 操作 |
| --- | --- |
| ⌘F | 搜索 |
| 空格 | 播放 / 暂停 |
| ⌥⌘← / ⌥⌘→ | 上一首 / 下一首 |

播放器优先请求原始音频，播放失败时尝试请求 MP3 转码。转码需要服务器支持。构建脚本为当前 Mac 的架构生成本地签名应用。若钥匙串中只有一个有效的代码签名身份，构建会自动使用它。若存在多个，请用 `PULSE_SIGN_IDENTITY` 指定同一个证书名称或指纹。没有证书时会使用 ad hoc 签名，重新构建后可能再次请求钥匙串授权。
