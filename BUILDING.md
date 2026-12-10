# 构建和验证DouCun 1.5.3

本次环境：macOS 上的 Xcode 16.2（16C5032a）、iOS 18.2 SDK、Python 3 和 Node.js。Swift Package 无第三方依赖。

## 图标尺寸

AppIcon 使用提供的白底紫色 DC 图片，保留完整方形画布。已生成 18 个 iPhone / iPad / 营销图标槽位，共 13 种像素尺寸（20 至 1024）。macOS 上可用以下命令重新生成：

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

- `DouCun-v11-unsigned.ipa`
- `DouCun-iOS-source-v11.zip`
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

纯源码包不附带私有捕获。默认 Swift 135 项中 6 项因缺少可选文件 skip，其他 129 项运行；Node 默认运行 61 和 44 项。指定原始私有样本时，Swift 可运行全部 135 项；`.validation` 中存在对应历史捕获时，Node 运行 62 和 47 项。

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

脚本只使用名为 `DouCun QA build 11` 的独立测试模拟器，构建单独带读取权限声明的 Debug 应用，并先授权测试相册读写与添加权限；正式源码的 Info.plist 保持只添加照片。

测试先通过公开 Photos API 确认 photoLive 与 photo/pairedVideo，再检查 10 个保存、重复、降级、升级、取消及权限场景；数据库只读计数限于这个测试模拟器。样本和报告留在本地 `.validation`，不会进入正式 IPA 或源码 ZIP。

该测试使用明确的本地素材，不能作为抖音某条链接动态获取成功的证据。1.5.2 曾在独立模拟器中运行界面预览；相册事务与实况验收的范围以 VALIDATION.md 为准。
