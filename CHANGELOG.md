# 更新日志 / Changelog

## [10.3] — 2027-01-02

### 修复 / Fixed
- 原生导入 iPod 缺 ffmpeg：此前组件包不含 ffmpeg，没装过 Homebrew 的用户导入预览直接失败。现自动补装独立 ffmpeg 小包（约 18MB），设置页可一键安装。
  Fixed native iPod import failing without ffmpeg; a small ffmpeg pack (~18MB) now installs automatically, with one-click install in Settings.

## [10.2] — 2027-01-02

### 修复 / Fixed
- Apple 账号登录假成功：登录时后台服务抢占登录盘，导致没走二次验证就报成功、下载封装失败。现登录期间互斥保护，登录结果三重验真，未完成明确报错。
  Fixed fake Apple login success caused by background service racing the login disk; login is now mutually exclusive and verified, incomplete login reports clearly.
- 设置页新增「退出登录 / 清除登录数据」，只清登录会话不动曲库；连续下载接口 500 时提示重新登录。
  Added sign-out / clear login data in Settings (library untouched); repeated HTTP 500 now prompts re-login.
## [10.1] — 2027-01-01

### 修复 / Fixed
- 原生写入引擎 podkit 漏装：组件包内文件名为 podkit-arm64，此前安装代码找不到而静默跳过，全新用户一直显示未安装。现按架构正确安装，缺失时设置页一键补齐。
  Fixed podkit engine never installing for fresh users (pack ships `podkit-arm64`, installer looked for `podkit`); Settings now offers one-click completion.

## [10.0] — 2027-01-01

### 改进 / Improved
- 下载异常日志带具体接口与状态码（如 HTTP 500 @ /key），定位更快；脱敏不变。
  Download error logs now include the failing endpoint and status code (e.g. HTTP 500 @ /key).
- 组件版本自检：设置页显示已装组件版本，旧版一键更新（老用户首次升级显示「需更新」属正常，点一次即可，不影响登录与曲库）。
  Component version self-check with one-click update in Settings.
- 代理设置透传给本地下载服务；无代理零变化。
  Proxy settings are now passed through to the local download service.
- 队列与日志显示真实歌名，替代「第 N 首」。
  Queue and logs show real track titles instead of "Track N".

## [9.9] — 2027-01-01

### 修复 / Fixed
- 下载失败不再无限轮回重试：下载与封装双阶段都加止损，失败后停下并在队列与日志明示原因（脱敏），临时文件清扫，运行日志落盘、重启保留上轮记录。
  Download failures no longer retry forever: loop guards now cover both download and packaging stages, failures stop with a clear reason in queue and log, temp files are swept, and logs persist across restarts.
- 大歌单与含数字歌名不再被误判为网络错误（如 500 首歌单、500 Miles）。
  Large playlists and track titles containing numbers (e.g. 500-track lists, "500 Miles") are no longer misread as HTTP errors.
- 部分专辑曲目标题显示为 songs 时改为显示「第 N 首」。
  Tracks whose title came through as "songs" now show as "Track N".

## [9.8] — 2026-12-31

### 修复 / Fixed
- iPod 缺旧式 SysInfo 型号标识时原生导入不再把所有无损曲目判为转码拦截：预览前自动补齐型号标识（先备份原文件，不动曲库与音频），ALAC 恢复直拷。
  Native import no longer blocks all lossless tracks when the iPod lacks the legacy SysInfo model file: the model identifier is restored automatically before preview (original backed up, library and audio untouched), so ALAC copies directly again.
- 本地文件夹导入前置格式预检：选完文件夹即标明哪些曲目直拷、哪些需无损转换、哪些不支持，不再等预览才整批失败。
  Local folder import now pre-checks formats up front: direct-copy, lossless-convert and unsupported tracks are labelled before preview instead of failing the whole batch.

## [9.7] — 2026-12-31

### 修复 / Fixed
- 原生导入增量去重不再因已有曲目元数据差异整批中止：设备上已有、同名但流派/年份等字段不同的旧歌自动跳过（不修改旧歌），新歌正常预览导入，只增不删不变。
  Native import incremental dedup no longer aborts the whole batch over metadata differences on existing tracks: tracks already on the device with differing genre/year etc. are skipped untouched, new tracks import normally, add-only guarantee unchanged.
- 原生导入报错与运行日志带具体原因：计划统计（新增/跳过/修改/移除/升级）、涉及曲目与冲突字段、引擎错误摘要，不再只有一句「预览未完成」。
  Native import errors and logs now show the concrete reason: plan counts, affected tracks, conflicting fields and engine error summary.

## [9.6] — 2026-12-30

### 修复 / Fixed
- 网易云曲目 Apple Music 未收录时自动切备用源直下（如用户自传 BGM），不再直接报错中止；未开备用源时明确提示哪首未收录。
  When Apple Music does not carry a NetEase track (e.g. user-uploaded BGM), it now falls back to the NetEase source automatically instead of aborting; without the fallback enabled, the message names the missing track.
- QQ 音乐单曲、专辑、歌单与手机短链全支持（此前仅公开歌单），报错区分链接无法识别、接口失败与歌单为空。
  QQ Music single tracks, albums, playlists and mobile short links are all supported (previously public playlists only), with distinct errors for unrecognized links, API failures and empty playlists.

## [9.5] — 2026-12-30

### 修复 / Fixed
- 网易云单曲与移动端链接：修复单曲接口字段解析导致「歌曲或专辑信息不完整」，放行手机 App 的 y.music.163.com 分享域名与 163cn.tv 短链。
  NetEase single-track and mobile share links: fixed song-detail field parsing that reported incomplete info; y.music.163.com share links and 163cn.tv short links are now accepted.
- 网易云个人歌单容错：歌单含个别云盘、电台或失效曲目时不再整单拒绝，保留全部有效曲目继续下载。
  NetEase personal playlists tolerate individual cloud/radio/dead tracks instead of rejecting the whole playlist.
- QQ 音乐双接口解析：新增现代官方接口并自动分页拉取大歌单，旧接口兜底回退，短链歌单 ID 提取增强。
  QQ Music dual-endpoint parsing: modern official endpoint with automatic pagination for large playlists, legacy endpoint as fallback, stronger short-link ID extraction.

## [9.4] — 2026-12-30

### 修复 / Fixed
- 队列「一直产生新任务」：Apple 直链歌单同一曲目重复输出时按序号原地去重，不再无限追加任务行；同一曲目反复重启达阈值自动止损。
  Queue no longer spawns endless tasks: repeated per-track output in Apple direct-link playlists is deduplicated in place, with a stop-loss on repeated restarts.
- 跨区失败重试风暴：匹配前等待账号真实地区就绪、账号地区不再被单曲链接覆盖；无版权曲目直接跳过不重试；连续 6 首硬失败自动暂停队列；杜绝双 QEMU 并发。
  Cross-region retry storm fixed: matching waits for the real account storefront, which track links can no longer overwrite; unavailable tracks skip without retries; six consecutive hard failures pause the queue; duplicate QEMU instances are prevented.
- 澳洲/马区/美区等英文商店华语歌单 ISRC 桥接：中文歌名在本区搜不到时，经中文区核验提取 ISRC 反查本区正版直链，精准锁定同一录音。
  ISRC bridging for Chinese playlists in English-language storefronts (AU/MY/US): when a Chinese title misses locally, the recording is verified via a Chinese storefront and matched back by ISRC.

## [9.3] — 2026-12-30

### 修复 / Fixed
- 老用户升级无损迁移：从 v8.6 升级后自动扫描旧位置的 config.yaml 并迁移（保留手配的 proxy、storefront 等），同时双写备份，挪动或重装 App 不再丢配置。
  Lossless upgrade migration: config.yaml from v8.6-era locations is found and migrated automatically (keeping hand-tuned proxy/storefront), with a backup copy so moving or reinstalling the app never loses settings.
- 启动后台预热下载服务：打开 App 即静默唤醒 wrapper，冷启动等待放宽到 45 秒；已登录老用户唤醒期间显示「正在唤醒 / 待机就绪」，不再误报未登录。
  The download service now pre-warms in the background at launch with a 45s cold-start window; signed-in users see "waking up / standby" instead of a false signed-out warning.
- 自动读取登录账号真实所属区并对齐 storefront 与跨平台匹配地区。
  The signed-in account's real storefront is read from the service status and aligned automatically.
- 队列页报错横幅：下载失败时顶部红色横幅说明原因，并提供「下载组件 / 检查登录 / 查看日志」快捷入口。
  The queue page now shows a prominent error banner with one-click fixes (provision components / check sign-in / view logs).

## [9.2] — 2026-12-30

### 修复 / Fixed
- 跨区 Apple Music 歌单直链（如马来西亚区）整单下载被防卡死熔断误杀：多曲连续输出时正常切歌的进度 100% → 0% 被误判为死循环。现在正常完结重置计数、仅低位回退计入死循环，整单模式不再强杀进程。
  Cross-region Apple Music playlist links (e.g. Malaysia storefront) were being killed by the anti-stall detector: normal track changes (progress 100% -> 0%) in a continuous multi-track run were miscounted as a loop. Completion now resets the counter, only low-progress rollbacks count, and whole-playlist mode no longer force-kills the process.
- 跨区 storefront 自动同步：Apple 链接的地区码（my/us/jp/hk/tw 等）自动写入配置，跨平台匹配也不再硬编码国区。
  The storefront from an Apple link (my/us/jp/hk/tw, etc.) now syncs into the config automatically, and cross-platform matching no longer hardcodes the China storefront.
- Apple 直链歌单逐首状态透出：队列页实时展开每首的进度、已存在跳过与异常，重跑已有歌单不误报失败。
  Apple direct-link playlists now expand into per-track queue items with live status; already-downloaded tracks show as skipped instead of failing the rerun.

## [9.1] — 2026-12-29

### 修复 / Fixed
- 真机原生导入「点导入后进度条自己消失」：podkit 引擎查找补上组件包实际安装位置（Application Support），组件备齐时自动把 podkit 与 libgpod 绑定装到该位置；导入失败时界面常驻错误横幅，不再静默消失；Cover Flow 聚合与规格校验补齐逐首进度。
  Native import silently vanishing on a real iPod: the podkit engine lookup now covers where the component pack actually installs it (Application Support), component setup installs podkit and its libgpod binding there, failures show a persistent error banner instead of disappearing, and Cover Flow staging / spec validation report per-track progress.
- 无 Homebrew 的新 Mac 也能原生导入：音频规格探测与解码校验新增系统原生 AudioToolbox / AVFoundation 回退，不再硬依赖 ffprobe / ffmpeg（仅超规格降采样、FLAC 转 ALAC、Cover Flow 标签重写仍需可选安装 FFmpeg，界面会提示）。
  Native import now works on a fresh Mac without Homebrew: audio probing and decode validation fall back to system AudioToolbox / AVFoundation instead of hard-requiring ffprobe / ffmpeg (only hi-res downsampling, FLAC-to-ALAC, and Cover Flow tag rewriting still need optional FFmpeg, with an in-app note).
- 从 Finder / Dock 双击启动时 PATH 缺失导致下载子进程找不到 ffmpeg：启动下载服务与 wrapper 时显式注入完整 PATH。
  Finder/Dock launches inherit a minimal PATH that hid ffmpeg from the downloader; the app now injects a full PATH when starting the download service and wrapper.
- 下载中断遗留的零秒空壳 .m4a 不再混入曲库与导入队列：结单与扫描统一校验音频有效性，空壳移入废纸篓并计为失败。
  Zero-second shell .m4a files left by interrupted downloads no longer enter the library or import queue; they are validated out, moved to Trash, and counted as failures.
- 正式版构建：构建脚本改 release 优化构建并 strip，自动剥离 Xcode 工具链 rpath；二进制从约 12 MB 降到约 2.5 MB，不再携带编译机路径。
  Release build: the build script now compiles with optimizations, strips symbols, and removes Xcode toolchain rpaths; the binary drops from ~12 MB to ~2.5 MB with no build-machine paths left inside.

## [9.0] — 2026-12-28

### 新增 / Added
- 全新六页界面：主页、队列、资料库、导入 iPod、NCM 解码、设置，侧边栏导航，窗口加大到 1120×720。队列页可按全部 / 进行中 / 已完成 / 跳过与异常筛选，跳过的曲目给出候选匹配供人工复核，也可走网易云补下；资料库页可搜索本地已下载曲目；NCM 解码页支持把 .ncm 文件或文件夹拖进来直接解码。
  New six-page interface (Home, Queue, Library, Import iPod, NCM Decode, Settings) with sidebar navigation and a larger 1120×720 window. The queue filters by all / active / done / skipped-and-failed, skipped tracks show match candidates for manual review with a NetEase fallback, the library page searches local downloads, and .ncm files or folders can be dropped onto the decode page.
- 导入页新增本地文件夹导入：选文件夹先预览再导入，三种呈现方式可选——保持原专辑、仅建播放列表、Cover Flow 专辑（统一封面生成合集）；导入页按识别到的型号显示 iPod classic / Video / nano 机身图。
  Local folder import on the Import page with preview first and three presentation modes: keep original albums, playlist only, or Cover Flow album with unified artwork. The import page shows an iPod classic / Video / nano render matching the detected model.
- 设置页分区：Apple 账号、网易云账号、音质与通道、封面与文件、组件与服务、运行日志、设备维护、关于。
  Settings is split into sections: Apple account, NetEase account, quality & channels, artwork & files, components & services, logs, device maintenance, and About.

### 修复 / Fixed
- 原生导入辅助脚本 `native_library.cjs` 随 App 打包进 Contents/Resources，代码依次从项目 script/、App 内置资源、Application Support 查找；发布包不再依赖源码工程，原生曲库初始化与播放列表导入在干净机器上也能找到引擎，并补了回退路径回归检查。
  The native-library helper `native_library.cjs` now ships inside the app bundle (Contents/Resources) with a root -> bundle -> Application Support fallback, so native library initialization and playlist import no longer depend on a source checkout; a regression check covers the fallback.
- App 不在源码工程里运行时，数据统一落到 `~/MusicBridge`，不再把下载目录、work/ 与 config.yaml 撒在 App 旁边（桌面、下载文件夹等可写位置）。
  When the app runs outside a source checkout, its data now goes to `~/MusicBridge` instead of scattering downloads, work/ and config.yaml next to the app bundle.
- 下载卡在 0–11% 反复重试：新增进度循环检测，进度反复重置判定为卡死并终止该曲；每首最多尝试 3 次，退避 5 秒 / 15 秒，不再无限重试。
  Downloads stuck looping between 0–11%: a progress-loop detector now terminates a track whose progress keeps resetting, with at most 3 attempts and 5s / 15s backoff instead of retrying forever.
- 地区预检：Apple Music 链接的地区与本地配置不一致时在日志中提前提醒；配置里地区解析不再被引号和换行干扰。
  Region precheck: warns in the log when an Apple Music link's storefront differs from the local config; config storefront parsing is no longer confused by quotes or newlines.
- 组件包更新到 components-6，下载支持断点续传，可暂停后继续，也可取消备齐。
  Component pack updated to components-6; its download supports resume after pausing and can be cancelled.
- 仓库补齐 VERSION 文件（构建脚本一直依赖它打版本号，此前仓库里缺失导致源码构建直接失败）。
  Added the missing VERSION file the build script stamps into the bundle; without it a source build failed immediately.

## [8.3] — 2026-12-05

### 修复 / Fixed
- 登录成功后状态不变绿：在登录窗口里输完账号密码、日志已经写了登录成功，回到软件却还显示没登录，必须手动点一次「检查状态」才行（已收到 4 例）。原因是登录完成后软件只反复探测下载服务、却没人把服务启动起来。现在登录后会自动把服务拉起来并持续检测（最长约 15 分钟，覆盖输密码和等验证码的时间），登录一落地状态就自动变绿，不用再点。
  Fixed the status light never turning green after a successful Apple login (4 reports): the post-login poll only probed the download service but never started it. The poll now starts the service once the login VM exits and keeps watching for about 15 minutes, so the status turns green on its own.

## [现行源码] — 2026-11-05

版本 / Version: SwiftUI v4.3（bundle id `cn.unmeta.musicbridge.rebuilt`），提交 / commit `c199aa4`

### 变更 / Changed
- 下载默认音质改为 Apple Lossless 无损档并封顶 48 kHz（`alac-max` = 48000），不再默认下 Hi-Res 高采样率——配合 iPod Classic 的 48 kHz 输出上限，免得下回来还要再转码一遍
  Default download quality is now Apple Lossless capped at 48 kHz, matching the iPod Classic's 48 kHz output ceiling — no more hi-res downloads that need transcoding afterwards
- 下载改为整单平铺：一张歌单的歌直接平铺进以歌单命名的单个文件夹，不再按歌手、专辑拆子文件夹（amdl 新增 `--save-subfolder`）
  Downloads are now flat: a whole playlist lands in a single folder named after the playlist, with no per-artist or per-album subfolders
- 导入改为单层结构：导入 iPod 时只建一层以歌单命名的文件夹，歌曲按歌单顺序编号平铺，同名 jpg 封面一并导入
  Imports are now single-level: one folder named after the playlist, tracks flat inside numbered in playlist order, same-name jpg covers included

### 修复 / Fixed
- 修复导入时把歌曲套进多层嵌套副本目录的问题（歌单名/歌单 ID/UUID/逐首编号文件夹），现为单层歌单文件夹
  Fixed imports nesting tracks inside multi-level generated folders; they now land in a single playlist folder

### 说明 / Notes
- 音源机制：以网易云歌单信息为索引，实际音源是 Apple Music，下载后解密
  How it works: NetEase playlists serve as the index; the actual audio is downloaded from Apple Music and decrypted
- 文档补齐：界面口径统一为 SwiftUI，补平铺下载与单层导入的行为说明，与 Rockbox 固件仓库互链（提交 `423ea4b`）

## [文档] — 2026-11-06

- 新增英文版 README.en.md，README 顶部加中英切换链接（提交 `deca6bd`、`15ba889`）
  Added README.en.md with a language switcher at the top of both READMEs

## [源码测试版] — 2026-10-08

- 首次公开源码（source beta，提交 `bf246c2`）；此后现行源码已换代为 SwiftUI v4.3（见顶部条目）
  Initial public source beta; the current source has since moved on to the SwiftUI v4.3 tree above
