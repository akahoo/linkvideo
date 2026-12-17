# 构建和验证 DouCun 3.5.2

本次环境：macOS 上的 Xcode 16.2（16C5032a）、iOS 18.2 SDK、Python 3 和 Node.js。Swift Package 无第三方依赖。

## 图标尺寸

AppIcon 使用原版黑底白色 DC图标，保留完整方形画布。已生成 18 个 iPhone / iPad / 营销图标槽位，共 13 种像素尺寸（20 至 1024）。macOS 上可用以下命令重新生成：

```sh
python3 scripts/generate-icon.py
# 更换为另一张不透明方形 PNG：
python3 scripts/generate-icon.py --source /absolute/path/logo.png
```

脚本使用系统 sips 等比缩放，不裁剪画布，不预加系统圆角。

## 正式 IPA 和源码包

正常可用的 Xcode / CoreSimulator 环境：

```sh
python3 scripts/build-release.py
```

在受限的构建环境中，actool 可能无法连接 CoreSimulator 服务。项目只有 AppIcon 使用 Asset Catalog，因此可以将同一张源码图标按 iPhone/iPad 所需尺寸导出为 PNG，以 CFBundleIcons 声明；仍由 Xcode 编译、链接和验证全部 Release arm64 应用代码：

```sh
python3 scripts/build-release.py --bundle-icons
```

此模式只修改构建输出，不改 Xcode 工程。它针对当前个人侧载交付，不代表已经过 App Store 上传校验。iPhone 上的图标展示和安装仍待用户验收。

使用的官方机制见 Apple 的 [CFBundleIconFiles](https://developer.apple.com/documentation/bundleresources/information-property-list/cfbundleicons/cfbundleprimaryicon/cfbundleiconfiles) 和 [EXCLUDED_SOURCE_FILE_NAMES 构建设置](https://developer.apple.com/documentation/xcode/build-settings-reference)。

脚本验证版本、arm64 架构、iOS 平台、最低系统、JS 资源、添加及分享读取权限说明、图标声明、二进制测试入口移除及 ZIP 完整性；成功后在 dist 输出：

- `DouCun-v46-unsigned.ipa`
- `DouCun-iOS-source-v46.zip`
- `BUILD-INFO.json`
- `SHA256SUMS.txt`

仅重新整理文档、应用源码与已验证输出都未改变时，可跳过重编译：

```sh
python3 scripts/build-release.py --bundle-icons --skip-build
```

脚本会核对之前保存的源码指纹和二进制校验信息。IPA 不含个人签名，需沿用原签名工具覆盖安装。

## 发布前回归

`python3 scripts/test-regression.py` 离线运行 Swift 核心测试、网页解析与媒体捕获测试、项目配置检查和原生下载器测试。单独执行 `swift test --disable-sandbox -j 2` 即可验证核心逻辑。六个网页回归用例默认使用测试代码生成的脱敏结构，保留图集顺序、混合视频位置、候选地址数量和错误信息类型。无需网络或私有文件。

本机可在 `.validation/regression/files.json` 保存以下七个键到私有文件绝对路径的映射。回归脚本会额外运行原始样本回放。相同名称的环境变量可覆盖映射。显式配置的文件缺失时，检查会失败。

- `DOUCUN_SAMPLE_HTML`、`DOUCUN_GALLERY_HTML`、`DOUCUN_VIDEO_HTML` 对应不可用网页、图集错误页和视频错误页。
- `DOUCUN_WEBKIT_GALLERY_JSON`、`DOUCUN_WEBKIT_VIDEO_JSON` 对应含 html、url 的 WebKit 页面记录。
- `DOUCUN_LIVEPHOTO_NETWORK_JSON`、`DOUCUN_SANTABARBARA_NETWORK_JSON` 对应包含 slidesinfo 的 19 图和 12 项混排响应。

`scripts/build-release.py` 在编译或复用已有构建前执行 `test-regression.py --release`。离线失败、Swift 测试跳过或六项指定用例缺失会阻止打包。在有完整本机配置时，脚本还会请求上述两个 WebKit 样本的公开页面，使用当前 HTML 重验。只请求限定的图集和视频页面，不跟随重定向，不携带登录信息。网页检查异常会单独告警，不影响离线打包。运行 `python3 scripts/test-regression.py --live` 可要求两页均通过，未能确认时返回 2。网页校验不涵盖执行网页 JavaScript、下载媒体或写入相册。原始样本和本机配置不进入发行包。

## 独立模拟器相册验收

以下两组旧版模拟器脚本按下载后自动写入相册设计，相关相册数量断言不适用于 Build 46。

只验证 Debug 模拟器版能否编译，无需启动模拟器：

```sh
python3 scripts/run-simulator-qa.py --build-only
```

在 CoreSimulator 可用的本机环境，提供自己准备的真实测试图片和短片：

```sh
python3 scripts/run-simulator-qa.py --photo /absolute/path/test.jpg --video /absolute/path/test.mov
```

脚本只使用名为 `DouCun QA build 37` 的独立测试模拟器，构建单独带读取权限声明的 Debug 应用，并先授权测试相册读写与添加权限；正式版下载到 App 无需相册权限，在手动导出时请求读写权限，检查相册是否已有导出的作品，预览或分享旧记录时可能请求相册读取权限。

测试先通过公开 Photos API 确认 photoLive 与 photo/pairedVideo，再检查 10 个保存、重复、降级、升级、取消及权限场景；数据库只读计数限于这个测试模拟器。样本和报告留在本地 `.validation`，不会进入正式 IPA 或源码 ZIP。

该测试使用明确的本地素材，不能作为抖音某条链接动态获取成功的证据。1.5.2 曾在独立模拟器中运行界面预览；相册事务与实况验收的范围以 VALIDATION.md 为准。

## 后台保存与恢复验收

```sh
python3 scripts/run-background-qa.py --photo /absolute/path/test.jpg --video /absolute/path/test.mov
```

脚本只操作自己创建的 DouCun Background QA 模拟器，使用本地素材和 Debug 测试入口，验证图片/视频切到其他 App 后完成、后台超时恢复、再次保存中的续存、进程重启恢复，以及主动取消后不会自动恢复。实际切换前后台，超时回调用受控注入以便重复验证；相册新增数量只读测试专用模拟器数据库核对，不申请额外的照片读取权限。正式版不包含这些测试入口。

保存操作开始前调用 UIKit beginBackgroundTask，结束或系统到期时及时释放；到期后保留未完成项目编号，回到前台继续。此机制不会赋予无限后台运行时间，也没有添加无关的音频、定位或后台模式。解析仍需网页可用；进程重启后重新解析原作品以获取新媒体地址，不持久化媒体直链或 Cookie。

Apple 机制：[后台执行时间](https://developer.apple.com/documentation/uikit/extending-your-app-s-background-execution-time)。

## 视频版本选择

SSR 与网页检测优先读取 play_addr / play_url，download_addr / download_url 和 DOM 播放器作为后备。实际下载统一经过 VideoDownloadPolicy：优先页面给出的普通地址；遇到已确认的 aweme.snssdk.com/aweme/v1/playwm 接口时，以相同 host、video_id、原始查询字节及清晰度尝试 /aweme/v1/play。只改变这个限定路径，不改写签名 CDN URL，不使用第三方解析服务器。

已知 playwm 接口不参与失败后的下载回退。普通播放下载仍须通过 HTTP、容器及 AVFoundation 视频轨验证，成功后才存入 App。源视频中原本嵌入的文字、标识不做图像处理。旧版记录可重新下载到 App。

## 分发节点跳转与静态图片

MediaRedirectPolicy 仅在已验证媒体响应的跳转中接受观察到的 vegslb.com / bdcgslb.com 子域。每一跳分别验证可信媒体域名或有效的分发包装地址；包装的原 CDN host 必须受支持，real_host 若存在则须与包装的 host 相符。可信响应可以更新签名、资源路径和编码，不能用不透明签名字段的逐字相等来判断是否允许跳转。请求使用服务端返回的完整 URL，不重写签名。全链路 HTTPS，最多 8 次跳转，继续校验媒体类型、大小、文件头和实际视频轨；这两个域不加入初始媒体地址白名单。

单图和图集均不提取配乐。单张普通图片使用原有 v1:image 身份保存；旧 v3 保存记录仍可读取，未完成 v3 任务迁移为同一作品的静态图片任务。

## 构建服务不可用时的后备方式

```sh
python3 scripts/build-release.py --direct-swiftc --bundle-icons --output-dir dist/v3.5.2-build46
```

直接使用同一 Xcode 的 Swift 编译器和 iOS 18.2 SDK，校对并编译工程中的主应用全部 23 个 Swift 源文件，并以 -application-extension 编译实时活动和分享扩展的 3 个源文件，显式设置 iOS 16 部署目标与 18.2 链接 SDK 版本。随后执行与常规构建相同的 arm64、版本、权限、资源、图标和调试入口检查。该方式用于本轮构建服务不可用的环境，不替代手机运行验收。仅修改说明后重打包时，在命令中添加 --skip-build。

## 原生下载器的受控跳转验收

```sh
python3 scripts/test-download-manager.py
python3 scripts/test-animated-webp.py
# 也可提供本地视频，检查下载文件的字节完整保留：
python3 scripts/test-download-manager.py --video /absolute/path/test.mp4
```

该脚本将实际 DownloadManager、Core 和独立验收程序编译为 macOS 可执行文件。为每次下载注入仅用于测试的 URLProtocol，受控验证重签名和路径迁移、URL 与文件字节保留、授权头移除、未知目标 / HTTP 降级 / 跳转循环拒绝，以及拒绝后重新下载。所有响应均为本地测试数据，不访问网站，不提交 Photos，不关闭 TLS 校验。默认使用合成的容器头，只验证下载器；不把它算作完整视频解码。

## 分享扩展与系统后台处理

工程包含 DouCun 和 DouCunShare 两个 target，主 target 依赖并嵌入分享扩展。direct-swiftc 后备会同时生成 PlugIns/DouCunShare.appex，并验证两个二进制的 arm64、iOS 16、SDK 18.2 与一致版本号。源码包包含 ShareExtension 和双方 App Group entitlement 模板；不包含个人签名或描述文件。

在 Xcode 的 Signing & Capabilities 为两个 target 选择自己的团队并配置同一有效 App Group。Info.plist 的 DouCunAppGroupIdentifier 必须与双方 entitlement 一致。未取得共享组权限时使用扩展的复制入口，不宣称单作品分享已经可用。

后台采用 BGProcessingTaskRequest，requiresNetworkConnectivity=true，不强制外接电源；注册和 Info.plist 的许可标识均为 com.personal.LinkVideo.process。此方式保留现有下载逐跳校验。URLSession.background 会自动跟随重定向，因此本版未将现有受控下载器直接替换为不经过逐跳检查的后台会话。系统决定后台任务何时启动、何时到期；不承诺无限后台运行或字节断点续传。

## 发布

默认仅在本地打包。维护者工作区启用自动发布后，打包验证通过的新构建会提交到 akahoo/linkvideo 的 main，分发目录为 releases/v版本-build构建号。使用 --local-only 可仅本地构建。发布不使用强制推送。若远端变更或网络不可用，保留本机产物与待发布清单，不将失败标记为成功。

## 实时活动扩展的本地隔离测试

当系统在加载实时活动扩展时崩溃，可在仓库根目录执行以下命令构建本地兼容包。

```sh
python3 scripts/build-release.py --direct-swiftc --bundle-icons --local-only --compat
```

构建产物位于 `dist/compat`，构建号增加 `.1` 后缀。编译条件 `DOUCUN_COMPAT` 排除实时活动调用和进度设置，包内保留分享扩展、下载完成通知和后台下载。该模式会重新编译并检查包内容，不更新发布清单、桌面文件或远程仓库。常规构建仍包含实时活动。

测试时使用相同的签名账号和应用标识，记录安装时间。核实已安装的构建号，在设置页检查进度开关，打开首页并验证一次下载与完成通知。只比较安装之后新生成的扩展崩溃报告。兼容版无法验证锁屏或灵动岛实时活动本身。
