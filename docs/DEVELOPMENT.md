# 长期开发与验证

本指南维护日常开发、模块定位和验收方法；构建参数见 [BUILDING](BUILDING.md)，发布与更新配置见 [GITHUB-PUBLISH](GITHUB-PUBLISH.md)。AI 入口是根目录 [AGENTS.md](../AGENTS.md)，贡献要求见 [CONTRIBUTING](../CONTRIBUTING.md)。

## 任务闭环

1. 先看工作区差异和相关专题，明确一个可验证目标：用户看到的变化、现有可复用能力、修改范围、异常路径及验收方法。只有用户体验或数据行为有关键歧义时才停下来澄清。
2. 一个阶段完成一条用户路径。业务计算、协议、状态管理和页面呈现沿用已有边界，避免把新协议或长生命周期任务继续堆进页面。
3. 开发中跑最相关的测试；实现后检查真实操作路径、账号归属、失败/取消/重试、旧任务恢复和资源释放。审查发现要转为具体修复与验证项。
4. 同步维护现有专题文档，执行源码检查；跨模块阶段完成后执行全量 Flutter 回归和相关原生检查。说明跳过项与人工体验结果。
5. 结束时记录最终行为、实际执行的命令与结果、尚未验证的设备或账号情况。不要把旧审计里的通过数复制为本次结果。

独立功能确需同时开发时使用独立分支和工作目录，合并后验证组合行为。当前工作区已有的修改不能通过重置、清理或覆盖来“整理”。测试和构建会共用 Flutter 缓存、原生产物与 `.local/`，同一工作目录避免并发运行多个 Flutter 构建/测试进程。

## 模块地图与复用入口

| 工作内容 | 先读代码 | 关联说明 |
| --- | --- | --- |
| 启动、服务与恢复 | `lib/main.dart`、`lib/app_services.dart`、`lib/ui/startup_failure_page.dart`、`lib/data/state_store.dart` | [本地状态恢复](LOCAL-STATE-RECOVERY.md) |
| 网盘协议与账号 | `lib/data/providers/`、`lib/data/cloud_repository.dart`、`lib/domain/auth.dart` | [链接识别](LINK-RECOGNITION.md)、[浏览器 UA](CLOUD-BROWSER-UA.md) |
| 搜索与来源运行时 | `lib/data/resource_search.dart`、`lib/data/client_search_engine.dart`、`lib/data/sources/` | [资源搜索](RESOURCE-SEARCH.md)、[来源架构](REMOTE-SOURCE-ARCHITECTURE.md) |
| 下载、上传、跨盘传输 | `lib/download/`、`lib/upload/`、`lib/transfer/`、`lib/data/uploads/` | [下载性能](DOWNLOAD-PERFORMANCE.md)、[文件夹上传](FOLDER-UPLOAD.md)、[跨盘传输](CROSS-DRIVE-TRANSFER.md) |
| 文档预览 | `lib/preview/`、`lib/ui/document_preview.dart`、`lib/ui/document_download_preview.dart` | [本地文档预览](DOCUMENT-PREVIEW.md) |
| 播放与投屏 | `lib/playback/`、`lib/ui/player_page.dart`、`lib/ui/player_theme.dart` | [播放恢复](PLAYER-RECOVERY.md)、[性能验收](PLAYER-PERFORMANCE-CHECKLIST.md)、[投屏](TV-CASTING.md) |
| 平台能力 | `lib/platform/`、`android/app/src/main/`、`windows/runner/`、`ios/Runner/`、`macos/Runner/` | [构建](BUILDING.md)、[iOS](IOS-BUILD.md)、[macOS](MACOS-BUILD.md) |
| 更新与诊断 | `lib/data/app_update_service.dart`、`lib/data/remote_control_service.dart`、`lib/diagnostics/` | [App 内更新](IN-APP-UPDATE.md)、[隐私](PRIVACY.md) |

UI 优先复用 `app_theme.dart` 的配色和外观、`common.dart` 的消息/格式化/文件展示、`app_context_menu.dart` 和 `app_popup_menu.dart` 的菜单、`app_switch.dart` 的开关、`transfer_widgets.dart` 的传输行，以及已有进度、加载与错误反馈。播放器设置使用 `player_theme.dart`，故障操作呈现使用 `player_error_panel.dart`，分享参数由 `share_options_dialog.dart` 收集；业务执行与取消/重试仍由页面和管理器负责。下载列表排序与删除进度分别由 `download_task_index.dart`、`download_deletion_progress.dart` 维护。先搜索调用示例，再决定是否需要扩展公共组件；不要为了统一而一次替换所有页面常量。

`pubspec.yaml` 是版本来源，`lib/core/app_version.dart` 由 `dart tool/sync_version.dart --write` 生成。工具链版本取自 `.github/actions/setup/action.yml`；依赖按 `pubspec.lock` 安装。保留原生及 vendor 补丁的来源、许可和回归用例。

## 分层验证命令

工具入口要求 Python 3.10 及以上，CI 使用 Python 3.12。本机 Windows 的 `python` 可能仍指向旧版本，下面使用 `py -3` 选择已安装的新版本；其他系统可改用满足版本要求的 `python3`。所有路径相对于仓库根目录解析，也可从其他目录通过脚本绝对路径调用。依赖缺失时先按构建指南准备工具链，并运行 `flutter pub get --enforce-lockfile`；验证入口不会自动升级依赖。

```powershell
# 修改中：明确选择与本次变更有关的测试
py -3 tool/verify.py test test/startup_recovery_test.dart test/startup_recovery_widget_test.dart

# 原生播放等共享资源测试可串行执行
py -3 tool/verify.py test --concurrency 1 test/native_playback_test.dart

# 收尾：公开文件、版本、文档入口、Python 工具测试和 Flutter 静态分析
py -3 tool/verify.py source

# 提交暂存后，公开文件检查改读 Git 索引；其他检查仍针对工作区
py -3 tool/verify.py source --staged

# 跨模块阶段完成：源码检查 + test/ 下全部 Flutter 测试
py -3 tool/verify.py full

# 只查看将执行的命令，不运行、不写文件
py -3 tool/verify.py full --dry-run
```

任何一步失败立即停止并返回非零状态；运行元信息保存在 `.local/verification/`，包含命令、耗时、退出码，不保存测试输出。记录只是本次运行凭据，不是发布授权，也不能在继续修改后当作新代码已验证的证明。

`test` 不自动运行静态分析或 Python 检查，适合局部循环。`full` 覆盖源码检查与 `test/`，**不代表所有平台、原生工具及真实账号场景已经通过**。环境依赖测试可能跳过，需检查测试输出；不要为消除失败批量更新 golden、删除断言或屏蔽分析规则。

| 变更范围 | 还要完成的验证 |
| --- | --- |
| 页面和交互 | 相关 widget/golden，窄屏/宽屏、深浅色、大字体、键盘及返回行为；人工确认交互 |
| 网盘协议/任务 | 合成数据或本地 HTTP 服务覆盖成功、过期凭据、取消、重试、断点与账号隔离；真实网盘另行记录 |
| Windows 播放 | 同一 PowerShell 会话先运行 `./tool/prepare-player-test.ps1`，再运行相关原生播放测试；真机硬解和长时间播放另验 |
| Go 下载内核 | 在 `native/gopeed` 按 CI 执行 `go test -p=1 -mod=vendor -tags nosqlite -ldflags=-checklinkname=0 ./bind/asterlink ./internal/protocol/http ./internal/btpolicy -count=1 -timeout=600s`；环境准备见 CI |
| Android/Apple/Windows 桥 | 对应原生单测及目标平台构建；Apple 构建在 Mac 验证，Windows 本机结果不能代替 |
| 构建/发布工具 | Python 工具测试、`./tool/tests/build-config.test.ps1`、对应安装包检查；浏览器脚本用现有专项测试 |

重型回归安排在功能阶段完成后。测试应验证可观察的行为与曾出现的故障；速度慢先定位瓶颈，再考虑分层或抽出纯逻辑，不能仅因耗时删除有价值的回归。涉及外网、真实账号或私有回放的诊断测试应显式启用，默认回归不应依赖私人目录。

### 私有回放与真实网络诊断

8 个依赖私人后台、捕获样本或外部审计服务的入口集中在 `tool/diagnostics/`，默认 `flutter test`、`verify.py full` 和 GitHub 检查只运行 `test/`。普通 `test` 命令拒绝诊断目录（也拒绝包含它的整个 `tool/`），改用明确的诊断命令：

```powershell
$env:ASTERLINK_BACKEND_ROOT = 'D:\private-fixtures' # 自己准备的绝对目录
$env:ASTERLINK_JS_LIBRARY = 'D:\native-test\asterlink_js.dll'
py -3 tool/verify.py diagnostic tool/diagnostics/rule_repair_20261116_test.dart
```

命令只给子进程启用 `ASTERLINK_DIAGNOSTICS=1`；不自动设置真实网络开关。延迟审计另外需要 `ASTERLINK_LATENCY_AUDIT=1`，修复后的网络审计需要 `ASTERLINK_RULE_REPAIR_AUDIT=1`，短剧实时查询需要 `ASTERLINK_LIVE_SEARCH=1`。独立转存服务诊断使用 `ASTERLINK_TRANSFER_AUDIT=1` 和 `ASTERLINK_TRANSFER_AUDIT_URL`。缺少必要环境或捕获文件应报错，附加的线上签名样本仍可能跳过；诊断输出沿用指定私有样本目录，不进入源码。两个延迟入口共享 `rule_network_audit.dart`，避免同一测量逻辑独立演化。

### GitHub 平台构建

安装包统一走现有 GitHub Actions；本机执行检查和测试，不默认生成安装包。`CI` 在源码检查通过后构建 Android、Windows x64/ARM64；正式包用 `Build signed release`，Apple 平台用已有 iOS/macOS 工作流。源码检查先准备固定版本原生播放器，并从当前源码编译 JS 测试运行库，再运行全量测试，避免因缺少原生库而跳过回归。发布产物附各自的 SHA-256 清单，验收关联对应 run 与提交 SHA，详见 [发布说明](GITHUB-PUBLISH.md)。

## 文档维护与疑难止损

入口 [文档索引](README.md) 指向维护中的专题。日期命名的审计/复测文档属于当时的诊断证据；使用前核对当前实现，不能当作永久接口约定。新增功能优先更新已有专题，必要的新专题加入索引；本地验收日志和机器报告放 `.local/`。

`python tool/check_project_docs.py` 检查七个维护入口中的行内 Markdown 本地链接、图片路径和 Markdown 标题锚点；不联网，不检查所有历史文档、引用式链接或 HTML 导航。通过只说明这些入口引用可用，不能证明业务描述与代码完全一致。修改功能时仍需人工核对相应专题。

连续两轮同类修复失败时，先固定复现步骤、预期行为、日志和已排除假设，重新判断根因。必要时用不同方法独立检查；依据可复现证据作决定，不把模型自报置信度当作正确率。改变用户可见功能范围时再请用户决定取舍。

## 当前治理里程碑

2026-11-23 初次盘点：432 个 `lib/` Dart 文件、430 个 `test/` 测试文件、63 篇顶层专题/记录；工作区已有大量未提交业务变更。以下是当时规模，不是自动更新的统计。

| 阶段 | 范围 | 完成标准 |
| --- | --- | --- |
| 已落地：可持续验证 | 开发约束、分层命令、文档入口校验、现有诊断测试静态问题 | 源码检查通过，新增工具行为有回归，原有业务修改保留 |
| 已落地：职责拆分 | 播放故障面板、分享选项、下载排序与删除进度独立维护 | 相关原有用户路径回归通过；后续按功能需求继续拆分，不以减少行数为目标 |
| 已落地：测试依赖治理 | 私有回放移出默认目录，网络诊断显式启用，共享测量实现 | 默认测试不再读取写死的私人后台路径；原生播放器准备接入 GitHub 测试前置步骤 |
| 发布时：平台与恢复验收 | GitHub 构建、安装、升级、更新配置、旧版状态兼容、启动恢复 | 关联实际 GitHub run/提交和产物哈希；真实安装与设备体验需在产物生成后完成 |

现有启动失败页支持备份恢复、保留旧数据重新初始化和日志导出；播放器初始化已有独立恢复路径。它们不能捕获进程级原生崩溃。恢复验收应在这些入口上补充，不再创建一套平行机制。

网盘文件列表的时间排序直接使用网盘返回的文件或文件夹时间，切换排序不自动读取子目录。文件夹保持在文件之前，无有效时间的条目按名称回退；排序和显示沿用已有时间解析。收藏整理支持单层分类文件夹，新建、改名、移动收藏与删除分类；删除分类保留收藏，旧数据和缺失分类归入未分类。分类随备份与恢复回退一同保存。

网盘文件、文件夹和分享链接新增收藏时，可选择现有分类、未分类或直接新建分类；新建后自动选中。收藏列表和首页快捷收藏菜单的“编辑收藏”统一修改名称及分类，名称留空使用原名称，保存通过一次状态提交完成；整理页面的移动入口复用同一分类选择器。取消新增或编辑不会提交收藏变更，已明确创建的分类保留。分类在选择期间被删除时提示重新选择，保存失败保留编辑窗口和输入。收藏分类沿用 `folderId` 与 `cloudFavoriteFolders`，保持原备份格式。

主界面底部导航常驻（2026-12-26 起）：文件页多选不再隐藏导航；网盘 tab 使用内嵌 `Navigator`，账号列表→浏览器在 tab 内 push，浏览期间外壳 AppBar 隐藏、由 `BrowserPage` 自己的标题栏接管，底部导航保持可见；其它入口（解析转存、收藏、设置子页等）仍走全屏路由。从账号列表进入的网盘浏览页带「返回网盘列表」按钮（`onBackToCloudList`），即使位于子文件夹也直接回到 tab 内账号列表。网盘浏览中点击文件夹行恒进入文件夹（多选态也一样），勾选只通过复选框/长按/顶部「多选」，退出走顶部「完成」或系统返回；文件行「…」与桌面右键菜单不再放打开文件夹、打开所在文件夹、选择此项、退出多选。长按/勾选进入多选后的操作栏按下载、移动、重命名、删除、分享、跨盘传输排序（分享模式为下载、转存、跨盘传输；搜索结果多选栏仅下载与跨盘传输，下载在前）；重命名/移动/删除/转存成功后不再弹「操作完成 / 转存完成」提示，直接刷新列表。搜索结果的文件路径本身可点击打开所在文件夹（`_searchPath`），菜单内不再重复该入口。传输 tab 同样内嵌 `Navigator`（2026-12-27 起）：文件夹任务详情、页内播放/预览、上传目标目录都在 tab 内 push，外壳 AppBar 由 `PageFrame`/页面自己的标题栏接管，侧边/底部导航常驻；系统返回先退 tab 内页面，通知跳转（`requestDownloadManager`）回到任务列表。内嵌深度统一由 `TabNavigatorObserver` 上报。导航「文件」与「传输」一样显示归档队列的环形进度/角标/完成脉冲（`NavigationArchives` + 泛化的 `NavigationTransferIcon`）。

手机端与桌面端整页横滑都不再切换 tab（2026-12-27 起）：右滑在当前 tab 内后退、左滑前进，没有内嵌历史的 tab 忽略横滑。后退复用内嵌 `Navigator.maybePop`，经 `BrowserPage` 的 `PopScope` 先退多选/搜索再退目录、最后退出浏览器；前进先恢复目录历史（`BrowserPage` 维护 `_forwardDirectories`，经 `AppServices.browserGoForward` 按 tab 的内嵌导航作用域调用），再由 `TabNavigatorObserver` 记录的被 pop 路由 builder 重建页内路由。网盘列表（窄屏触摸布局）支持长按卡片直接拖动排序并即时写入 `cloudListPreferences`（隐藏项保留原位），触摸端长按不再弹出账号菜单（仍走行内「…」与桌面右键）；宽屏网格与「排序与隐藏」设置页保持不变。

内置浏览器 `lib/ui/web_browser_page.dart`（2026-12-28 起）：主界面 AppBar 的地球按钮（`open-web-browser`）直接打开空白浏览器并聚焦地址栏，可输入任意 http/https 网址回车打开；资源搜索/首页里不支持解析的链接经 `openWebBrowser` 也在内置浏览器打开。页面用 `onLoadResource`（全平台）+ Android `shouldInterceptRequest` + 注入 JS hook（`asterSniff`，重写 XHR/fetch 并扫描 video/audio/source）嗅探 `.m3u8/.mpd`（`isStreamUrl` 匹配路径或 MIME），右上角视频按钮带角标，点开列出检测到的流，「用文析下载」带当前页 Referer/UA/Cookie 复用 `directDownloadDialog`（HLS 分片下载，支持 AES-128）；网页触发的普通下载经 `onDownloadStartRequest` 同样接入。blob/DRM 流无法嗅探。浏览器保留 cookie（非无痕），需登录的站点先登录再嗅探。自动命名（`lib/domain/stream_names.dart` 的 `streamSuggestedName`）：通用清单名（index/playlist/master/manifest…）回退页面标题，再回退上级目录/域名；描述性文件名保留；统一补 `.m3u8`/`.mpd`，HLS 引擎按容器改为 `.ts`/`.mp4`。`SniffedStream` 记录嗅探时页面的 `pageUrl`/`pageTitle`/`pageSeq`（`onLoadStart` 与 SPA 的 `onUpdateVisitedHistory` 换代）；点右上角视频流按钮时 `_bindCurrentPageToStreams` 把当前标题和 URL 冻结到本页流上，列表与下载只用冻结快照，不再读 `_title`。同页同名流由 `streamSuggestedNames` 先用清单地址中可区分的目录段（`/1/index.m3u8` → `标题 - 1.m3u8`），再用页面 URL 路径段区分，最后才用 ` (2)`/` (3)`，列表标题与下载对话框一致。视频流面板可「多选」后勾选多个流批量下载（`_downloadSelected` 带各自 Referer/UA/Cookie 走 `chooseDownloadLocation` + `downloads.enqueueAll`）或从列表删除；宽屏下再次点当前导航项也会关闭内置浏览器。直链下载对话框也对 m3u8/mpd 用同一规则（无标题时用上级目录名）。宽屏（rail）布局下主壳在内容区叠一层 `Navigator`（`shellBrowserNavigatorKey` + `_browserObserver`，未打开时 `Offstage`），内置浏览器 push 到这一层，左侧导航栏保持固定可见；切换 tab/外部事件会 `popUntil(isFirst)` 关掉它，系统返回先 `maybePop` 该层（`_browserDepth`）。窄屏仍走普通全屏路由。地址栏旁的历史按钮打开 `WebBrowserHistoryPage`：`onLoadStop` 将主页面标题、网址和时间记入本地 `webBrowserHistory`（`WebBrowserHistory`，最多 200 条，按 URL 去重），支持点击回访、单条删除与清空；只记 http/https，写入失败只记诊断日志，不影响浏览。

传输与文件列表排序共用 `lib/domain/list_sort.dart`（`ListSort`，名称用 `NaturalName` 自然序/拼音）与 `lib/ui/list_sort_menu.dart`：下载 `downloadSort`、上传 `uploadSort`、本地文件 `localFilesSort` 持久化在状态存储；非默认排序保留状态分组、组内排序，下载文件夹行按聚合值（最优状态/最新时间/总大小/文件夹名）参与。下载文件夹聚合行右侧与文件行一致提供三态按钮：有成员进行中→批量暂停，有可恢复成员→批量继续，全部完成→打开位置（桌面系统管理器、移动端跳文件页）；批量走 `DownloadManager.batch`。下载任务「…」菜单/详情与完成文件夹右键提供「去文件页」（`requestLocalFiles`）；桌面端「打开位置」即原「打开所在文件夹」，文案已统一。文件页搜索与排序见 [「文件」tab 说明](LOCAL-FILES-TAB.md)。归档队列按 `archiveConcurrent`（默认 2、上限 8，「我的 › 下载设置」可调）并行解压/压缩，批量解压只输一次密码，详见 [本地加解压记录](ARCHIVE-EXTRACTION.md) 与 [「文件」tab 说明](LOCAL-FILES-TAB.md)。

文件行快捷操作（2026-12-30 起）：宽屏列表与桌面端行内直接显示主要操作（网盘：下载、重命名、移动、删除；本地：移动、复制、重命名、压缩、解压、删除），「…」只留预览、分享、打开位置等次要项；手机窄屏或大字号放不下时仍回退到「…」，多选栏保留全部批量入口。动作定义与响应式判断在 `lib/ui/file_action_strip.dart`。网盘多选栏新增「重命名」，复用 `lib/ui/batch_rename_dialog.dart` 的序号/查找替换/前后缀预览，逐项执行并保留失败项重试；本地文件页工具栏新增「多选」，桌面端列表常驻复选框。

「传输 → 上传」支持「多选」、长按或行菜单进入多选（`UploadsPage` 为上传与跨盘任务使用 `upload:`/`cross:` 前缀的选择集），全选只覆盖当前筛选，切换筛选/传输类别/返回退出多选；批量删除走 `UploadManager.removeAll` 与 `RapidTransferManager.removeAll`，进行中的任务先取消，跨盘中转缓存随记录清理，网盘已上传文件与本地原文件保留。单个任务行菜单/详情也可在确认后删除进行中的任务。
