# 构建和验证DouCun 1.7.1

本次环境：macOS 上的 Xcode 16.2（16C5032a）、iOS 18.2 SDK、Python 3 和 Node.js。Swift Package 无第三方依赖。

## 图标尺寸

AppIcon 使用提供的黑底白色 DC 图片，保留完整方形画布。已生成 18 个 iPhone / iPad / 营销图标槽位，共 13 种像素尺寸（20 至 1024）。macOS 上可用以下命令重新生成：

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

脚本验证版本、arm64 架构、iOS 平台、最低系统、JS 资源、添加照片权限、图标声明、二进制测试入口移除及 ZIP 完整性；成功后在 dist 输出：

- `DouCun-v14-unsigned.ipa`
- `DouCun-iOS-source-v14.zip`
- `BUILD-INFO.json`
- `SHA256SUMS.txt`

仅重新整理文档、应用源码与已验证输出都未改变时，可跳过重编译：

```sh
python3 scripts/build-release.py --bundle-icons --skip-build
```

脚本会核对之前保存的源码指纹和二进制校验信息。IPA 不含个人签名，需沿用原签名工具覆盖安装。

## 离线回归

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --disable-sandbox -j 2
node scripts/test-video-probe.cjs
node scripts/test-media-capture.cjs
python3 scripts/validate-config.py
```

纯源码包不附带私有捕获。默认 Swift 158 项中 6 项因缺少可选文件 skip，其他 152 项运行；Node 默认运行 71 和 47 项。指定原始私有样本时，Swift 可运行全部 158 项；`.validation` 中存在对应历史捕获时，Node 运行 72 和 50 项。

Swift 可选环境变量：`DOUCUN_SAMPLE_HTML`、`DOUCUN_LIVEPHOTO_NETWORK_JSON`、`DOUCUN_SANTABARBARA_NETWORK_JSON`、`DOUCUN_WEBKIT_GALLERY_JSON`、`DOUCUN_WEBKIT_VIDEO_JSON`、`DOUCUN_GALLERY_HTML`、`DOUCUN_VIDEO_HTML`。这些样本只用于离线解析回归，不能证明当前网站或相册已重新验收。

## 独立模拟器相册验收

只验证 Debug 模拟器版能否编译，无需启动模拟器：

```sh
python3 scripts/run-simulator-qa.py --build-only
```

在 CoreSimulator 可用的本机环境，提供自己准备的真实测试图片和短片：

```sh
python3 scripts/run-simulator-qa.py --photo /absolute/path/test.jpg --video /absolute/path/test.mov
```

脚本只使用名为 `DouCun QA build 14` 的独立测试模拟器，构建单独带读取权限声明的 Debug 应用，并先授权测试相册读写与添加权限；正式源码的 Info.plist 保持只添加照片。

测试先通过公开 Photos API 确认 photoLive 与 photo/pairedVideo，再检查 10 个保存、重复、降级、升级、取消及权限场景；数据库只读计数限于这个测试模拟器。样本和报告留在本地 `.validation`，不会进入正式 IPA 或源码 ZIP。

该测试使用明确的本地素材，不能作为抖音某条链接动态获取成功的证据。1.5.2 曾在独立模拟器中运行界面预览；相册事务与实况验收的范围以 VALIDATION.md 为准。

## 后台保存与恢复验收

```sh
python3 scripts/run-background-qa.py --photo /absolute/path/test.jpg --video /absolute/path/test.mov
```

脚本只操作自己创建的 DouCun Background QA 模拟器，使用本地素材和 Debug 测试入口，验证图片/视频切到其他 App 后完成、后台超时恢复、再次保存中的续存、进程重启恢复，以及主动取消后不会自动恢复。实际切换前后台，超时回调用受控注入以便重复验证；相册新增数量只读测试专用模拟器数据库核对，不申请额外的照片读取权限。正式版不包含这些测试入口。

保存操作开始前调用 UIKit beginBackgroundTask，结束或系统到期时及时释放；到期后保留未完成项目编号，回到前台继续。此机制不会赋予无限后台运行时间，也没有添加无关的音频、定位或后台模式。解析仍需网页可用；进程重启后重新解析原作品以获取新媒体地址，不持久化媒体直链或 Cookie。

Apple 机制：[后台执行时间](https://developer.apple.com/documentation/uikit/extending-your-app-s-background-execution-time)。

## 单图配乐相册验收

```sh
python3 scripts/run-image-audio-qa.py --photo /absolute/path/test.jpg
```

脚本使用自己创建的 DouCun Image Audio QA 模拟器、本地图片和生成的 7 秒 PCM 测试音。合成检查从音轨第 1 秒起取 2.5 秒，验证 MP4 视频 / 音轨、实际解码后的非零声音、相册资产类型与数量，以及失败提示、仅存原图、静态升级、去重、多图、后台完成、到期和重启恢复。相册计数只读测试模拟器数据库，正式版不增加相册读取权限。

合成使用 AVAssetWriter 生成完整画布的 H.264 静态画面，再以 AVMutableComposition 和 AVAssetExportSession 合成音轨为 MP4。最长输出 10 分钟，单个音轨文件最大 80 MB；画面长边 1920、短边 1080 内，保持比例，偶数尺寸适配编码。音轨按页面明确提供的秒数片段处理，否则使用实际下载音轨的完整时长；不猜测不明确的毫秒 / 秒字段，不声称能恢复未公开的旁白。

## 视频版本选择

SSR 与网页检测优先读取 play_addr / play_url，download_addr / download_url 和 DOM 播放器作为后备。实际下载统一经过 VideoDownloadPolicy：优先页面给出的普通地址；遇到已确认的 aweme.snssdk.com/aweme/v1/playwm 接口时，以相同 host、video_id、原始查询字节及清晰度尝试 /aweme/v1/play。只改变这个限定路径，不改写签名 CDN URL，不使用第三方解析服务器。

已知 playwm 接口不参与失败后的下载回退。普通播放下载仍须通过 HTTP、容器及 AVFoundation 视频轨验证，成功后才写入相册。源视频中原本嵌入的文字、标识不做图像处理。旧视频保存记录仍有效，用户可通过原有“再次保存到相册？”确认（按钮为“再保存一份”）补存新的版本。
