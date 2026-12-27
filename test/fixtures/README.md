# 兼容性测试样本

`player-pgs.mkv` 是 tool/fixtures/make_pgs_sample.py 生成的原创小视频，内嵌 PGS 绿色矩形图形字幕，不含第三方视频或账号信息。用于验证真实 Windows libmpv 的图形字幕解码、自动选择、手动切换、缩放和位置调整，不能用文本字幕渲染测试替代。

`player-ass.mkv` 是 tool/fixtures/make_ass_sample.py 生成的原创小视频，内嵌带字体、字号、绿色文字及底部边距的 ASS 对白字幕。与 PGS、UTF-8 内嵌字幕样本一起，用真实渲染像素验证暂停时缩放、移动、恢复原设置及重新打开视频后保留设置；生成器只在重新生成样本时需要 Pillow。

`legacy-jvm-backup.json` 是用于验证原 JVM 备份能被 Dart 正确解密的固定样本，密码为测试代码公开使用的 `测试密码123`。

公开前已解密核验：夸克 Cookie、123 账号与密码均带有 `fixture` / `test-only` 标记，登录 UUID 为模拟值，迅雷设备标识由同一字符重复组成。它不包含真实账号或可用登录凭据。

保留固定密文可以检查跨语言加密兼容性，不能在测试运行时使用待测 Dart 加密实现重新生成它。源码扫描只按 `tool/public-fixtures.json` 中的路径、标准化为 LF 后的 SHA-256 和明确规则放行；修改内容或复制到其他路径会重新触发检查。

`archive/vconet-blog-aes256-123456789.dzip` 是 [V-Conet/undzip](https://github.com/V-Conet/undzip) 配套文章公开的 297 字节加密 dzip 样本（SHA-256 `ca39636ea8e72efd8cd7c4613f58209c1219ea4ba94ab07bd8e49d2be15523a4`），公开测试密码 `123456789`，内含 `test.txt`（`hello,world`）。它固定了 dzip 的 `UA` 签名变体和 WinZip AES-256 追加字节密码的做法，不能由当前实现重新生成；来源项目为 MIT 许可。

`archive/zip64-forced-small.zip` 由 CPython 3.9 `zipfile` 以 `force_zip64=True` 生成（254 字节，SHA-256 `59f4f0203fb7f4506556dbaf68ee55c89cd87b57c3e7327006f92864364b3234`），含 `hello.txt`（`hello zip64`，本地头带 Zip64 扩展、8 字节数据描述符）与普通 `plain.txt`，用于验证读取侧对 Zip64 本地头/描述符的互操作；可用 `asDzipBytes` 转成 dzip 变体。

`archive/zip64-eocd-declared.zip` 是手工按 APPNOTE 布局构造的 393 字节样本（SHA-256 `6c9c623f175067676acc0abb39bd512413d3887e576828a2257e23b1516536f7`，已用 CPython `zipfile` 独立解析并读取核对）：`huge.bin` 声明 5GB 展开大小（中央目录 0xFFFFFFFF 哨兵 + Zip64 扩展），实际载荷仅 16 字节，只用于中央目录/Zip64 EOCD 解析测试，不可解压该条目；`small.txt` 的本地偏移同样走哨兵 + Zip64 扩展（真实偏移在扩展里），可正常解压。经典 EOCD 带哨兵值，必须经 Zip64 locator 解析。
