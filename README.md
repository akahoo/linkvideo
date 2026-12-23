# <img src="DouCun/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" width="48" alt=""> DouCun

复制抖音分享链接，回到 DouCun，即可下载视频、图片和图集。分享、剪贴板和手动下载的新视频默认存入手机相册，已下载过的视频不会重复写入。在「设置 → 保存设置」关闭「下载视频自动存入手机相册」后，新视频只保留在 App 的「最近保存」中。点「分享」选取文件，保存到相册或发到微信。

## iOS 3.8.5（Build 57）

[下载 IPA](releases/v3.8.5-build57/DouCun-v57-unsigned.ipa?raw=true) · [安装说明](INSTALL-IPHONE.md) · [源码与校验值](releases/v3.8.5-build57)

适用于 iOS / iPadOS 16 及以上，安装前需自行签名。

- **主要功能**　自动识别链接、排队下载、保存实况照片，在锁屏或灵动岛查看进度。
- **本版改进**　新增默认开启的「下载视频自动存入手机相册」开关。首页按钮改为「下载视频」，移除下方说明。
- **近期修复（3.8.1）**　视频跳转被拒时尝试同一作品的备用播放线路。图集动态检测未完成时自动补查，保留已取得的静态照片。

## 安卓 1.8.4（Build 20）

[下载 APK](releases/android-v20/DouCun-Android-v20.apk?raw=true) · [安装说明](Android/README.md) · [校验值](releases/android-v20/SHA256SUMS.txt)

适用于 Android 10 及以上，可直接安装或覆盖升级。

- **主要功能**　自动识别链接、暂停和继续下载、保存动态照片和 GIF，在通知栏查看进度。
- **本版改进**　新增默认开启的「下载视频自动存入手机相册」开关。首页按钮改为「下载视频」，移除下方说明。
- **近期修复（1.8.1）**　视频跳转被拒时尝试同一作品的备用播放线路。网页解析失败时，在前台自动补查原作品。
