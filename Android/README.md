# DouCun Android

Android 10 及以上。Java 17、Android SDK 35、Gradle 8.11.1。在仓库根目录运行 `gradle -p Android testDebugUnitTest assembleDebug` 生成开发包。正式构建用 `assembleRelease`，需要沿用首次发布的签名密钥，并用 apksigner 校验。请勿提交签名文件。

从抖音复制单条公开作品链接，粘贴保存，或在分享菜单选择 DouCun。解析阶段保持前台。图片和视频分别保存到 Pictures/DouCun、Movies/DouCun。动态照片的独立视频另存，网页没有提供的动态片段无法恢复。长按预览，点击封面选中整组。微信接收多项失败时，可选逐个分享并在返回后确认下一项。

真机验收建议覆盖 OriginOS、HyperOS 和 ColorOS。检查通知授权、锁屏下载、混排图集顺序、重复和部分失败重试、主题切换、单项及多项分享。清空最近记录后应保留相册文件。
