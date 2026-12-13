# HE Manager iOS 完善计划与开发交接

交接日期为 2026-12-03。下一轮优先交付「发现 → 外部收藏 → 提交服务器下载 → 查看进度 → 打开已入库作品」的原生流程。这次交接完成了代码与接口盘点，首轮原生外部收藏和任务页面尚待开发。

当前实现与验收见第 4 节的开发进展。

## 1. 从哪里接手

| 项目 | 已核对的基线 | 接手方式 |
| --- | --- | --- |
| iOS 客户端 | 本机 `/Users/kaz/Desktop/HE project/HE-Manager-iOS`，分支 `main`，客户端实现截止 `4566bb5`，原生基础提交为 `776dea9` | 从该目录打开 [HEManager.xcodeproj](HEManager.xcodeproj)。同级旧目录 `HE_manager`、`HE_manager_App` 不作为开发基线 |
| 客户端远端 | `kazalter/HE_manager_App` 的 `origin/main` 在核对时为 `86bfd14`，缺上述两个 iOS 提交 | 换机器接手时，先从本机移交含这些提交和本计划的分支。可在仓库根运行 `git bundle create HE-Manager-iOS-handoff.bundle main`，在新机器执行 `git clone -b main /收到的路径/HE-Manager-iOS-handoff.bundle HE-Manager-iOS` |
| Web 与 API | GitHub `kazalter/HE_manager` 与 Linux 部署目录 `/opt/stacks/he-manager` 的 HEAD 均为 `596d23e` | 对照该提交的竖屏页面及后端路由。临时参考副本在 `/tmp/he-server-reference-1202`，换机器可按下方链接重新检出 |
| 运行环境 | SwiftUI，iOS 17 起，iPhone 和 iPad，scheme 为 `HEManager` | 局域网默认入口为 `http://192.168.0.101:8011`，同时提供 API 与 Web。独立 API 端口为 `8010`。原生流程应能仅凭 API 地址工作 |
| 既有验证 | 上一轮独立 iPhone 模拟器集成测试 2 项通过，0 失败、0 跳过 | 结果对应 `4566bb5`。它覆盖媒体库主流程与服务器连接，新的来源操作和任务处理需新增用例 |

上游代码以固定版本为准。[竖屏路由](https://github.com/kazalter/HE_manager/blob/596d23e/frontend/src/router/index.ts) · [手机导航](https://github.com/kazalter/HE_manager/blob/596d23e/frontend/src/components/MobileNavigation.vue) · [服务器部署对应源码](https://github.com/kazalter/HE_manager/tree/596d23e)

## 2. 全 App 功能对照与完成标准

下表用作验收清单。执行时按行记录具体动作、覆盖的账号角色、客户端提交和验证结果。每轮先在竖屏 Web 用同一套测试数据走一遍，再在 App 验证同一动作的结果。Web 后续有变更时，先记录新的参考提交。

| 范围 | 当前 iOS 能力 | 后续交付与验收 |
| --- | --- | --- |
| 连接、登录、设置账号 | 服务器检测、首个管理员初始化、登录、钥匙串恢复、退出 | 验证空服务器、旧会话、密码变更、无权限、切换服务器。退出后清除账号视图和轮询，新会话看不到上个账号的缩略图、任务或筛选结果 |
| 媒体库与收藏 | 四类媒体、搜索、排序、组合筛选、海报或列表、继续浏览、分别保存当前浏览状态 | 逐项核对竖屏排序和过滤、页边界、无结果、返回位置。搜索后打开作品并返回，条件与滚动位置应保留；修改评分或收藏后两个标签页应一致 |
| 作品详情与整理 | 收藏、评分、标题和标签编辑、基本元数据与进度 | 补齐 Web 手机详情可用的来源、元数据和相关跳转，以及授权角色的整理操作。用同一作品从详情写入、返回列表、再由 Web 读回 |
| 漫画与图片 | 单页、选页、长条、续读、图片浏览及同类切换 | 核对缩放、单手翻页、条漫定位和旋转；用长漫画、大图、缺页、横竖混排验证首屏、回退位置与内存。失败页可单独重试 |
| 视频与 ASMR 播放 | 系统视频播放、同类切换、音轨、定位、倍速、已有字幕 | 对照移动视频控件、音频全局播放和续听行为。验收切轨、切作品、锁屏、来电中断、耳机断开和恢复；测试最后一次服务端进度与界面一致 |
| 发现、四个外部来源 | 原生来源入口、已同步漫画和音频预览、随机漫游；来源主流程使用 Web | 优先执行第 3 节。每个来源至少走通一条有数据的操作流程，并覆盖无配置或上游不可用 |
| 下载任务 | 「发现」和「更多」都打开 Web 下载页 | 两个入口共用原生任务中心，核对任务来源、进度、可执行动作、重启恢复与完成后的入库结果 |
| 创作者、数据看板 | 创作者列表、搜索及作品跳转；数据看板已有概览，完整统计通过 Web | 补作者索引、作者详情筛选与未入库提示；补资产结构、入库趋势、年度活动和待整理入口。计数、筛选、跳转目标在相同数据集上与 Web 对得上 |
| 标签管理、库维护 | 单作品标签编辑原生；标签管理、查重与丢弃记录使用 Web | 原生实现按命名空间查找、重命名、合并、零引用清理；查重走完检测、比对、选择保留和结果回读；丢弃记录能查看拦截原因和恢复导入资格 |
| 设置、用户与管家 | 明暗外观原生；服务器设置、用户管理、媒体库管家使用 Web | 按权限补媒体目录与扫描、同步和代理、用户管理、管家对话与建议审批。服务端设置与设备外观分开。管理动作在独立测试库核对成功、拒绝、取消、部分失败 |
| 角色鉴赏与碧蓝航线 | 两个入口使用 Web | 对照 BD2 Spine、Live2D 的选择、加载、动画控制、全屏和返回。建议先原生化选择与导航，复用已验证的渲染器，再用真机验证资源占用；是否替换渲染器单独记录 |
| 跨页面体验与分发 | 共用画廊设计、四标签导航、Xcode 工程及 UI 测试 | 补齐深浅色、动态字体、VoiceOver、窄屏与 iPad；完成签名真机安装、从旧版升级、连接已有媒体库和最终回归 |

## 3. 下一轮优先交付：外部收藏与下载

### 第一条可验收流程

1. 在独立测试库准备一个 WNACG 来源、两个待下载收藏和一个已入库收藏。先让「发现 → WNACG」在原生页显示列表、搜索、封面和入库状态。点击已入库项应直接进入阅读器，关闭后回到原列表。
2. 勾选其中一项，显示所选数量和**服务器下载目录**，提交后用返回的 `job_id` 直达任务。让「发现」右上角与「更多 → 下载任务」都打开这个任务中心。
3. 离开页面、终止并重启 App，再从「更多」打开同一任务。用测试服务分别制造完成、部分失败与取消，验证只重试失败条目、终态停止轮询、成功作品能在库内打开。此时再把共用能力接到 ASMR。
4. 接入 X 与 Pawchive 时分别实现其任务类型；最后把首页「已同步收藏」中的未入库条目接到相应来源的原生详情或选择页，消除从旧入口绕回 Web 的路径。

### 四个来源的具体工作

| 来源 | 原生页面与操作 | 接口及易错点 |
| --- | --- | --- |
| WNACG | 选择或首次配置来源、收藏地址与 Cookie、同步页数；搜索与分页、多选、下载目录、自动同步状态、失败项重试。对照 Web 处理已入库与已丢弃条目 | `GET /external/sources`；`GET /external/favorites` 带 `source_type`、`source_id`、`search`、`offset`、`limit`，总数读 `X-Total-Count`；`POST /external/wnacg/sync` 和 `/external/wnacg/downloads`。下载体包含 `item_ids`、`download_root_path` |
| ASMR | 登录或复用服务端凭据、播放列表、镜像、音频格式与有无音效版本、同步、按作品选择下载，入库后进入原生播放器 | `POST /external/asmr/sync` 需要 `api_base`；列表与下载结构同 WNACG。当前来源响应模型未声明部分 ASMR 配置，且同步请求的格式与版本默认均为 `all`。先用带非默认值的测试来源验证往返；若读不到原值，需补服务端只读配置字段或让用户显式选择，避免一次同步改掉原筛选 |
| X | 来源设置与已存 Cookie 状态、直接同步、通过系统文件选择器导入 ZIP、分状态查看帖子与原帖；下载媒体、暂停、继续、取消、仅重试失败或跳过项 | `/x/sources/{id}/archive` 为 multipart 上传；`/x/sources/{id}/sync` 与 `/x/imports` 分别产生同步和导入任务。用 `active-sync`、`active-job` 恢复，分别查询 `/x/syncs/{job_id}`、`/x/imports/{job_id}`。按帖子和媒体两个计数显示进度 |
| Pawchive | 作者搜索、收藏作者、账号收藏与本地收藏、作者作品分页、图片与视频预览；选择帖子或单个附件、预览下载范围、提交、看附件明细、重试与打开本地媒体 | 从 `/external/pawchive/capabilities` 获取能力；区分 `/favorites` 与 `/account/favorites`。作品分页用游标，封面与附件走服务器代理；`/downloads/preview` 后提交 `/downloads`，用任务列表及明细恢复，附件有 `media_id` 时跳转。覆盖服务关闭、账号未连接、无可下载附件 |

Web 实现入口集中在[四个来源面板](https://github.com/kazalter/HE_manager/tree/596d23e/frontend/src/components/external)和[下载任务页](https://github.com/kazalter/HE_manager/blob/596d23e/frontend/src/views/DownloadsView.vue)。请求字段以[收藏与 X 的模型](https://github.com/kazalter/HE_manager/blob/596d23e/backend/app/schemas.py)、[外部收藏路由](https://github.com/kazalter/HE_manager/tree/596d23e/backend/app/routers/external)、[X 路由](https://github.com/kazalter/HE_manager/blob/596d23e/backend/app/routers/x_import.py)和[Pawchive 路由](https://github.com/kazalter/HE_manager/blob/596d23e/backend/app/routers/pawchive.py)为准。

### 任务恢复、权限与界面

- **跨设备能看到哪些任务。** WNACG 和 ASMR 的现有接口按已知 ID 查询或取消，Web 也是从自己的存储恢复 ID。iOS 应按服务器和账号保存自己拿到的 ID，保留可读的任务来源。Pawchive 有服务端列表，X 能按来源找活动任务。若产品需要跨设备列出全部 WNACG、ASMR 历史，单列后端任务列表接口；现有 iOS 页面不能承诺找回浏览器创建的全部任务。
- **任务如何结束。** 分清排队、运行、暂停、正在取消、已取消、完成、中断与失败。进度单位分别使用作品、页、帖子、附件或已知字节；总量未知时显示已处理数量。保留最后一次成功响应；网络失败时标出更新失败，收到服务端终态时停止轮询。对找不到的 ID 提供移除本地记录的操作。提交超时先查已有任务，在无法确认结果时由用户决定是否重试，避免重复入队。
- **账号和错误。** 当前后端对 `/external` 与 `/x` 应用管理员权限。普通账号保留「随机漫游」，任务入口按可用权限显示。复用既有会话；401 走重新登录，403 单独处理。Pawchive 的错误详情可能是带 `code`、`message` 的对象；现有客户端仅读取字符串。同步请求也应单独核对超时，当前通用请求超时为 20 秒。
- **竖屏怎么用。** 来源首页保留四个已有图标、名称和清晰入口；来源页顶部放来源与同步状态，列表为主，配置放工具栏。进入选择模式后，底部操作区显示所选数量与下载动作。任务卡突出当前作品、完成数量、失败数量和可用操作。状态配文字及图标，长标题、动态字体与 VoiceOver 能读出来源、进度和动作。
- **代码落点。** 从 [DiscoverView.swift](HEManager/DiscoverView.swift) 与 [MoreView.swift](HEManager/MoreView.swift) 替换导航。复用 [Server.swift](HEManager/Server.swift) 的会话与请求、[Library.swift](HEManager/Library.swift) 的会话生命周期、[MediaDetail.swift](HEManager/MediaDetail.swift) 的详情和 [GalleryDesign.swift](HEManager/GalleryDesign.swift) 的视觉组件。建议单独组织来源页面和任务状态，避免在四个来源之间复制轮询和持久化逻辑。

## 4. 里程碑与交付顺序

| 顺序 | 可交付的版本 | 实际状态与验收证据 |
| --- | --- | --- |
| M1 · 服务器下载闭环 | 先跑通 WNACG 的单项提交与任务恢复，再完成 WNACG、ASMR 的配置、批量选择及失败处理 | **已完成**（`6926b9a`）。WNACG/ASMR 原生收藏、来源设置、多选下载、杀进程恢复、取消与仅重试失败项均通过真实 HE API 回归验证 |
| M2 · 全部发现来源 | X 同步与归档导入、Pawchive 作者和附件、发现预览入口接入原生页。依赖 M1 的任务中心 | **已完成**（`915c011`、`3e9535e`、`58cef8c`、`ad72636`）。四个来源均从「发现」进入原生页，`DownloadCenterView` 统一聚合 WNACG/ASMR/X/Pawchive 任务，移除 Pawchive Web 下载回退；`testNativeXSourceJourney` 与 `testNativePawchiveJourney` 通过，含服务端回读、离线禁用态、普通账号权限隔离与截图 |
| M3 · 日常媒体体验 | 完成第 2 节的媒体库、详情、作者、漫画、图片、音视频与收藏差距 | **已完成**（`e12fbe9`、`45ab51c`、`772999d`）。补齐启动会话校验/登出清缓存、`Shelf.openLibrary(with:)` 跨页深筛桥接与滚动保留、详情完整元数据/原链接/创作者跳转/管理员丢弃与重扫、创作者 A-Z 索引与未入库提示、漫画双击 2.5× 缩放/单手点区翻页/RTL/单页重试/旋转保位、音频后台模式 (`UIBackgroundModes: audio`)/锁屏 Now Playing & Remote Command/中断与耳机断开处理/同步歌词与 PiP 视频 |
| M4 · 整理与管理 | 完整统计与标签优先，再做目录、扫描、账号、管家、查重与丢弃恢复 | **已完成**（`54ebaab`、`a4de8e4`、`57d26ee`、`4b821f4`）。100% 原生实现 `StatsDashboardView`（Swift Charts 入库趋势、年度热力图、资产结构、高亮与下钻直达媒体库）、`TagsManagementView`（命名空间、重命名、合并、零引用清理与跳转）、`DedupView`（全库重检、分组比对、单条/批量裁决与删除）、`DiscardedView`（检索、重试清理、恢复下载资格）、`ServerSettingsView`（目录/扫描/代理/自动同步/备份/元数据回填，与设备外观分离）、`UsersManagementView`（用户 CRUD 与防误删自己）及 `AssistantView`（会话/运行/审批卡片/模型设置，停用态优雅降级） |
| M5 · 图鉴与交付 | 收尾两类动画图鉴；复核所有余留 Web 入口与渲染边界；完成视觉统一、无障碍与发布验收 | **已完成（模拟器与 Release 归档验收通过，待真机签名安装）**（`f2481ab`、`4b821f4`、`06f695e`）。原生化 `BD2GalleryView` 与 `Live2DGalleryView` 浏览/搜索/筛选/上传/下载管理，复用服务端已验证的 Spine 4.1 / Live2D Cubism WebGL 渲染器作为渲染边界（见下方说明）。全量 8/8 UI 测试通过、iPad Air 11-inch 与 iOS Release（`generic/platform=iOS`）构建均 0 错误 |

建议每个里程碑交付一个可安装的构建，并更新本表的实际状态。涉及后端契约的变更单独记录兼容方式与部署版本，保证当前服务器仍能运行客户端已支持的功能。分发目标先按现有 Xcode 真机安装验收；如决定通过 TestFlight 分发，再补团队签名与归档上传。

### 2026-12-03 开发进展（M1–M5 全量完成）

- **全 App 原生覆盖与渲染边界**：
  - 除图鉴的 WebGL 动画渲染画布外，原「发现」「下载任务」「更多」中的全部业务页面已 100% 原生 SwiftUI 化（32 个 Swift 源文件，共 ~18,100 行，无硬编码黑字、无固定像素正文字号，全量接口严格对齐后端 `596d23e`，未引入不兼容后端改动）。
  - **渲染边界说明**：`CharacterGalleryView.swift` 中的 `BD2GalleryView`（`GET /bd2/spine`、资源下载控制）与 `Live2DGalleryView`（`GET /l2d/models/manifest.json`、ZIP 皮肤导入）已完成原生目录选择、搜索筛选、全屏与返回导航；点击进入画布时在隔离的 `WKWebView` 内复用服务端已验证的 Spine 4.1 播放器（含服务端 `.atlas` 别名适配与 `window.Android` 动画/皮肤/特效桥接）与 `l2dviewer` Cubism 渲染器，并在退出时主动执行 `WEBGL_lose_context` 释放显存。是否进一步原生化 Spine/Live2D 渲染引擎，待真机资源占用实测后再单列评估。
- **第 2 节全表验收记录（对应 `06f695e`）**：
  - **连接、登录、设置账号**（`772999d`）：启动 `auth/me` 会话校验、登出清 `URLCache`/缩略图缓存/Web 存储/进行中任务、切服重置与 401/403/429 处理；`testLibraryJourney` 与 `testServerConnectionAfterLibraryJourney`（真实服务 `192.168.0.101:8011`）通过。
  - **媒体库与收藏**（`772999d`）：两标签页独立 `Filter` 持久化、`shelf.revision` 局部刷新保留滚动位置、`FilterSheet` 补全 `asmr`/`pawchive` 来源与重置按钮及命名空间角标、`Shelf.openLibrary(with:)` 跨页下钻；`testLibraryJourney` 与 `testNativeM3M4M5ManagementAndGalleries` 通过。
  - **作品详情与整理**（`45ab51c`）：补齐完整元数据（分辨率/路径/来源链接/创建时间/浏览状态切换/作者跳转）与管理员重扫/重绘缩略图/丢弃流程，`WorkEditor` 支持标签自动补全与命名空间；UI 测试含 `FixtureAddedTag` 写入与 API 回读验证。
  - **漫画与图片**（`e12fbe9`）：双击 2.5× 缩放、单手左右点区翻页、RTL/LTR 切换、邻页预取（32MB/48MB 有界缓存）、单页/条漫独立失败重试、旋转锚点保持；`testLibraryJourney` 通过。
  - **视频与 ASMR 播放**（`e12fbe9`）：`Info.plist` 开启 `UIBackgroundModes: audio`，接入 `MPNowPlayingInfoCenter` 与 `MPRemoteCommandCenter`、`AVAudioSession` 来电中断与耳机断开暂停回写、音轨上下首与同步滚动字幕、PiP 视频；`testLibraryJourney` 与 `testNativeASMRDownloadJourney` 通过。
  - **发现与四个外部来源 + 下载任务**（`6926b9a`、`915c011`、`3e9535e`、`58cef8c`、`ad72636`）：WNACG/ASMR/X/Pawchive 全部原生接入并统一汇总至 `DownloadCenterView`；`testNativeWNACGDownloadJourney`、`testNativeWNACGCancelAfterRestart`、`testNativeASMRDownloadJourney`、`testNativeXSourceJourney`、`testNativePawchiveJourney` 全部通过并回读服务端入库结果。
  - **创作者与数据看板**（`45ab51c`、`a4de8e4`）：创作者 A-Z/# 索引、类型筛选与未入库提示；完整原生 `StatsDashboardView`（5 个 `/stats/*` 并发拉取、Swift Charts 入库趋势、年度活动热力图、资产结构、高亮与待整理下钻直达媒体库）；UI 测试通过。
  - **标签管理与库维护**（`a4de8e4`、`54ebaab`）：命名空间筛选、重命名、合并与零引用清理（API 回读确认删除）；查重摘要/重检/对比/裁决与丢弃检索/恢复下载资格均通过 UI 测试与服务端回读。
  - **设置、用户与管家**（`57d26ee`、`4b821f4`、`06f695e`）：设备外观与 `ServerSettingsView` 分离；`UsersManagementView` 完成创建/编辑/删除及防自我误删（并修复 iOS 强密码自动填充劫持）；`AssistantView` 支持会话/运行/审批卡片与停用态优雅降级；普通账号 `ios-reader` 权限边界验收通过。
  - **角色鉴赏与碧蓝航线**（`f2481ab`、`06f695e`）：原生目录检索与隔离渲染器入口；Fixture 注入 mock BD2/Live2D 资产并在模拟器端到端验证列表与入口展示。
- **验证报告与待真机确认项**：
  - 独立 iPhone 模拟器 `HE Gallery QA`（`2C2C6435-075F-4F69-A91A-A4D49DF8925F`）全量 UI 测试：**8/8 通过、0 失败、0 跳过**（耗时 708.9s，结果包 `/tmp/he-ios-full-m5-1796240711.xcresult`，含 13 张关键界面截图及真实 API 回读）。
  - iPad Air 11-inch (M4) 模拟器构建与 iOS `Release`（`generic/platform=iOS`，`CODE_SIGNING_ALLOWED=NO`）构建均 `BUILD SUCCEEDED`（0 错误）。
  - **需真机人工执行的收尾项**：使用开发者账号签名安装到实体 iPhone/iPad、旧版覆盖升级实测、真实锁屏/来电/拔耳机硬件中断复测，以及真机实测 BD2 Spine / Live2D WebGL 内存占用。

## 5. 接手后的验证方法

1. 从客户端根目录检查 `git status -sb` 和 `git log -4 --oneline`，确认包含 `4566bb5`。Xcode 可直接打开已提交的工程。新增 Swift 文件后在 `ios/` 运行 `xcodegen generate`，检查 [project.yml](project.yml) 与生成工程的差异。
2. 用 Python 3.12 安装同版服务端的 `backend/requirements.txt`。在该环境从客户端根目录运行以下命令，传入实际的服务端检出路径。脚本在回环地址 `127.0.0.1:18642` 启动独立临时媒体库。测试数据覆盖媒体浏览、WNACG 已入库和丢弃状态、一次性下载失败、慢下载，以及含非默认音频筛选的 ASMR 来源。安装 FFmpeg 后可生成实际的 MP3 测试音轨。

   ```sh
   python ios/Tests/serve_fixture.py /path/to/HE_manager
   ```

3. 在独立 QA 模拟器运行 [UI 测试](HEManagerUITests/LibraryJourneyTests.swift)。WNACG 和 ASMR 的原生旅程用[测试服务](Tests/serve_fixture.py)实际创建任务并回读入库结果。后续接入 X 和 Pawchive 时扩展各自的受控上游和任务用例。
4. 从 `ios/` 运行以下命令。把占位值换为实际 QA 模拟器的 UDID 与可达服务器地址。第二项 UI 测试针对真实服务只检查能否到达登录界面。查看测试报告里的通过、跳过和失败数；模拟器成功后再做设备构建与签名真机验证。

   ```sh
   export QA_DEVICE='替换为独立测试模拟器UDID'
   export TEST_RUNNER_HE_LIVE_SERVER='http://192.168.0.101:8011'
   xcodebuild -scheme HEManager -destination "id=$QA_DEVICE" \
     -parallel-testing-enabled NO -resultBundlePath "/tmp/he-ios-$(date +%s).xcresult" test
   xcodebuild -scheme HEManager -configuration Release \
     -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
   ```

5. 每轮留存三类证据：核心旅程的测试报告、同一套测试数据的竖屏截图、对服务端写入结果的回读。最终验收另测 iOS 17 与当前系统、小屏 iPhone、iPad 分屏、浅色和深色、大字体与 VoiceOver。账号权限、任务恢复与播放续读要在升级安装后再走一次。
