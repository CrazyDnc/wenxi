# 本地加解压（iOS / macOS 先行）开发方案

状态：方案草案（2026-12-23）。目标平台 iOS 13+、macOS 11+。首期只做**解压**；
ZIP 打包（“加”）放在解压闭环之后，复用同一套任务与进度设施。后续已在 2026-12-25 补上
文件 tab 的 ZIP/DZIP 压缩（见文末），dzip 目前只生成不加密的明文包。

## 1. 目标与首期边界

首期用户可见：

- 在 iOS、macOS 的下载完成列表里，对本地 `.zip` 和 `.dzip` 选“解压…”。
- 默认解压到压缩包同目录下的同名新文件夹（`照片.zip` → `照片/`）；同名已存在时追加
  ` (2)`，再取 ` (3)`，不覆盖任何已有文件。
- 解压前展示条目数与展开后总大小；有密码的 dzip 先输密码。
- 解压中显示“第 n/m 个文件 + 当前文件名 + 字节进度”，可取消；失败或取消后不留半成品。
- 成功后可“打开所在文件夹”（macOS）。iOS 弹窗说明目标在
  “文件 App › 我的 iPhone › AsterLink › Downloads › …”（应用 Documents 已对文件 App 可见）。

首期明确不做：

- ZIP 打包、dzip 生成、7z / rar / tar / gz、分卷、Zip64。
- 网盘在线解压、云盘内直接解压、解压后上传。
- 后台继续、跨重启恢复、断点继续解压。
- iOS 外部目录（Files 的 iCloud Drive、第三方提供商）**写入**；iOS 外部目录**读取**也留到下一期。
- 从“文件”App 另选压缩包（首期只做下载列表里的文件）。
- Android、Windows。

首期 iOS 只处理**应用容器内**的压缩包（默认下载目录 `Documents/Downloads`，以及旧的
应用内下载位置）。下载时选到外部目录的文件，解压入口先不出现或提示“把文件移到应用内下载目录”。

## 2. 现状与可复用件

- 当前没有压缩包模块。`lib/domain/file_types.dart` 的 `FileKind.archive` 已覆盖
  zip/rar/7z/gz/tar/iso，需要加 `dzip`。
- 依赖已具备：`archive` 4.2.0（ZIP 读写、WinZip AES 解密）、`pointycastle` 4.0.0、
  `crypto` 3.0.7；无需新增依赖即可做 dzip。
- 下载目录：macOS `~/Downloads/AsterLink`；iOS `Documents/Downloads`。
  iOS 的 `Info.plist` 已开 `UIFileSharingEnabled` 与 `LSSupportsOpeningDocumentsInPlace`，
  Documents 在“文件”App 里可见。
- `PlatformFileAccess`（`lib/platform/file_access.dart`）已有 `freeBytes(path)`、
  `chooseDirectory()`、`resolveAppleDirectory(path)`。macOS 沙盒已关闭（Debug/Release
  entitlements 都是 `app-sandbox=false`），可直接用 dart:io 读写。
- iOS 的文件夹授权是 security-scoped bookmark；写外部 Files 目录已有原生
  `saveDownloadedFile` 走 `NSFileCoordinator`。**不能假设 dart:io 能可靠写第三方 provider 目录**，
  这是首期把 iOS 目的地限制在应用容器的原因。
- 菜单与进度：下载页用 `AppMenuAction`（`lib/ui/app_context_menu.dart`）；
  进度样式可借用 `OperationProgressView`（`lib/ui/operation_progress_view.dart`）。
  不必改共享的 `OperationStage` 大枚举，压缩包任务用独立的小状态模型。

## 3. 模块划分

```
lib/archive/
  archive_format.dart    格式嗅探：ZIP / DZIP / 不支持
  archive_entry.dart     条目模型（路径、大小、CRC、是否目录、加密方案与方法）
  archive_reader.dart    ArchiveReader 接口 + 按格式开具体 reader
  zip_reader.dart        标准 ZIP，复用 package:archive（InputFileStream，条目流式）
  dzip_reader.dart       dzip 目录解析；借鉴 V-Conet/undzip
  dzip_crypto.dart       PBKDF2 / AES-CTR / HMAC / 追加字节找回
  archive_path_guard.dart 条目路径校验与重名处理（纯函数，便于单测）
  archive_extractor.dart 解压任务：staging、逐条目写、取消、校验、发布
lib/ui/archive_extract_dialog.dart  解压弹窗与进度
```

- 读格式与写盘分开：reader 只产出条目清单与“解压某条目到 sink”的能力；
  extractor 负责目标目录、staging、取消和清理。
- 解压任务不塞进 `DownloadManager`，也不在页面里做 I/O。可在 `AppServices` 暴露一个
  `ArchiveManager`（`ChangeNotifier`，同 `DownloadManager` 的生命周期处理，dispose 时取消）。
- 重活放独立 Isolate：目录解析可以留在主 isolate（只读头），逐条目解压、zlib、PBKDF2
  都在 worker。取消用 worker 消息标志 + 在块之间检查；被强杀时主 isolate 删除 staging。

## 4. 处理流程

1. 下载完成且本地存在 → 菜单出现“解压…”。用文件头判断格式，后缀只作提示：
   本地头 `PK\x03\x04` 是 ZIP；`UA\x03\x04` 或带合法中央目录指针的 `UA\x05\x06` 是 dzip。
   扩展名不在 `zip/dzip` 或文件头不对，就不显示入口（不能只信扩展名，也不能只信内容）。
2. `ArchiveReader.open(path)` 读中央目录（不需要密码）：条目数、展开总大小、是否加密、
   是否有不支持的特性（Zip64、ZipCrypto、其他压缩方法）。
3. 弹窗：条目数 / 总大小 / 目标目录 / 加密时密码框。开始前用 `freeBytes` 检查空间。
4. worker：在目标目录建 staging `.asterlink-archive-<uuid>/`。逐条目：
   - 路径校验（见 §6）；目录条目只建目录；符号链接等跳过后在结果里计数并提示。
   - 无密码条目直接流式解压；加密条目先找回追加字节（§5），再解密、解压。
   - 每个条目流式写文件，同时累计输出字节、CRC，结束时校验大小与 CRC
     （AE-2 的 CRC 为 0 时只信 HMAC）。
   - 每块检查取消标志；按节流频率上报“已处理条目/总数 + 当前文件名 + 字节”。
5. 全部成功：把 staging 重命名为最终文件夹（重名则 ` (2)` …）。取消 / 失败 / 校验失败：
   删除整个 staging，最终路径不出现。启动时顺手清理上次被系统杀掉留下的
   `.asterlink-archive-*`（只清理这个前缀）。
6. 成功提示与“打开所在文件夹”（macOS）。iOS 只提示 Files 里的路径。

## 5. dzip 算法要点（借鉴 V-Conet/undzip，MIT）

来源：<https://github.com/V-Conet/undzip>（MIT，移植的文件头注明来源与许可）。
它是对“解压专家”产物的逆向实现，不是公开标准，不同版本可能变；按样本验证后再上线。

- 它是 ZIP 的签名变体：本地头、数据描述符、中央目录头、EOCD 的 `PK` 换成 `UA`，
  其余字段、小端长度、deflate 流都不变。我们**自己按记录解析**，不去全局替换字节
  （会误伤压缩数据）。
- EOCD 后面可能多 64 字节 footer：从文件尾部回扫 `UA\x05\x06`，并校验它声明的中央目录
  偏移处确实是 `UA\x01\x02`，再采信（不能要求 EOCD 落在文件尾）。
- 数据起始偏移必须用**本地头自己的**文件名 / extra 长度算，中央目录的长度可能不同。
  大小 / CRC 信中央目录（信任声明位 bit 3 的数据描述符场景）；数据描述符本身不参与校验。
- 不支持：ZipCrypto（flag bit0 且 method != 99）、Zip64（出现 `0xFFFFFFFF` / ZIP64
  locator 直接报“暂不支持”）、多卷、Stored/Deflate 以外的方法。报错要能区分
  “密码错”“格式不支持”“文件损坏”。
- 加密条目：method 99，`0x9901` extra 给 vendor 版本、强度（1/2/3 = AES-128/192/256）、
  真实压缩方法。载荷是 `salt(8/12/16) + verify(2) + ciphertext + auth(10)`；
  PBKDF2-HMAC-SHA1 1000 轮，派生 `2*keyLen+2` 字节；AES-CTR，128 位**小端**计数器从 1
  开始（不能用默认大端计数器的 SIC 模式，要自己构造 counter block）；
  尾部 10 字节是 `HMAC-SHA1(macKey, ciphertext)` 的前 10 字节。
- dzip 写包时在**用户密码 UTF-8 字节**末尾追加一个随机字节（1..241，每包一个、
  包内所有条目共用）。所以先按候选密码 `原密码`、`原密码+0x01` … `原密码+0xFF` 试：
  16 位 verify 初筛，再用 80 位 HMAC 确认后采用，并把命中的候选按包缓存；
  不要每个条目都爆破 255 次。错误密码 / 变体不符 → 255 个候选都失败后提示。
- 密码只在本次任务内存里用，不能写日志、不能持久化；密码框用 obscured 输入。

## 6. 安全与边界

- 路径穿越：拒绝绝对路径、`..`、盘符前缀、NUL；把 `\` 按分隔符处理（Windows 工具打的包）；
  规范化后再确认最终路径在目标目录内。空路径 / 指向目录自身也拒绝。
- 符号链接 / 设备文件：不创建，计入“已跳过”；权限位不还原（不设可执行、setuid）。
- 压缩炸弹：条目数（非 ZIP64 的条目数字段是 16 位，天然不超过 65535 条）、展开总大小上限（声明值超过
  “可用空间 − 余量”直接拒）、解压中实际写出字节不得超过声明值，超过即中止。
  阈值放一处常量，便于按反馈调整。
- 重名：跨条目在同一次解压里允许后者覆盖（都在 staging 内，不会碰用户文件）；
  与已有目录冲突用 ` (2)` 编号。大小写不敏感的文件系统按目标文件系统的实际结果处理。
- 磁盘空间：开始前用 `freeBytes`（复用下载用的卷判断）检查；写失败要清理 staging 并
  给出“空间不足 / 没有权限”可区分的提示。
- 命名编码：UTF-8 标志位（bit 11）优先；非 UTF-8 的 dzip 条目先按 UTF-8 严格解码，
  失败就跳过该条目并计数（GBK 回退留到后续加依赖时再做）。
- 解压只在应用内目录落盘；不把压缩包内容解到临时目录再搬（避免双倍空间），staging 在
  目标目录内，成功后同卷 rename。

## 7. 平台差异

### macOS

- 无沙盒，dart:io 直接读写；目标目录默认与压缩包同级。
- “选择其他文件夹”用现有 `file_selector` 的目录选择；无须持久授权。
- 完成后“打开所在文件夹”复用 `revealDesktopFile`。
- 后续从 Finder / 文件选择压缩包不需要额外权限。

### iOS

- 目标默认在压缩包同目录、并限制在应用容器内（`Documents/Downloads` 及旧的应用内下载路径）。
  导出到 Files 的第三方目录不在首期，需要新的原生协调写入（复用 `saveDownloadedFile` 的
  `NSFileCoordinator` 做法或新增批量写接口）。
- 成功后 Files App 里可见；不提供“打开所在文件夹”。
- 系统可能在切后台时挂起任务；首期不承诺后台完成，杀进程产生的 staging 下次启动清理；
  不做重启恢复。
- 读取外部目录的压缩包（下载时选过外部目录）也留到下一期，需要先验证
  security-scoped 访问 + 协调读。

## 8. 验证

- 单元测试（`test/archive_*_test.dart`）：
  - 嗅探：ZIP / dzip / 随机数据 / 截断。
  - ZIP 正常解压：Stored、Deflate、目录条目、UTF-8 名、数据描述符、本地/中央 extra 长度不同。
  - dzip：用 `archive` 的 `ZipEncoder` 生成 WinZip AES 包（密码 = 用户密码 + 某字节），
    再把记录签名改成 `UA` 得到加密夹具；明文 dzip 同样由 ZIP 改签名。覆盖密码找回、
    多条目共用字节、错误密码、AE-2、EOCD footer、AES-128/192/256（可按样本补）。
  - 拒绝：ZipCrypto、Zip64、多卷、不支持的方法、损坏流。
  - 安全：`../`、绝对路径、反斜杠、盘符、符号链接跳过、重复名、条目数/大小上限、
    取消后 staging 清理、成功后发布到重名文件夹。
  - 用 V-Conet/undzip 的 Python 实现作离线对照（开发机跑一次即可，不进 CI）。
    请求用户提供 1–2 个真实 .dzip 样本（明文 + 加密），加入测试夹具前确认可公开。
- Widget 测试：归档才出现“解压”菜单；密码框错误重试；进度与取消；失败提示。
- 人工验收：
  - macOS：下载一个加密 dzip → 解压 → 校验内容、同目录重名 ` (2)`、取消无残留、
    Finder 打开所在文件夹。
  - iOS：默认下载目录里的 dzip / zip → 解压 → 在“文件”App 看结果；切后台再回来；
    杀进程后重启检查 staging 清理。
- 命令：`python3 tool/verify.py test test/archive_*_test.dart`；
  收尾 `python3 tool/verify.py source`；跨模块完成后 `python3 tool/verify.py full`。
  需要 Flutter 3.41.4 工具链。**当前这台机器未检出 Flutter SDK**，开始前先按
  `.github/actions/setup/action.yml` 装好，否则只能写代码、不能算验证。

## 9. 实施顺序与完成标准

1. **共享核心 + dzip**：`archive_*` 模块、路径守卫、dzip 解析/解密、ZIP reader；
   `archive_*_test.dart` 全绿。产出：不依赖 UI 的可解压能力。
2. **macOS 纵切**：下载列表入口 → 弹窗 → 进度/取消/重试 → 重名与清理 → 打开文件夹。
   产出：macOS 上完整手动走查通过。
3. **iOS 纵切**：应用容器内的目标路径、Files 可见结果、启动清理残留。
   产出：真机走查通过。
4. **后续（不在本次交付）**：ZIP 打包、从“文件”选择压缩包、iOS 外部目录、Android/Windows、
   7z/rar 与 Zip64、解压后上传。

## 10. 变更记录

- 2026-12-23：首期 iOS 目的地取舍确认（只写应用容器）；收到 V-Conet/undzip 的公开加密样本
  `test/fixtures/archive/vconet-blog-aes256-123456789.dzip`（密码 `123456789`），记入
  `test/fixtures/README.md`。
- 2026-12-23：新增共享读取核心 `lib/archive/`（格式嗅探、条目模型、dzip/ZIP 中央目录解析、
  AES-CTR/PBKDF2 解密与追加字节找回）和 `test/archive_reader_test.dart`。尚未接 UI / 解压器。
- 2026-12-23：安装 Flutter 3.41.4（x64，来源 storage.flutter-io.cn 镜像，按发布元数据校验
  SHA-256）到 `~/development/flutter`，为本机验证 `tool/verify.py` 提供工具链。
- 2026-12-23：新增 `archive_path_guard.dart`（条目路径校验）、`archive_extractor.dart`
  （分块流式解压、staging 发布/清理、重名 ` (2)` 编号、worker isolate 进度与取消）及
  `test/archive_extractor_test.dart`、`test/archive_path_guard_test.dart`。尚未接 UI。

### 2026-12-23 工具链与验证记录

- 工具链：Flutter 3.41.4 / Dart 3.11.1。macOS x64 包从 `storage.flutter-io.cn` 取得，
  按发布元数据核对 SHA-256 后解压到 `~/development/flutter`。但本机是 macOS 12.7.6，
  低于 Dart 3.11 要求的最低 macOS 14，`flutter` / `dart` 只能报版本，不能执行。
  因此另取同版本 Linux SDK（`~/development/linux-flutter`，SHA-256 与 Linux 发布元数据一致；
  从 flutter-io.cn、腾讯云、南大镜像分段并发下载）并在 Docker Ubuntu 容器
  `asterlink-flutter`（`/work` 挂本仓库）中跑验证；`flutter pub get --enforce-lockfile` 使用
  `PUB_HOSTED_URL=https://pub.flutter-io.cn`。SDK 最终复制进容器文件系统（`/opt/flutter-copy`），
  因为 bind mount 上的模板目录在 `flutter analyze` 时出现过 `Not a directory`。
- 验证：`flutter test test/archive_path_guard_test.dart test/archive_reader_test.dart
  test/archive_extractor_test.dart` 24 个通过，`test/archive_extract_dialog_test.dart` 2 个通过；
  相关的 `test/text_preview_test.dart` + `test/download_file_actions_widget_test.dart` 16 个通过。
  `dart analyze` 改动文件无问题。`python3 tool/verify.py source` 在容器内通过
  （公共文件检查、版本、文档链接、57 个 Python 工具测试、全仓 `flutter analyze --no-pub`）。
- 尚未验证：`tool/verify.py full` 的全量 Flutter 回归、iOS/macOS 真机构建与交互（本机没有
  完整 Xcode，只有 CommandLineTools；主机 macOS 版本也跑不了 Dart 3.11）。
- 性能记录：dzip 密码候选的 PBKDF2 在 Dart VM 上 `pointycastle` 约 103 ms/候选，换用
  `package:crypto` 的 Hmac 手写 PBKDF2 后约 53 ms/候选。公开样本（密码 `123456789` 追加
  0x6e）在未 AOT 的测试环境约 4.8 秒找到，错误密码会试满 256 个候选。后续若需改善手机体验，
  优先考虑多 Isolate 并行候选或原生 KDF。

### 2026-12-23 界面与接线变动

- 新增 `lib/ui/archive_extract_dialog.dart`：条目摘要、密码输入、进度、取消、完成/失败状态；
  macOS 完成页可“打开所在文件夹”。
- 下载完成列表的 `AppMenuAction` 增加“解压…”（只对 `.zip` / `.dzip`），
  选中后要求文件仍存在，再打开解压弹窗；`FileKind.archive` 增加 `dzip` 扩展名。
- 新增 `test/archive_extract_dialog_test.dart`（构建夹具 → 进度 → 完成；不支持的包给出提示）。
- 2026-12-23：补充相邻回归：`test/download_file_actions_widget_test.dart` 断言只有 zip
  下载项出现“解压…”；`test/text_preview_test.dart` 断言 `.dzip` 归入 `FileKind.archive`。
- 2026-12-23：修正 pub 依赖配置漂移：首次 `flutter pub get --enforce-lockfile` 受上一次解析影响
  `.dart_tool/package_config.json` 指向了 `image 4.11.0`（锁为 4.10.1），导致全量测试编译失败；
  用 `PUB_HOSTED_URL=https://pub.flutter-io.cn` 重新按锁解析后恢复。`pubspec.lock` 保持原样。
- 2026-12-23：把“解压…”也加入下载行的“更多文件操作”快捷菜单（与详情页操作一致）；
  相关 6 个测试文件 `flutter test --no-pub` 合计 43 个通过。
- 2026-12-23：尝试 `python3 tool/verify.py full`。在这个 2 核 Docker 环境跑了 34 分钟，
  到 `+2467 ~102 -57` 仍未结束，为免阻塞后续工作已停止。失败均为无关模块的 widget
  超时/断言（`rapid_transfers_widget_test`、`startup_recovery_test`、`state_key_android_test`、
  `player_widget_test` 等），日志里没有 archive 相关的 `[E]`；因此本次**没有**全量通过的结论。
  `python3 tool/verify.py source` 已完整通过。

### 复跑方式（本记录环境）

容器 `asterlink-flutter` 中的 `/opt/flutter-copy` 是 Linux Flutter 3.41.4；`/work` 挂本仓库。
容器停止后用 `docker start asterlink-flutter` 恢复，再执行：

```bash
docker exec asterlink-flutter bash -lc 'export PATH=/opt/flutter-copy/bin:$PATH; cd /work; \
  flutter test --no-pub test/archive_path_guard_test.dart test/archive_reader_test.dart \
  test/archive_extractor_test.dart test/archive_extract_dialog_test.dart \
  test/download_file_actions_widget_test.dart test/text_preview_test.dart'
```

`flutter pub get` 必须带 `PUB_HOSTED_URL=https://pub.flutter-io.cn` 与 `--enforce-lockfile`，否则会
改变 `pubspec.lock` 的镜像 URL 并解析到 `image 4.11.0`；解析后请确认
`.dart_tool/package_config.json` 的 `image` 指向锁定的 `4.10.1`。`flutter test` 用 `--no-pub`
避免隐式重解析。主机上的 macOS Flutter 包与 Linux SDK 源码包可在
`~/development` 找到（`flutter_3.41.4.zip`、`flutter_linux_3.41.4-stable.tar.xz`）。
- 2026-12-23：尝试安装到已连接的 iPhone。设备在 USB 中可见，但本机只有 CommandLineTools、
  没有 Xcode 与 `devicectl`；`security find-identity` 无有效签名身份，现有 provisioning
  profile 都是 2018 年且无 com.asterlink；GitHub 凭据不可用（推送提示无法读取用户名）。
  已将本次改动提交到本地分支 `codex/ios-build-dzip-20261223`，该名字匹配 ios.yml 的
  `codex/ios-build-*` push 触发；推送后由 CI 生成 unsigned IPA，再用 Sideloadly 以 Apple ID
  签名安装。尚**未**安装到手机，也没有 CI 构建产物。

### 2026-12-23 CI 构建与 Sideloadly 安装记录

- 通过 GitHub 设备授权以 CrazyDnc 身份新建公开仓库 `CrazyDnc/wenxi`，把提交 `4f3f6d3`
  推到 `main` 与 `dzip-ios-build`。`workflow_dispatch`（`official=false`）在 `main` 上触发
  `Build iOS unsigned test app`：run 51281105046。第 7–9 步（unsigned device build、打包、上传
  产物）成功；第 11 步“Test iPhone and iPad startup, downloads and ordinary playback”失败——
  iPhone 模拟器冒烟通过，iPad 模拟器启动在时限内未到主界面（`Normal iOS startup did not reach
  its main frame`）。因此 workflow 结论为 failure，后续分析步骤被跳过，但 IPA 产物已生成。
- 已下载 `ios-arm64-unsigned-test` artifact（id 17641845342），解压得
  `asterlink-2.4.5+245-ios-arm64-unsigned.ipa`，SHA-256
  `740400a060d49ae06f49f35d38f51749f28bfc33e1992ca4105b4abbe03483c1` 与 `SHA256SUMS.txt`
  一致；IPA 内 `App.framework/App` 可检索到 dzip，确认包含本次功能。
- 已用 `open -a Sideloadly <ipa>` 把 IPA 交给 Sideloadly。Sideloadly 的
  `installations.db` 新增 `文析助手 2.4.5`（`com.asterlink.app.EPEU3XJ352`，updates 后
  `last_error` 为空、`failures_count=0`，与上一次成功安装结构一致）。手机端是否已显示新图标/
  首次启动是否需信任证书待用户确认。

## 11. 本地文件页（底部「文件」tab）实现记录

2026-12-23 实现「文件 tab + 根目录 Downloads 浏览 + 解压完成后跳转」：

- 底部导航在「传输」与「我的」之间加入「文件」（索引 4，「我的」变为 5）；
  新图标 `assets/navigation/files.svg`。`numeric shortcut` 扩到 Ctrl+1…6，`titles`、
  诊断 tab 名、`visibleIndices`、AppBar 条件与 `Mine` 的硬编码索引一并更新；`selected != 4`
  时不再显示空菜单，AppBar 的“打赏作者”仍属于 Mine（索引 5）。
- `FileAccess.localFilesRoot`（新增 getter）：iOS 为 `Documents/Downloads`，macOS 为
  `~/Downloads/AsterLink`；`FakeFiles` 指向临时目录。**只浏览这个应用根目录**（或由
  “查看文件”传入的目录），不是任意磁盘或 Files 提供商浏览器。
- `lib/ui/local_files_page.dart`：面包屑+返回上一级+刷新/下拉刷新；隐藏以 `.` 开头的
  条目（包括 `.asterlink-archive-*` 暂存目录）和符号链接；文件夹优先排序；逐项 `stat`
  失败不影响列表。点文件夹进入子目录；点文件按类型打开：
  - 文本/文档：`LocalDocumentPreviewPage`
  - 图片：`_LocalImagePage`（`Image.file` + `InteractiveViewer`）
  - 视频/音频：新增 `localFilePlayback()`（`PlaybackSource.local`，不依赖
    `DownloadTask`），用 `PlayerPage` 播放并在关闭后 `finishPlaybackInBackground`
  - 其他：`CompletedFileActions.openWith`；行菜单提供分享/用其他应用打开
- 解压成功弹窗新增 FilledButton「查看文件」→ `Navigator.pop(context, result.directory)`
  → `DownloadsPage` 调 `services.requestLocalFiles(path)`（新增
  `AppServices.localFilesNavigation` + `localFilesTarget`）→ `MainShell` 切到 tab 4；
  `LocalFilesPage` 消费 target 后打开该目录。target 不在默认根内时以其父目录为临时 root，
  并显示「回到下载目录」。`LocalFilesPage` 由 `_retainedTab(4)` 保留状态，
  `active` 由 false 变 true 时重新扫描。
- 测试：新增 `test/local_files_page_test.dart`（4 个：导航顺序与 visibleIndices、
  根目录浏览/隐藏目录/进入子目录、target 跳转（含根外）、底部 tab 切换）。
  与原有 archive 测试合计 30 个通过；另更新 `widget_test.dart`/`settings_controls_widget_test.dart`
  的语义 tab 映射（`tab==3` → 索引 5），`widget_test` 的“所有底部页面延伸到导航条下方”
  增加文件页并等待其异步加载；`background_page_test` 的 6 tab 循环、`resource_search_widget_test`
  的滑动索引与 16 张受底部导航影响的 golden 已更新。
- 已知既有失败（非本次引入）：`settings_controls_widget_test.dart` 的
  `mine-phone-dark-large collapsed and expanded layouts remain usable` 在改动前的 1901b69
  上同样报 `Trailing widget consumes the entire tile width`（用临时 worktree 复现）。
- 未更新：`widget_test.dart` 的 Windows 字体参考图（只有存在
  `C:/Windows/Fonts/msyh.ttc` 的 Windows 环境才比较那个 golden，Linux 上只跑布局断言）；
  这部分参考图需在 Windows 上重新生成。尚未重跑完整 `tool/verify.py full`。

### 2026-12-23 晚：文件 tab 构建的队列取消与 runner 切换

- 文件 tab 提交 `5a7f168` 后重新 `workflow_dispatch`：run 51306633973 和 51354438329
  都在 `queued` 状态约 15 分钟后变成 `completed/failure`，job 为 `cancelled` 且
  **没有任何 step 开始**（输出全程 `steps=0`、`runner_name=None`，无日志可取）。
  这是 GitHub 托管 macOS arm64 队列拿不到机器导致的已知 15 分钟取消；不是代码或构建失败。
- 为保证可以拿到新 IPA，顶层 `runs-on` 从 `macos-15` 改为 `macos-26`（GitHub 公开文档列出
  的 arm64 标签，macos-latest 当前也是 macos-26 arm64 池）；workflow 其他步骤未改。
  若 macos-26 仍被取消，只能等 GitHub 容量，不应把取消当作构建失败。
- 随后 `macos-26` 的 run 51358507623 也在 `queued` 约 15 分钟后被取消（job `cancelled`，
  steps 仍为 0）。说明当前 GitHub 的 macOS arm64 池整体拿不到机器。改试 Intel 池：
  `runs-on: macos-15-intel`，并去掉仅允许 arm64 主机的 `uname -m` 断言（Go 仍交叉编译
  arm64 iOS，Flutter 设备包仍为 arm64；Intel 主机不影响产物架构）。提交并触发
  `workflow_dispatch`，其它步骤不变。

### 2026-12-23 晚：文件 tab 构建完成（Intel 池）与安装

- Intel 池的 run 51363956147 成功跑完步骤 7–9（device build / package / 上传产物），
  步骤 11 的模拟器冒烟仍失败（工作流结论 failure，与 4f3f6d3 那次相同性质），但 artifact
  `ios-arm64-unsigned-test`（id 17677056980，40,113,667 字节）已生成。随后用 10 段
  并行 Range 下载并解压：`asterlink-2.4.5+245-ios-arm64-unsigned.ipa`，SHA-256
  `d9491f1ece978b3ad8a442bb817bff300a5306995410d6fc9f4fa8350b093a5f` 与
  `SHA256SUMS.txt` 一致；二进制中可检索到 `local-files-page`，确认含「文件」tab。
- 已再次 `open -a Sideloadly <新 ipa>`：Sideloadly 的 installations 记录 id 15
  更新于 23:33:58，`last_error` 空、`failures_count=0`（与上次成功安装的记录结构相同），
  stored_files id 13 是此新 IPA。手机端是否显示「文件」tab 需用户确认。

## 12. 文件页增删改与 tar / tar.gz 解压（2026-12-24 实现）

按用户确认的范围：**7z 暂不做**；**不做回收站（删除即永久，二次确认）**；“改”只做
**重命名 / 移动**；支持 **tar.gz / tgz**；支持**批量删除**；去掉下载（传输）页和文件页的
“**用其他应用打开**”（只点名的这两个页面；文档预览、局域网浏览里的入口不变），分享保留。

- 新增 `lib/data/local_file_operations.dart`：`LocalFileOperations` 以构造时的 root 为边界；
  `validateLocalFileName` / `localFilesImportName` / `availableName`；新建文件夹、导入
  （先隐藏临时文件复制，再原子替换/改名）、重命名、移动、删除；拒绝 `..`、符号链接、根自身；
  移动禁止进入自身或子目录。导入在 UI 里经 `file_selector`，重名弹“保留两者 / 替换 / 取消”。
- `DownloadManager.retargetSavedPaths(from, to)`：重命名/移动后把 completed 任务的
  `savedPath` 按等值或前缀改写，并持久化；测试在 `test/local_file_retarget_test.dart`。
  删除时确认框会提示受影响的下载记录数（`下载记录将显示文件不存在`）。
- `LocalFilesPage`：工具栏「＋」（新建文件夹 / 导入文件）；行菜单（解压… / 分享 / 重命名 /
  移动到… / 删除）；长按进入多选，全选、取消、底部“删除 (N)”；批量删除逐项统计失败；
  解压此页归档文件复用 `ArchiveExtractDialog`，成功后进入解压目录。未知类型点击改为提示
  “暂不支持预览此类型的文件，可使用分享”，不再调用 openWith。移动对话框支持在 root 内选
  子目录，并显示“不能移动到自身或子目录 / 文件已经在这个文件夹中”。
- **移除“用其他应用打开”**：`downloads_page.dart` 的详情菜单项、行内更多菜单项、详情
  sheet 的 ListTile 及 `open-with` 分派全部删除；`_externalFileAction` 收敛为只分享的
  `_share`。`local_files_page.dart` 的菜单项和未知类型回退也删除。相关 widget 测试已改。
- 归档读取：新增 `archive_contents.dart`（`ArchiveContents` 接口）、`archive_opener.dart`
  （按魔数分派）、`tar_reader.dart`。`ArchiveFormat` 增加 `tar`、`tarGz`；
  `archive_format.dart` 识别 512 字节 tar 头（校验和，含 signed 约定）与 gzip (`1F 8B`)、
  `isSupportedArchiveName()`（zip/dzip/tar/tar.gz/tgz，不含 7z/rar）。`archive_extractor.dart`
  与 `archive_extract_dialog.dart` 改用 `openArchiveContents`；现有 zip/dzip 逻辑不变。
- tar 读取器：随机访问 512 字节头，支持 ustar prefix、PAX extended（path/size）、GNU 长名
  ('L')、目录、长文件名；符号链接/硬链接/特殊类型标记 `isSymlink` 由现有 extractor 跳过；
  `tar.gz` 先流式解到 `systemTemp` 的临时 tar，再复用 tar 读取器，`close()` 删除临时目录；
  打开失败也会清理。tar 无 CRC，只按声明长度流式读并在越界/截断时报错；路径安全仍走
  `archiveEntryRelativePath` 与同一 staging 逻辑。**7z 仍不在支持列表**。
- 测试（本次实跑，容器内）：新增/更新
  `archive_tar_test.dart`（6）、`local_file_operations_test.dart`（6）、
  `local_files_operations_widget_test.dart`（4）、`local_file_retarget_test.dart`（1）；
  与 `archive_*`、`local_files_page_test`、`download_file_actions_widget_test`、
  `text_preview_test` 合计 11 个文件 **64 个测试通过**（`flutter test --no-pub --concurrency 2`）。
  全仓 `flutter analyze --no-pub` 无问题。没有重新跑 `widget_test` 等全部回归；本次只改了
  已列出的测试和文件页/下载页菜单，无 tab 索引变化。
- 限制：Zip64/ZipCrypto 仍拒绝；tar.gz 需要约等于解压后 tar 大小的临时空间；7z 仍提示
  不支持（菜单不显示，但其 FileKind 还是 archive，会落未知类型提示）。

### 2026-12-24：文件增删改 + tar 版本 iOS CI

- `9ab83f7` 的第一次 dispatch（51386265815）又在 `macos-15-intel` 排队约 15 分钟后被取消，
  steps=0；重试 51389463122 被分配到 Intel runner 并跑到结束。步骤 7–9 成功生成 artifact
  `ios-arm64-unsigned-test`（id 17688686424，40,137,214 字节），结论仍是 failure：步骤 11
  的模拟器冒烟失败（与之前历次一样，iOS device build 已完成）。
- 用 10 段并发 Range 下载 artifact，解压校验：`asterlink-2.4.5+245-ios-arm64-unsigned.ipa`
  的 SHA-256 `dda8b40518ca1ed72d5cdcb51c740743ff1d1604766cdacb07c75a6d4473e8c7` 与
  `SHA256SUMS.txt` 一致；App 二进制中可检索到 `local-files-add` 和 `TAR.GZ`，确认包含
  文件页增删改和 tar.gz 支持。
- 已再 `open -a Sideloadly <新 ipa>`：installations 新记录 id 16 在 01:39:32 更新完成，
  `last_error` 为空、`failures_count=0`，stored_files id 14 为该 IPA；手机端是否已经显示
  文件页的操作菜单、批量删除与 tar 解压入口待用户确认。

### 2026-12-24：选择态底部操作栏（方案 A）

- 现象：`LocalFilesPage` 的底部删除栏被 `MainShell` 的 `extendBody` 浮动底部导航盖住（截图
  中“删除后不可恢复 / 删除 (7)”被胶囊导航压住）。
- 采用方案 A：进入多选后**隐藏底部导航**，由文件页自己的操作栏占据底部。
  - `AppServices.localFilesSelection`（`ValueNotifier<bool>`）记录选择态；`LocalFilesPage` 在
    长按/勾选/全选/取消/删除完成/进入子目录/切换 tab（didUpdateWidget）等所有转换处以
    `_syncSelection()` 同步；dispose 时复位，避免导航一直隐藏。
  - `MainShell` 监听该 notifier，`bottomNavigationBar` 在选择态为 null；`_swipePage` 在选择态
    直接返回，禁止左右滑动换 tab。异步 tab 切换后的 notifier 复位放在 post-frame，避免在
    build 过程中触发父级 setState。
  - 选择栏改为全宽并包在 `SafeArea(top: false)` 中：左侧“删除后不可恢复”，右侧红色
    `FilledButton.icon`「删除 (N)」，key 仍为 `local-files-delete-selected`。
  - `LocalFilesPage` 外层加 `PopScope`：选择态下系统返回只退出选择，不退出页面/应用。
- 测试：`test/local_files_page_test.dart` 新增“selection mode hides the floating navigation
  and restores it on exit”（含滑动不切 tab、X 退出后导航恢复），该文件 5 个测试通过；
  `test/local_files_operations_widget_test.dart` 4 个仍通过；相关文件 `flutter analyze --no-pub`
  无问题。未重新生成 IPA。

### 2026-12-24 02:18：选择态底部栏版本 iOS CI

- `ba125828` 的 iOS run 51399769795 在 `macos-15-intel` 上从 in_progress 正常执行到结束；
  步骤 7–9 成功，结论失败仍在步骤 11 模拟器冒烟。artifact `ios-arm64-unsigned-test`
  （id 17691108397，40,144,687 字节）已下载解压。
- IPA SHA-256 `1963f7a0fd59b0d6910ce2778e6a4dcf8ec57d9b978572749fe06bf4d57b1b37` 与
  `SHA256SUMS.txt` 一致；`App.framework/App` 中可见 `_localFilesSelectionChanged` 和
  `local-files-delete-selected`，确认包含选择态隐藏底部导航的改动。
- 已 `open -a Sideloadly <新 ipa>`：installations 记录 id 17 于 02:18:20 更新完成，
  `last_error` 为空、`failures_count=0`；stored_files id 15 为该 IPA。手机端效果待确认。

### 2026-12-24：合并 2.6.0 发布线（得到 2.6.0+260）

- 用户确认先合线再出包。merge base 为 `846c5e2`，两边分别是当前 main（`f4c9277`，
  2.4.5+245 + 文件页/解压/增删改/选择态底栏）与 2.6.0 发布线（`a2d9f03`，
  2.6.0+260，含网络存储、文件夹下载记录、夸克快传、UC 可播放版本等）。执行
  `git merge --no-ff a2d9f03`，版本采用 2.6.0 的 `pubspec.yaml`。
- 冲突只有 8 个 `test/goldens/resource-center-*.png` 二进制 golden（两边都改过），
  先保留 main 版本，随后按合并后的界面重新生成。
- 合并后 2.6.0 新增的 `NavigationIcon` 自绘图标表只有 5 个 outline，不认识我们的
  `assets/navigation/files.svg`，导致 `local_files_page_test` 和
  `navigation_icon_test` 在 paint 时断言失败。已在 `lib/ui/navigation_icon.dart` 补上
  files.svg 的两条 Path（文件夹 + 横线），把注释改为 six，并把
  `test/navigation_icon_test.dart` 的图标数从 5 改成 6；这两个测试重跑通过。
- 用合并后的界面重新生成 8 个资源中心 golden（`resource-center-*.png`），
  `resource_search_widget_test` 102 个测试通过；`widget_test` 65 个测试通过。
- 验证：合并后 `flutter analyze --no-pub` 通过；本地 20 个文件的功能/2.6.0 新功能测试批
  在修 icon 前 4 个失败全部是同一个 NavigationIcon 问题，修后相关两个文件重跑通过。
  macOS workflow 的 32 个测试文件列表在 Linux 容器跑出 470 通过、14 跳过、1 失败
  （`upload_folder_test` 的取消用例超时；单跑有 2 个上传并发/超时失败）。未改动的 2.6.0
  基线在 Linux 容器同样超时（1 个），上游 2.6.0 分支的 macOS workflow run 47484285362
  是 success；因此这些失败判断为 Linux 容器时序问题，但仍需 macOS CI 实跑确认，不能当作
  已通过。未提交这 2 个失败测试的修改。

### 2026-12-24 12:29：合并版首次 macOS CI 失败（测试顺序假设）

- 合并提交 `250b967` 的 macOS x64 run 51506217606 的步骤 8（Inspect/package macOS app）
  成功，但步骤 9 测试失败：156 passed / 1 failed / 3 skipped，因此后续 artifact 步骤没执行。
- 唯一失败是 `test/cloud_drop_upload_test.dart`：拖入两个文件后预期上传顺序为
  `['中文 文件.txt', 'photo.png']`，macOS runner 实际为反向顺序。两个文件并行上传，顺序
  不是产品契约，失败属于测试的确定性假设。
- 已把该断言改为 `unorderedEquals`，并按文件名分别校验两个文件的内容；容器里
  `flutter test --no-pub test/cloud_drop_upload_test.dart` 16 个测试通过。其余 156 个 macOS
  step 9 测试已通过。下一步推此测试修复并重跑 macOS x64 构建。

### 2026-12-24 13:10：合并版 macOS x64 构建成功并安装

- 修复上传测试顺序假设（`7fcac49`）后，macOS run **51510131282** 在 `macos-15-intel`
  上 `completed success`，全部步骤通过。artifact `macos-x64-test`（id 17738708554，
  99,617,341 字节）下载解压，含：
  - `asterlink-2.6.0+260-macos-x64-test.dmg`（53,239,292 字节），SHA-256
    `9f730e2482394a4b97c45f9de3abd499efe200f78a0c36acf9157f5e8f5441bb`
  - `asterlink-2.6.0+260-macos-x64-test.zip`（46,377,361 字节），SHA-256
    `8dcfe6eaeb8bb6768fdfd3dc5401f55b46a4ddf45bd0d59141fa5af90206603f`
  - 与 `SHA256SUMS.txt` 一致；`hdiutil verify` VALID，`unzip -t` 无错误。
- 解压的应用可执行文件 `x86_64`，Info.plist 2.6.0 / 260，最低系统 11.0；App.framework 中
  同时检索到 `local-files-add`、`_localFilesSelectionChanged`、`TAR.GZ`、`WebDAV`、`smb_connect`
  字符串，确认合并版同时包含文件页/选择态底栏/解压和 2.6.0 网络存储等功能。
- 已安装到 `/Applications/文析助手.app`（旧 2.6.0 备份在
  `.local/macos-backups/文析助手-2.6.0-before-merge.app`）；`open -na` 后进程 8082 正常运行，
  Info.plist 仍为 2.6.0+260。手机/电脑 UI 的实际点击体验待用户确认。

### 2026-12-24 14:04：合并版 2.6.0+260 iOS 构建与 Sideloadly 安装

- `main` @ `dc8ba18` 的 iOS run 51517446280 在 `macos-15-intel` 上跑完；步骤 1–10 成功，步骤 11
  模拟器冒烟依旧失败（与之前历次相同）。`ios-arm64-unsigned-test`（id 17740861698，
  40,352,323 字节）已下载并解压出 `asterlink-2.6.0+260-ios-arm64-unsigned.ipa`，SHA-256
  `17c59f283352e1345eb7651ee94c23b16c6891ae940297815a2d5042f8a437fa` 与清单一致。
- `App.framework/App` 中同时检索到 `local-files-add`、`localFilesSelection`、`TAR.GZ`、
  `WebDAV`，以及 SMB 相关字符串，确认 iOS 包也是文件页/解压/选择态底栏与 2.6.0 功能的合并版。
- Sideloadly 安装记录 id 18（2.6.0）于 14:00:14 创建；等待设备解锁后，于 **14:04:25**
  更新完成，`last_error` 为空、`failures_count=0`。手机端实际界面待确认。

### 2026-12-24：城通网盘登录 404 修复

- 现象（用户 macOS 截图）：密码登录报“服务响应不是有效 JSON（HTTP 404）”；网页登录
  WebView 黑屏，没有完成登录。
- 根因：城通官网已改版，账号 API 从 `https://rest.ctfile.com/p8/...` 迁到
  `https://api.ctfile.com/public/...`。旧密码入口现在直接 404（HTML），同时旧验证码
  `source=p8` 和旧网页登录地址 `my.ctfile.com/login` 也不再匹配当前官网登录页。当前官网
  登录 JS bundle 的接口表确认：`/public/login/login`、
  `/public/captcha/type`、`/public/captcha/get`，验证码类型为 `altcha` 且
  `always_required=true`。
- 修改：
  - `lib/data/providers/ctfile.dart`：登录地址改为
    `https://api.ctfile.com/public/login/login?lang=zh-hans`；验证码类型预检改为
    `/public/captcha/type`；本次登录的 `LoginCookieJar` 允许 `api.ctfile.com` /
    `api2.ctfile.com`，以便接收新登录入口的 host-only Cookie（`ua_checkmutilogin` 等）。
  - `lib/domain/ctfile_captcha.dart`：`restOrigin` 改为 `apiOrigin =
    https://api.ctfile.com`；登录场景的验证码页 query 从 `source=p8` 改为
    `source=public`、`api=https://api.ctfile.com`；图片验证码地址改为
    `/public/captcha/get`。分享解析的 `source=urlweb` / `urlapi.ctfile.com` 保持不变。
  - `lib/domain/auth.dart`：城通网页登录目标从 `my.ctfile.com/login` 改为
    `www.ctfile.com/login`（当前官网 SPA）；Cookie 域名列表继续保留 my/www/rest/api 以清理
    历史登录信息。
- 测试更新并实跑：`ctfile_login_test`、`ctfile_share_verification_test`、
  `ctfile_web_test`、`web_login_capture_test`、`web_login_diagnostics_page_test`、
  `account_cookie_test` 共 **131 个测试通过**（容器内安装了 Node v22 以运行既有的
  JS capture 测试）。`flutter analyze --no-pub` 无问题。
- live 对照（2026-12-24）：新 `/public/login/login` 对测试邮箱返回 HTTP 200 与
  `LOGIN_CAPTCHA_REQUIRED`（`captcha_type=altcha`），旧 `/p8/...` 返回 HTTP 404；
  new altcha 页面 URL 和 `/public/captcha/altcha?act=login` 均返回 200。尚未替你完成一次
  真实账号登录（需要用户在 App 的 altcha 安全验证里操作）；需重新出包后由手机/电脑实机确认。

### 2026-12-24：城通登录修复的 iOS / macOS 重构建

- 修复提交 `73a34b8` 的双端构建：
  - macOS x64：run 51526856347 **success**，artifact `macos-x64-test`（id 17745063339，
    99,661,660 字节）。DMG SHA-256 `a7adabc9157163b56a45619ce4d603c3e46b8af324cd45f77de7736d62afc4d7`，
    ZIP SHA-256 `d56e930816017bf5c475d14027de86ec284ba8fdd4a20c197148d4a7cb7d29f6`；
    `hdiutil verify` / `unzip -t` 通过。已备份旧 App 到
    `.local/macos-backups/文析助手-2.6.0-pre-ctfile-fix.app`，换成新 2.6.0+260 并重新启动
    （PID 19777）。App.framework 中能检索到新的 public 登录接口和 www 登录页字符串。
  - iOS arm64：run 51526860716 仍是步骤 11 模拟器冒烟 failure（与历次相同），device build
    artifact `ios-arm64-unsigned-test`（id 17744182546，40,351,428 字节）已产出；
    IPA `asterlink-2.6.0+260-ios-arm64-unsigned.ipa` SHA-256
    `7ff7d4b329befbdfa85642050deee125510c80111851f58ef8fc72515393f1fe` 与清单一致，
    二进制包含 3 处新的登录地址字符串。Sideloadly installations id 19 于 15:11:03 完成，
    `last_error` 为空、`failures_count=0`。
- 应用内真实登录尚未验证（需要用户在新版里完成 altcha 安全验证）。

### 2026-12-24：Android / Windows 测试构建（同一 main 代码）

- 为验证 iOS/macOS 的同一套改动，先把 Windows CI 的前置阻塞修掉：`.github/actions/setup`
  在 Windows 上缺 `unzip` 导致 subosito/flutter-action 安装失败（CI checks 在 setup 就退出），
  已在 action 中按需 `choco install unzip`。主 `CI` 仍因 49 个 Windows 专属校验失败
  （48 个 golden 截图差异，见下一项；1 个 clipboard 测试 pumpAndSettle 超时）阻塞，
  因此新增独立工作流 `.github/workflows/android.yml` 与 `.github/workflows/windows.yml`，
  不依赖这些红灯 checks，只做对应平台的构建、校验与上传。
- **Android**：run 51540495972（main `1bde60c9`）success；artifact
  `android-arm64-community-apk`（id 17749773184，39,967,298 字节）→
  `build/app/outputs/flutter-apk/app-release.apk` 40,607,419 字节，SHA-256
  `188c7f1f4e6a0828f5865064d7a48d29ae0a9e050854824cdcf02105cd933643`。检查报告
  `passed=true`，package `com.asterlink.app.community`，2.6.0/260，minSdk 24，
  targetSdk 36，仅 `arm64-v8a`，未签名。连接着的 **MI 4LTE**（Android 6 / API 23，
  armeabi-v7a）实测 `adb install` 报 `INSTALL_FAILED_NO_MATCHING_ABIS`，无法安装；
  需要 API 24+ 的 arm64 设备。
- **Windows**：run 51541699037（main `8b756c2`）success；artifact
  `windows-x64-community-test`（id 17750930638，64,956,981 字节）→
  `windows-x64-community-test.zip`，SHA-256
  `d9653512e6b651032c2746a04c7ea88e7a0a6651df2da2f74fd6c7731d876de2`；`unzip -t` 通过。
  运行目录 `asterlink.exe` / `asterlink_gopeed.exe` 为 PE32+ x86-64，`data/app.so` 为
  ELF 64-bit x86-64；`data/app.so` 中能检索到新的城通 public 登录接口、`local-files-add`、
  `localFilesSelection`、`TAR.GZ`（4 处命中）。这是未签名的便携测试运行目录，不是安装器；
  本机没有 Windows，尚未实际启动验证。
- 主 CI 的 49 个失败需单独处理 Windows 截图 golden（`widget_test` 21、`resource_search_widget_test`
  16、`download_selection_test` 7、`uploads_page_test` 4）以及 clipboard 测试超时；本次 Android/
  Windows 构建不依赖它们。

### 2026-12-24：整理文件 tab 功能说明

- 新增 `docs/LOCAL-FILES-TAB.md`：按“入口与范围、页面布局、浏览/预览、文件管理、多选与批量删除、
  归档解压、安全边界、代码与测试、验收边界”整理当前「文件」tab 的功能与限制；不重复改动记录。
  已在 `docs/README.md` 的文档索引中加链接。

### 2026-12-25：文件 tab 直接解压与 ZIP/DZIP 压缩

- 文件 tab 双击文件时先嗅探归档头（不依赖后缀，命中受支持归档才解压）和行尾「解压」不再打开 `ArchiveExtractDialog`：检查归档头后直接运行，
  有密码时只弹密码框；底部显示非阻塞进度与取消。成功刷新当前目录并提示，没有完成页、
  「查看文件」或自动跳转。传输（下载）列表的「解压…」仍保留原弹窗。
- 新增 `archive_preview.dart`，解压弹窗和文件页共用归档头摘要；新增 `archive_compressor.dart`，
  在 worker isolate 写 ZIP/DZIP。记录签名按格式直接写（DZIP 使用 `UA`），不对结果做全局字节
  替换；文件/文件夹都可压缩，空目录保留，符号链接跳过，超过 65535 条或 4GB 拒绝（不写 Zip64）。
- 压缩先写同目录 `.asterlink-compress-*.part`，成功后改名；同名自动 ` (2)`；失败/取消清理临时文件。
  格式弹窗提供 ZIP（默认）与 DZIP，本轮不生成加密包。ZIP/DZIP 的数据描述符也使用对应格式签名。
- 验证（Linux 容器，Flutter 3.41.4 / Dart 3.11.1）：`archive_compressor_test.dart` 8 项、
  `local_files_archive_actions_test.dart` 5 项；归档与文件相关测试文件合计 54 项通过；
  `download_selection_test.dart` 的文件夹选择用例通过。`dart analyze` 无问题。
  本机 macOS 12 无法运行 Dart 3.11 的 macOS 14 最低版本检查，所以测试在 Linux 容器执行；
  Windows golden 字体截图、四端真机手工走查仍未完成。选择输入法、触屏双击和真实文件管理器的
  交互需要在目标设备上另验。

### 2026-12-25：上述改动的 macOS / iPhone 构建与安装

- 提交 `af0e1d0` 推到 `CrazyDnc/wenxi` 分支 `codex/archive-direct-20261225`；两个
  `workflow_dispatch` 都用了 `official=false`（公共配置），提交前 `check_public_files --staged`
  通过。
- **macOS x64**：run 51716704489（macos-15-intel）成功；artifact `macos-x64-test`
  id 17822454416，98,912,812 字节。DMG SHA-256
  `bc76ed6b7273d920d76ba5758d75daeb586ffb28bc79bc5504f04c72e15fdf94`，
  ZIP `b3d2bb346bf972cdad5d7953612e2a598d65389244c494e6404e175e73ab4ad1`，
  均与包内 `SHA256SUMS.txt` 一致；`hdiutil verify`、`unzip -t` 通过。已备份旧 App 到
  `.local/macos-backups/文析助手-2.6.0-before-archive-direct-20261225.app`，并把新
  `文析助手.app` 安装到 `/Applications`：2.6.0+260、x86_64、ad hoc 临时签名，
  `codesign --verify --deep --strict` 通过。新旧 App 的 `App.framework/App` 对比：
  旧包没有、新包有 `local-files-compress-confirm` 标记；已启动，PID 14169。
- **iOS arm64**：run 51716709116 的步骤 1–10 成功；artifact `ios-arm64-unsigned-test`
  id 17822640282，40,388,454 字节，IPA 40,387,753 字节，SHA-256
  `2336236fe8233c884b0a2282dbf3e8a3087d6591fb7c71add6c889b7a01f0f19`，与
  `SHA256SUMS.txt` 一致；App 为 arm64、`com.asterlink.app`、2.6.0+260，含新压缩标记。
  步骤 11「Test iPhone and iPad startup…」在模拟器安装阶段失败（`App installation failed`
  + `Failed to find matching arch for input file … Runner.app/Runner`），因此后续分析步骤
  被跳过；device IPA 在此之前已上传，本次没有拿到模拟器冒烟通过的结论。
- 把 IPA 交给 Sideloadly 后，installations 新记录 id 20：12:10:36 创建、12:11:41 完成，
  `last_error` 为空、`failures_count=0`，最终 bundle `com.asterlink.app.EPEU3XJ352`
  （与上一版安装一致），设备名 `chinanet`。手机端实际界面仍待确认。

### 2026-12-25：双击按内容嗅探归档的跟进构建与安装（`8dda37b`）

- 需求补充：双击文件不再只看后缀，而是先 `detectArchiveFormat` 嗅探文件头，命中受支持归档
  才解压，否则走正常预览/播放。提交 `8dda37b` 推到同一分支；新增
  `local_files_archive_actions_test.dart` 的「unknown suffix」用例，相关套件合计 54 项通过。
- **macOS x64**：run 51726003096 前两次 attempt 分别被无关用例绊倒（attempt 1 的 Go
  `TestBaiduPublicConnectionsPreserveCheckpoint` 网络抖动、attempt 2 的
  `cloud_drop_upload_test` 拖拽控件偶发失败），attempt 3 全绿。artifact `macos-x64-test`
  id 17830230952，98,950,320 字节；DMG SHA-256
  `115e9bc7e5cbb7760e377c86b0652deb41d071b58ba1a0bce51b1f8e8b739029`、ZIP
  `e4f939da4ff6dee9f93af54e39081e1d11a681c85ec965f925fed1e44eb0cb23`，与清单一致。
  备份上一版到 `.local/macos-backups/文析助手-2.6.0-before-doubleclick-sniff-20261225.app`，
  新 App 的 `App.framework/App` SHA 前缀 `36c00fe7…`（与已装的 `12b992da…` 不同），
  `codesign --verify --deep --strict` 通过，已启动 PID 18347。
- **iOS arm64**：run 51726006680 步骤 1–10 成功（步骤 11 模拟器安装仍因架构不匹配失败，
  与上一轮相同，不影响 device IPA）。artifact id 17825568512，40,388,228 字节；IPA
  40,387,527 字节，SHA-256
  `66832bc8bb7fbad1277d7edfaa44009e9f62eb3d72d75d02d1469cc118111467`，含新压缩标记。
  Sideloadly installations id 21：13:26:48 创建、13:26:54 完成，`last_error` 空、
  `failures_count=0`，bundle 同前。手机端界面仍待确认。

### 2026-12-25：ZIP 读取同时支持 ZipCrypto 与 WinZip AES

- 需求：App 的 ZIP 解压要同时接受传统 ZipCrypto（`zip -e`/`-P`）与 WinZip AES 两种密码。
  AES 原本已支持；本次补齐 ZipCrypto 读取。
- 新增 `lib/archive/zip_crypto.dart`：传统 PKZIP 三密钥流密码（CRC32 更新键、
  keystream 由 key2 派生），含 12 字节加密头校验（末字节等于 CRC 高字节，bit3 置位时
  用 DOS 时间高字节）。
- `archive_reader.dart`：中央目录不再对 ZipCrypto 抛「暂不支持」，改记
  `ArchiveEncryption.zipCrypto`；`openEntry`/`verifyPassword` 增加 ZipCrypto 分支，
  密码错误抛 `ArchivePasswordException` 供 UI 重试。UI 无需改动（加密即弹密码框）。
- 测试：新增 `test/fixtures/archive/zipcrypto-{deflate,stored}-pass123.zip`（系统 `zip -P`
  生成）与 5 个用例（deflate/stored 正确密码、错密码、无密码、密码圆回+头校验），并把原
  「拒绝 ZipCrypto」用例改为「接受并要密码」。相关套件合计 **59 项通过**，`dart analyze` 无问题。
- 写侧（压缩）仍只生成不加密 ZIP/DZIP；如需加密打包另做。双端出包与安装见下一节。

### 2026-12-25：ZipCrypto 改动的双端出包与安装（`d86db99`）

- **macOS x64**：run 51751725846 一次全绿。artifact `macos-x64-test` id 17836870455，
  98,943,341 字节；DMG SHA-256
  `4565b3dccdf866e2b8f21ab5aad9caca53caa708cc0fa8d1bef270dd4dc595d1`、ZIP
  `b190bddbef1cb9db838821c9e134544337def2cd4d10472aaca09b2ece4c6ffb`，与清单一致。
  下载改用 aria2c（16 连接，约 433KiB/s）。备份上一版到
  `.local/macos-backups/文析助手-2.6.0-before-zipcrypto-20261225.app`；新 App.framework SHA
  前缀 `f93d85de…`（上一版 `36c00fe7…`），`codesign --verify --deep --strict` 通过，
  已启动 PID 22109。
- **iOS arm64**：run 51751731232 步骤 1–10 成功（步骤 11 模拟器架构不匹配仍失败，不影响
  device IPA）。artifact id 17835134602，40,396,837 字节；IPA 40,396,136 字节，SHA-256
  `20af18d7222f2e86bf6356cb02acd1c060876731b2e2a4d9fcd9024ab7a88e55`。
  Sideloadly installations id 22：16:35:32 创建、16:36:05 完成，`last_error` 空、
  `failures_count=0`，bundle 同前。手机端界面仍待确认。

### 2026-12-25：文件页去掉不支持预览提示，新增批量移动/复制/重命名

- `local_files_page.dart`：`_openFile` 识别不到内置预览格式时直接结束，不再弹
  「暂不支持预览此类型的文件，可使用分享」；单击不支持文件保持静默。
- 多选底栏由仅删除扩为 **移动 / 复制 / 重命名 / 删除 (N)**，使用 `Wrap` 以适配窄屏。
  移动/复制共用泛化后的 `_DestinationDialog`（`sourcePaths`/`sourceDirectories`/`copy`，
  阻止选入任一选中目录自身或子目录；复制允许目标就是源目录）。操作逐项执行、失败不中断，
  结束清空选择、刷新并提示成功/跳过/失败数与首个原因；移动和重命名成功后同步
  `retargetSavedPaths`。
- `LocalFileOperations.copy`：新增文件/文件夹递归复制；同目录隐藏临时
  `.asterlink-copy-*.part` 成功后原子改名；`availableName` 生成 ` (2)` 冲突名；跳过
  内部符号链接和特殊文件并计数；拒绝复制到自身/子目录及根外。
- `_BatchRenameDialog`：序号（基名+起始序号，文件保留扩展名）、查找替换、前缀/后缀三种模式，
  实时列出「旧名 → 新名」；非法名字、与现有项同名或批内重名时标红并禁用确认；名字未变的项
  按跳过处理。新增测试覆盖批量移动/复制/序列重命名、未知文件静默，以及 `copy` 单测。
- 验证（Linux 容器 Flutter 3.41.4 / Dart 3.11.1）：`verify.py test --concurrency 2` 运行
  归档与本地文件相关 11 个测试文件，**72 项通过**；`dart analyze` 无问题。本次尚未重新出包/安装。

### 2026-12-25：批量移动/复制/重命名改动的双端出包与安装（`aa4c9ad`）

- 未启用代理（`dl_proxy.sh` 探测为空），artifact 用 aria2c 直连下载；下载校验与包内
  `SHA256SUMS.txt` 一致。
- **macOS x64**：run 51796758595 一次全绿。artifact `macos-x64-test` id 17854416196，
  100,439,978 字节；DMG SHA-256
  `5e1c911714a73387a56873bc07096e58f60e9a3cd20c1fa3e86c4a33c9ff36fc`、ZIP
  `4ca1560a47c038075a9ffe465fa1d42118b7f6e2030634eab119eebdaf0fa4c0`。备份上一版到
  `.local/macos-backups/文析助手-2.6.0-before-batch-ops-20261225.app`；新 App.framework SHA
  前缀 `6681697c…`（上一版 `f93d85de…`），含 `local-files-move-selected` /
  `local-files-copy-selected` / `local-files-rename-selected` 标记，`codesign --verify
  --deep --strict` 通过，已启动 PID 5776。
- **iOS arm64**：run 51796765837 步骤 1–10 成功（步骤 11 模拟器架构不匹配仍失败，不影响
  device IPA）。artifact id 17854110672，40,397,716 字节；IPA 40,397,015 字节，SHA-256
  `51be25cab680832be427b59a95f29d1427e0332947062e64cc82090e865a6627`，同样含三个批量
  操作的标记。Sideloadly installations id 23：22:29:00 创建、22:29:06 完成，`last_error`
  空、`failures_count=0`。手机端界面仍待确认。

### 2026-12-26：解压/压缩排队、手机多选一行、行菜单复制与紧凑宽度

- 入口调整（`lib/ui/local_files_page.dart`）：
  - 多选底栏从 `Wrap` 改为固定一行六等分 **移动 / 复制 / 重命名 / 压缩 / 解压 / 删除**；
    图标在上、11px 文字在下（`FittedBox` 不折行），最小高度 52。删除去掉整块粉底，只用
    `error` 色 + 图标角标数量；「解压」仅在选中项里有受支持压缩包时可点。320pt 宽下六项仍
    同一 y 坐标、均在屏内。
  - 行尾「…」菜单新增「复制到…」（单项复制复用 `_copyEntries`，不进入选择态），归档仍显示
    「解压」；本地文件的行菜单走新的紧凑参数（min 168 / max 224、内边距和图标更小）。
    `AppPopupMenuButton` 增加可选 `menuConstraints` / `compact`，全局默认 224–320 不变。
  - 顶部工具栏新增「归档任务」时钟按钮（带活动数角标），打开任务清单；有活动任务时底部
    队列条替代原来的单任务进度条（当前文件名/进度/等待数与需要密码数、取消当前任务、展开清单）。
    多选态隐藏队列条让位给选择栏，任务继续跑。
- 新 `lib/archive/archive_queue.dart`：`ArchiveQueue` 挂在 `AppServices.archives`（App 关闭时
  `close()` 取消并等 worker 清理）。**FIFO、同一时刻只跑一个任务**，`ArchiveExtraction` /
  `ArchiveCompression` 的 staging、` (2)` 命名、取消不变。状态
  `queued → running → done | failed | canceled`，另有 `needsPassword`（跳过它执行后面的任务，
  用户输密码后回队尾）。一个失败不阻塞后续；可重试（回队尾并重新预检），可取消运行中/排队中/
  需要密码，可移除终态任务与“清除已完成”。密码只存任务对象内存，终态/取消/重试清掉。
- 预检在任务真正开始时做：解压 `inspectArchive` 后检查 `freeBytes(parent) >= 展开大小 + 16MB`；
  目标名/重名冲突也在开始时才算（串行下连续两个同名解压得到 `a`、`a (2)`）。加密包由队列
  置 `needsPassword`，文件页监听队列自动弹原密码框（错误重试）；密码提示只在文件页 active
  时自动弹，其它页面回到文件页或从任务清单「输入密码」进入。
- 入队入口：行菜单解压/压缩各入队一个；多选底部「压缩」只选一次 ZIP/DZIP，随后每个选中项一个
  任务；多选「解压」只为受支持压缩包入队，普通项跳过并提示数量。入队后提示「已加入…队列」，
  不再出现“正在…请稍候”。解压/压缩完成仍刷新当前目录并提示，失败/取消走任务清单。
- `ArchiveExtractDialog`（下载页「解压…」）改为只做格式摘要/密码确认 → `queue.addExtract` →
  关窗；旧弹窗内的进度/完成/「查看文件」「打开所在文件夹」流程移除，进度统一看归档任务清单。
- 修正队列竞态：取消运行中任务后立刻重试时，旧 worker 迟到的取消异常不能把已回到 `queued`
  的任务再改回 `canceled`；只有仍为 `running` 的同一轮才写终态（新增回归用例）。
- 文档：`docs/LOCAL-FILES-TAB.md` 同步菜单、六项选择栏、队列条、队列语义与提取弹窗的变化。
- 验证（Linux 容器 Flutter 3.41.4 / Dart 3.11.1，本机 macOS 12 仍无法运行 Flutter）：
  `test/archive_queue_test.dart` 11 项（FIFO/单并发/密码跳过/取消/失败隔离/重试/同名冲突/
  真实 zip+dzip 解压压缩/加密重试/取消后即时重试竞态）；
  `test/local_files_archive_queue_ui_test.dart` 5 项（320pt 一行六项与解压禁用态、批量压缩、
  批量解压跳过非压缩包、菜单复制与紧凑约束、队列条与任务清单清除）；
  `test/archive_extract_dialog_test.dart` 2 项与 `test/local_files_archive_actions_test.dart`
  5 项；`local_files_page_test.dart` 5 项、`local_files_operations_widget_test.dart` 7 项也通过。
  `dart analyze` 上述改动无问题。本轮未重新出包/安装，未做真机手工走查。
- 额外尝试 `tool/verify.py full`：容器环境变慢，跑到约 2478 项时已出现约 50 个失败，
  集中在未改动的 `player_widget_test`（22）、`state_key_android_test`（6）、
  `storage_auth_test` / `state_key_recovery_test` 等，失败类型多为 30 秒测试超时；
  为免占用容器中途停止，**full 未通过、不能算作本轮证据**。随后把上述未改动的
  `archive_extractor_test.dart` / `archive_reader_test.dart` 单独重跑也出现过 PBKDF2
  用例 30 秒超时；本轮改动覆盖的测试文件在最近一次并发 2 的 targeted 运行里均通过
  （93 项通过、唯一超时项属于未改动的 archive_extractor_test）。慢机/超时问题另记，
  不是本次改动的失败。

### 2026-12-26：排队/单行选择栏改动的双端出包与安装（`e59a80e`）

- 提交 `e59a80e` 推到 `CrazyDnc/wenxi` 分支 `codex/archive-direct-20261225`；两个
  `workflow_dispatch` 都用 `official=false`，macOS 用 `architecture=x64`。
- **macOS x64**：run 51833435850 一次全绿。artifact `macos-x64-test` id 17868047563，
  99,034,556 字节；DMG SHA-256
  `800791af5204a12582bd6b7e8791793b8d950d6ce517705f84de7c856b6e5d2d`、ZIP
  `ceed0bb0db0585966d4637562b4df8dce4957449582efe0704d6936f22ca27b1`，均与包内
  `SHA256SUMS.txt` 一致；`hdiutil verify`、`unzip -t` 通过。备份上一版到
  `.local/macos-backups/文析助手-2.6.0-before-archive-queue-20261226.app`；新
  App.framework SHA 前缀 `8e5a376d…`（上一版 `6681697c…`），含
  `local-files-archive-tasks` / `local-files-archive-task-password-` /
  `local-files-archive-cancel-all` / `local-files-archive-clear-finished` 标记。
  `codesign --verify --deep --strict` 通过；已启动 PID 27452（2.6.0+260，x86_64）。
- **iOS arm64**：run 51833439412 步骤 1–10 成功；步骤 11 模拟器冒烟仍失败（不影响
  已上传的 device IPA，仍未取得模拟器冒烟通过结论）。artifact `ios-arm64-unsigned-test`
  id 17867357578，40,411,706 字节；IPA 40,411,005 字节，SHA-256
  `1f2977d54a0921853f05a8107a2c9072612f7af4abc46975565f6e83dcfb2347`，与
  `SHA256SUMS.txt` 一致；含上述四个队列标记。Sideloadly installations id 24
  （ipa_id 22）：03:23:22 创建、03:23:55 完成，`last_error` 空、`failures_count=0`。
  手机端界面仍待用户确认。

### 2026-12-27：归档多并发、批量一次密码、传输文件夹内嵌与「文件」导航进度

- **多并发**：`ArchiveQueue` 由单跑改为可配并发（`concurrency`，构造默认 1 保持既有测试语义；
  `AppServices` 从 `AppSettings.archiveConcurrent` 注入，默认 2、上限 8）。调度按 FIFO 补齐
  空闲槽位；取消按任务映射到各自 worker 的 cancel，不再共享单一 `_cancelRunning`。调低并发
  不打断已开始任务。同一任务取消后立即重试时，等旧 worker 的 future 结束（staging 清理完）
  才启动新一轮，保留原「迟到取消异常不覆盖新状态」的竞态保护。`close()` 取消并等待全部
  并行 worker。设置入口：「我的 › 下载设置 › 同时解压/压缩任务数」，对话框复用
  `_ConcurrencyDialog`（泛化为 title/label/prefix/maximum/note 参数），持久化 `archiveConcurrent`。
- **批量解压一次密码**：`_extractSelected` 先对选中项做 ZIP/DZIP 头预检
  （`detectArchiveFormat` + `inspectArchive`，tar 无密码不预检），有加密包时只弹一次
  「批量解压」密码框，密码用于全部加密包；取消则整批不入队。密码框改为返回
  `_ArchivePasswordResult(password, applyToAll)`；自动弹框/任务清单弹框传入队列，
  「同时用于其他 N 个等待密码的任务」复选框随队列实时显示（并行 worker 先后进入
  `needsPassword` 也能覆盖），提交时快照其余等待任务一并 `setPassword`。
- **传输 tab 文件夹内嵌**：`TransfersPage` 包内嵌 `Navigator`（与网盘 tab 同构），
  文件夹任务详情（`DownloadsPage._folder` + `PageFrame`）、页内播放/预览、上传目标目录
  都在 tab 内 push；`MainShell` 记录深度，深度>0 时隐藏外壳 AppBar、系统返回转发给内嵌
  Navigator；`requestDownloadManager` 跳转先把内嵌栈退回列表。深度观察器抽为共享
  `TabNavigatorObserver`（`lib/ui/tab_navigator_observer.dart`），网盘页改用同一实现。
  文件页目录浏览本就是页内切换；文件页预览/播放、解析转存、收藏与设置子页仍走全屏路由
  （沿用 2026-12-26 的取舍）。
  下载/上传详情 bottom sheet 显式 `useRootNavigator: true`：`showModalBottomSheet` 默认
  用最近 Navigator，内嵌后会把 sheet 限高到 tab 区域导致按钮落到折叠线以下（基线对照发现
  的回归，已修）；sheet 属瞬态浮层，保留全屏根浮层布局。
- **「文件」导航进度**：`NavigationActivityStatus` 基类（active/progress/completion/
  description）+ `NavigationArchiveStatus`/`NavigationArchives`（`lib/archive/
  navigation_archives.dart`）观察队列：运行/等待/需要密码计入角标，运行中任务字节聚合为
  环形进度，整批全部成功才脉冲完成。`NavigationTransferIcon` 泛化接受
  `ValueListenable<NavigationActivityStatus>` 与 `completedLabel`，「文件」项复用同一环形
  图标；`AppNavigation`/`LiquidBottomNavigation` 增加 `archives` 参数，`MainShell` 传入
  `services.navigationArchives`。队列条在多任务并行时追加「并行 N 个」。
- 测试：`archive_queue_test` 新增并发/单任务取消/并发升降/close 全取消 4 例；
  新增 `transfers_tab_navigation_test`（手机底部导航与桌面侧栏下文件夹内嵌、返回、通知跳转
  回列表）、`navigation_archives_test`（状态聚合/失败不脉冲/密码计数/文件图标环形与角标）；
  `local_files_archive_queue_ui_test` 新增批量一次密码、错密码一次重试全部 2 例并适配预检
  等待；`settings_controls_widget_test` 新增归档并发校验/持久化/驱动队列用例。

#### 2026-12-27 验证记录（Linux 容器，Flutter 3.41.4 / Dart 3.11.1）

- 环境：容器 `asterlink-flutter`，`--concurrency 1 --timeout 120s`。2 核容器并发跑两个重套件
  会持续满载挂起（本轮两次复现），串行后稳定；日志在 `.local/test-logs-20261227/`。
- 新增/更新套件通过：`archive_queue_test` 15（含 4 个新并发例）、`navigation_archives_test` 4、
  `transfers_tab_navigation_test` 2、`local_files_archive_queue_ui_test` 8（含 2 个批量密码例）、
  `settings_controls_widget_test` 的归档并发例（全文件 12 通过 + 1 个已知存量失败）。
- 相关回归通过：`local_files_page_test` 9、`local_files_operations_widget_test` 8（~1）、
  `local_files_archive_actions_test` 5、`archive_extract_dialog_test` 2、
  `cloud_tab_navigation_test` 3、`download_file_actions_widget_test` 9、`uploads_page_test` 17、
  `rapid_transfers_widget_test` 12、`startup_performance_test` 9（~6）、`widget_test` 65、
  `liquid_navigation_test` 18、`resource_search_widget_test` 102（含底部导航 golden，确认
  「文件」图标 idle 态与原渲染像素一致）。
- 基线对照（worktree `.local/baseline-wt` @ HEAD `2e28777`，`pub get --offline --enforce-lockfile`，
  image 4.10.1）：`download_selection_test` 改动前后失败集合完全一致（7 个：selection-return /
  selection-layout golden 为跨平台字体差异，desktop copy/move 依赖 `Platform.isWindows` 在
  Linux 恒 false）；`background_page_test` 4 个 pumpAndSettle 超时基线同样失败；
  `settings_controls_widget_test` 的 mine-phone-dark-large 基线同样失败。均非本轮引入。
- 基线对照发现的唯一真回归：内嵌 Navigator 后 `showModalBottomSheet` 默认落到 tab 内浮层，
  详情 sheet 被限高、移除记录按钮落到折叠线以下（「failed open exposes record removal」用例）。
  下载/上传详情 sheet 加 `useRootNavigator: true` 后单例与全量重跑通过
  （`download_selection_test` +40 ~1 -7，与基线一致）。
- `python3 tool/verify.py source` 通过（公开文件、版本、文档链接、57 个 Python 工具测试、
  全仓 `flutter analyze --no-pub` 无问题；首轮因新测试 unused import 失败，移除后通过）。
- 未做：`tool/verify.py full` 全量回归、四端真机手工走查、出包安装（本轮未要求）。
  并发解压/压缩的实机性能、批量密码在真实加密样本上的体验需在目标设备另验。

### 2026-12-27：多并发/批量密码/导航常驻改动的双端出包与安装（`3046019`）

- 提交 `3046019`「归档多并发与批量一次密码，传输文件夹内嵌导航常驻，文件导航进度」推到
  `CrazyDnc/wenxi` 分支 `codex/archive-direct-20261225`；`check_public_files --staged` 无
  findings。git push 遇 HTTP2 framing/sideband 抖动，`http.version=HTTP/1.1` 重试成功。
  两个 `workflow_dispatch` 均 `official=false`，macOS 用 `architecture=x64`。
- **macOS x64**：run 52042501433 的 attempt 1 在步骤 7（Build macOS client）成功后，
  步骤 8（macos-smoke/打包）长时间无进展，被 60 分钟 job 超时取消（取消 run 的日志未上传，
  无法定位；冒烟脚本自身只有 45s/35s 短超时，判断为 runner 偶发）。`rerun-failed-jobs`
  的 attempt 2 一次全绿。artifact `macos-x64-test` id 17952947847（99,846,242 字节）：
  DMG SHA-256 `4a89f8c2442f8cc197ca0da38e14d1ba062f343b3aeca52b13eeffa20c6ddb0f`
  （53,374,412 字节）、ZIP `fc5caf6aa032f6d19e9995bd6b00395d7ad41f43fd6b20bfb7f0351684665e87`，
  均与包内 `SHA256SUMS.txt` 一致；`hdiutil verify` VALID、`unzip -t` 通过。主程序 x86_64；
  App.framework 含 `archiveConcurrent`、`local-files-archive-password-apply-all`、
  `tab_navigator_observer`、`navigation_archives` 标记。备份上一版到
  `.local/macos-backups/文析助手-2.6.0-before-archive-concurrency-20261227.app`；新
  App.framework SHA 前缀 `16e9d675…`（上一版 `d86ebc6b…`），`codesign --verify --deep
  --strict` 通过，已启动 PID 63114（2.6.0+260）。
- **iOS arm64**：run 52042505831 步骤 1–10 成功；步骤 11 模拟器冒烟仍失败（与历次相同的
  runner 问题，不影响已上传的 device IPA）。artifact `ios-arm64-unsigned-test`
  id 17949278821（40,439,603 字节）；IPA 40,438,902 字节，SHA-256
  `bf1198b3ddc3e47580b16152e9d45d01489d0045702d81d051c3b9e9f637e9a6`，与清单一致；
  App 为 arm64，含上述四个新标记。**iPhone 当时未连接，用户选择暂缓安装**：IPA 保留在
  `.local/ios-artifacts-20261227/run/`，Sideloadly 已打开该 IPA，连接解锁后即可安装；
  手机端界面待实际确认。

### 2026-12-27：去掉 4GB/65535 限制（Zip64 读写）与现存限制清单

- 需求：压缩超过 4GB 不再拒绝。实现为完整 Zip64 支持（写侧 + 读侧，DZIP 同步）：
  - **写侧**（`archive_compressor.dart`）：移除条目数 >65535 与总大小 >4GB 的拒绝。
    每个条目在写本地头前按 `deflateBound(size) > 0xFFFFFFFF || localOffset > 0xFFFFFFFF`
    决定是否 Zip64（deflate 最坏膨胀有界，避免压缩后才发现溢出）。Zip64 条目：本地头
    version 45 + 0x0001 扩展（bit3 占位 0），数据描述符用 8 字节大小；中央目录仅对溢出
    字段写 0xFFFFFFFF 哨兵并按固定顺序（usize/csize/offset）附 64 位值；条目数 >65535
    或中央目录偏移/大小 >4GB 时写 Zip64 EOCD（记录大小 44）+ locator，经典 EOCD 带哨兵。
    DZIP 用 `UA\x06\x06` / `UA\x06\x07` 签名（`archive_format.dart` 新增常量与 helper）。
  - **读侧**（`archive_reader.dart`）：EOCD 扫描遇到哨兵或 locator 时解析 Zip64 EOCD
    （校验 disk=0、总盘数=1、entriesHere==entriesTotal、记录大小≥44、中央目录签名）；
    中央目录 0x0001 扩展按哨兵条件读取 usize/csize/offset/disk；仍拒绝分卷（disk≠0）。
    无 locator 的哨兵 EOCD 视为损坏。本地头 extra 长度本就参与数据偏移计算，Zip64 本地
    头自然兼容；数据描述符不参与校验（沿用原设计）。
- 测试：新增 `test/archive_zip64_test.dart`：CPython `force_zip64` 小夹具（本地 Zip64
  扩展 + 8 字节描述符，zip/dzip 双格式）；手工构造的 Zip64 EOCD + 中央哨兵夹具（声明
  5GB，CPython 独立解析核对）；4GB+7 稀疏文件压缩→读回（首块流式验证 Zip64 本地头数据
  偏移）；65536 个空文件 + 根目录共 65537 条目，ZIP/DZIP 双格式压缩→条目数读回。
  夹具登记在 `test/fixtures/README.md`。原「拒绝 Zip64」用例改为「哨兵无 Zip64 记录报损坏」。
- **现存限制清单**（本次之后仍然保留的边界）：
  1. 格式：仅 ZIP/DZIP/TAR/TAR.GZ/TGZ；7z、rar、iso、单文件 `.gz`、分卷（多卷）不支持。
  2. 压缩方法：仅 Stored(0)/Deflate(8)；bzip2/lzma/zstd 等拒绝。压缩写侧固定 Deflate level 6。
  3. 加密：读取支持 WinZip AES 与 ZipCrypto；**写侧只生成不加密包**。
  4. 条目名：ZIP 格式 u16 字段，单条目名 ≤65535 字节；非 UTF-8 名按替换字符解码。
  5. 中央目录 ≤64MB（一次性读入内存的守卫，约可容纳数十万条目）。
  6. 解压空间预检：展开总大小 + 16MB 余量 ≤ 目标卷剩余空间，否则任务失败可重试。
  7. 解压炸弹防护：实际写出字节不得超过声明值；CRC/大小收尾校验（AE-2 只信 HMAC）。
  8. tar.gz：先解到系统临时目录的 tar，需要约等于解压后 tar 大小的额外临时空间。
  9. 安全：拒绝绝对路径/`..`/盘符/NUL 穿越；符号链接与特殊文件跳过并计数；不还原权限位。
  10. 重名：解压目标/压缩输出同名自动 ` (2)`…，编号上限 10000，超出报错。
  11. 时间：DOS 时间戳范围 1980–2107（超出截断）。
  12. 队列：并发 1–8（设置可调）；仅内存，App 被杀不恢复；iOS 不承诺后台完成。
  13. 文件管理名字规则（新建/重命名/导入）：≤180 字符，禁 `.` 开头、`/`、`\`、控制字符等。
  14. dzip 密码：追加字节找回最多试 256 个候选（算法边界，非用户可配）。

#### 2026-12-27 Zip64 验证记录（Linux 容器，串行）

- `test/archive_zip64_test.dart` **4 项全部通过**：Python `force_zip64` 夹具（zip/dzip）；
  Zip64 EOCD 哨兵 + 中央 64 位 usize/offset 夹具（zip/dzip，`small.txt` 经偏移哨兵正常
  解压）；4GB+7 稀疏文件经 `ArchiveCompression` isolate 压缩（约 46s）→ 读回声明大小与
  首块数据；65536 空文件 + 根目录共 65537 条目，ZIP/DZIP 双格式压缩→条目数读回（约 3.5 分钟）。
  重测试经 isolate 包装器运行（flutter_tester 测试 zone 内直接跑 4GB 会慢约 6 倍导致超时；
  大量小文件用同步创建/清理）。
- 独立互操作：CPython 3.9 `zipfile` 解析上述 4GB 产物，`file_size=4294967303`、
  `compress_size=4174507`，并正确读取首 64 字节（验证了写侧 Zip64 本地头扩展与 8 字节
  数据描述符）。零填充压缩后物理归档仅约 4MB，EOCD 不溢出属预期；EOCD 溢出路径由
  65537 条目用例覆盖。
- 相邻套件通过：`archive_reader_test` 18（含改写的哨兵损坏用例）、`archive_compressor_test` 8、
  `archive_path_guard_test` 4、`archive_tar_test` 6、`archive_extractor_test` 7、
  `archive_extract_dialog_test` 2、`local_files_archive_actions_test` 5、
  `local_files_archive_queue_ui_test` 7。
- `python3 tool/verify.py source` 通过（含新夹具的公开文件检查、全仓 analyze 无问题）。
- 未做：full 全量回归、真机 >4GB 实文件压缩/解压体验（稀疏文件验证了记录布局，真实
  大文件的耗时与磁盘占用需在目标设备另验）；未出包。
