# 从外部应用调用下载器

每次接收 HTTP / HTTPS 下载链接后，文析助手会打开确认框，允许修改文件名、请求头和本次线程数（1–512）。点击“添加下载”才会创建任务，线程设置不会修改全局偏好，暂停、继续和重启后保留。实际连接数还取决于文件大小和服务器是否支持分段读取。

## Android

浏览器的“使用其他应用下载”或文本分享菜单中选择 **文析助手下载器**。HTTP / HTTPS 的隐式 `ACTION_VIEW` 需带明确文件 MIME 类型，支持二进制、安装包、压缩包、文档、文本、图片、音频、视频和播放清单；普通网页和 HTML 页面不匹配下载器或播放器，网盘分享超链接由“链接唤起”中的对应开关控制。没有文件类型或其他类型的地址可通过 `ACTION_SEND` 文本分享，或者显式指定下载器组件传入。调用方提供的下载请求头会经校验后传给下载器。

网盘分享链接和磁力链接仍进入对应的解析流程；视频选择“文析助手播放器”时直接进入播放器。

## Windows

安装版注册 `wenxi://download` 调用链接，例如：

```text
wenxi://download?url=https%3A%2F%2Fexample.com%2Fapp.apk&name=app.apk
```

`url` 是完整下载地址，`name` 为可选文件名，两者使用标准 URL 查询参数编码。还可选携带请求头，供 HLS 等需要 Referer/Cookie 的资源使用：

```text
wenxi://download?url=<编码后的m3u8地址>&name=video.ts&referer=<编码后的页面地址>&ua=<编码后的UA>&cookie=<编码后的Cookie>
```

`referer`/`ua`/`cookie` 分别写入 Referer/User-Agent/Cookie；也可用 `headers=<base64url(JSON)>` 一次传多个头。所有请求头经键白名单与长度校验（屏蔽 Host/Range 等传输头），非法 base64 静默忽略。已启动时会交给原窗口处理；未启动时会先启动软件。安装版和便携目录都可以通过命令行调用：

```powershell
& 'D:\文析助手\asterlink.exe' --download 'https://example.com/app.apk'
```

Windows 浏览器需要支持外部下载器配置或调用上述链接。该入口不修改默认浏览器，也不会接管所有网页链接。

## 浏览器扩展嗅探交接（Chrome / 夸克电脑版）

要在平时用的浏览器里直接嗅探网页视频并交给文析下载，可用开源嗅探扩展 [猫抓 cat-catch](https://github.com/xifangczy/cat-catch)（GPL-3.0，需 Chromium 93+）：

1. **Chrome**：从 [Chrome 应用商店](https://chromewebstore.google.com/detail/cat-catch/jfedfbgedapdagkghmgibemcoggfppbb) 安装猫抓。
2. **夸克电脑版**：Chromium 内核支持本地 CRX，从猫抓 [Releases](https://github.com/xifangczy/cat-catch/releases) 下载 crx，在扩展页打开开发者模式后侧载（夸克电脑版不能拖拽安装，按本地 CRX 教程加载）。
3. 在猫抓设置（扩展选项页）左侧「**调用程序**」区块：打开「启用」开关，在参数框填入 wenxi 调用链接模板。猫抓点「调用程序」图标时会把模板当 URL 导航（`chrome.tabs.update`），由系统 `wenxi://` 协议唤起文析，**Windows/macOS 通用同一条**：
   ```text
   wenxi://download?url=${url|to:urlEncode}&name=${title|filter:"_"|to:urlEncode}&referer=${initiator|to:urlEncode}
   ```
   - 用[标签系统](https://o2bmm.gitbook.io/cat-catch/docs/tag.md)替换：`${url}` 资源地址、`${initiator}` 永远有值的来源地址（无 Referer 时回退页面域名）、`${title}` 页面标题（`|filter:"_"` 把非法文件名字符换成下划线）；`|to:urlEncode` 做 URL 编码。用 `${title}` 可让下载文件按网页标题**自动命名**（HLS 引擎自动把扩展名改成 `.ts`/`.mp4`）；也可以继续用 `${fullFileName}` 取资源地址自身的文件名。
   - 需要登录态时再加 `&cookie=${cookie|to:urlEncode}`、`&ua=${userAgent|to:urlEncode}`。
   - 也可改用「URL Protocol m3u8dl」区块自定义协议，原理相同。
4. 文析弹出确认框（地址/Referer 已填好）→「添加下载」→ HLS 分片下载合并，支持 AES-128 与逐分片密钥轮换。

**内置浏览器自动命名**：内置浏览器嗅探到 m3u8/mpd 后，「用文析下载」的默认文件名按页面标题生成；如果资源地址本身是描述性文件名（如 `旅行日记-第一集.m3u8`）就用它，`index.m3u8`/`playlist.m3u8` 这类通用名才回退到页面标题／上级目录名／站点域名，下载完成后扩展名自动变为 `.ts`/`.mp4`。每条流记录嗅探页面的标题、页面 URL 与页面代次，点右上角视频流按钮时冻结当前页的快照，之后切页或改标题不会改掉已有流的名字。同页多个流重名时，优先用清单地址中可区分的目录段（如 `/1/index.m3u8` → `标题 - 1.m3u8`），再用页面 URL 区分，最后才用 ` (2)`、` (3)` 后缀；列表与下载对话框用同一个名字。列表的「多选」可勾选多个流一次加入下载队列，也可删除不需要的流。

实测：`https://cdn.theoplayer.com/video/big_buck_bunny_encrypted/stream-800/index.m3u8`（AES-128 密钥轮换）可完整下载解密为 TS。`https://test-streams.mux.dev/bbbAES/playlists/sample_aes/index.m3u8` 是 **SAMPLE-AES**，文析按设计提示在线播放、不支持下载；blob/DRM 流同样嗅探不到。

**手机浏览器**（Chrome/夸克 App）不支持扩展：用文析内置浏览器（主界面地球按钮 / 资源链接「浏览器打开」）嗅探下载，或 Android「用其他应用下载 / 分享」把链接交给文析。

## 百度下载线程

公益解析默认 64 线程，账号预览线路默认 8 线程，均可在下载设置中调整（1–512，也可跟随全局设置）。账号直链默认 3 线程、最多 8 线程。旧的单线程暂停任务升级后按当前设置恢复，保留已下载数据。预览线路每次分段请求仍限制为 8 MiB，以兼容百度 CDN。外部应用直接传入的 HTTP / HTTPS 文件地址使用确认框里的本次线程数。
