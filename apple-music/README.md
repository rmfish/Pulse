# Apple Music → Navidrome

独立的 macOS 命令行工具。按 Apple Music 单曲、专辑或歌手链接排队，输出带封面和曲目标签的 AAC-LC `.m4a`。终端实时显示队列、曲目和传输进度。

## 首次设置

从项目根目录运行。需要 Python 3、Go、Git 和正在运行的 Docker。Apple Silicon 上的 Docker 需支持运行 `linux/amd64` 容器。

```sh
./apple-music/install-amdl
./apple-music/wrapper install
./apple-music/wrapper login
./apple-music/wrapper start
```

在本机终端完成 Apple Account 登录及提示的验证码验证。登录状态保存在 Docker 卷 `navidrome-wrapper-lite-data`，后续通常只需启动服务。wrapper-lite 容器使用上游要求的 privileged 模式，HTTP 端口仅绑定本机。登录前先停止已经运行的服务。

## 下载

```sh
./apple-music/download --music-dir "/Volumes/HDD4/Music" \
  'https://music.apple.com/us/album/never-gonna-give-you-up-2022-remaster/1624945511?i=1624945512'
```

命令末尾可以传入多个链接，也可以用 `--links links.txt`。清单使用 UTF-8，每行一个链接，允许空行和以 `#` 开头的注释。歌手链接会展开该地区目录中返回的专辑。要下载单曲，使用 `/song/` 链接或保留专辑链接的 `?i=曲目ID`。

`--music-dir` 要指向 Navidrome 实际扫描的目录在本机的路径。如果 Navidrome 在另一台机器上，先挂载对应共享目录。工具按艺术家、专辑和曲目写入文件，保留专辑 `cover.jpg` 并把封面嵌入音频。目录名包含目录 ID，以区分同名发行版本。已存在的曲目由 amdl 跳过。个别链接失败后队列继续处理，最终以非零状态退出，并列出未完整完成的链接。

下载后等待 Navidrome 扫描，或在 Navidrome 里手动触发扫描。服务用完可执行 `./apple-music/wrapper stop`，用 `./apple-music/wrapper logs` 查看日志。

上游：[amdl](https://github.com/zhaarey/apple-music-downloader) · [wrapper-lite](https://github.com/WorldObservationLog/wrapper/tree/lite)。仅用于你有权下载的内容。

## 从本机「音乐」生成清单

```sh
./apple-music/prepare-library --storefront cn --representative --output .build/apple-music/representative-links.txt
./apple-music/download --music-dir "/Volumes/HDD4/Music" --links .build/apple-music/representative-links.txt
```

第一条命令读取「音乐」资料库和用户播放列表，核对曲名、艺术家、专辑及录音版本，再补入每位播放列表歌手在对应地区的前 10 首热门歌曲。加上 `--representative` 时，也会加入官方「代表作 / Essentials」歌单的全部歌曲。找不到代表作歌单的歌手会使用完整热门排行。需要允许终端自动化访问「音乐」。清单按 Apple Music 曲目 ID 去重，无法可靠匹配的条目单独记在同名的 `.unmatched` 文件中。
