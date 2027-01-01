# DanmaSnag

**一条链接，把视频资料收好。**

面向 Windows 与 Android 的本地视频资料归档工具。解析 B 站视频信息，自选分P、画质和需要保存的附件。

- MP4（H.264 / AAC，音视频无损封装）及独立 M4A 音轨
- 弹幕 XML、ASS、分段 PB
- 字幕 JSON、SRT、VTT，封面及元数据
- 下载队列、暂停、恢复、重试与文件导出
- 本地任务记录，移动端与桌面自适应界面

## 开始使用

从 Releases 下载 Windows 压缩包或 Android APK。Windows 解压后双击 `danmasnag.exe`；Android 10 及以上安装 APK。APK 使用测试签名，仅供新装。解析视频链接、选择分P与附件，再在下载页导出文件。Android 导出至系统“下载/DanmaSnag”，Windows 自选目录。

仅保存您有权下载的内容。程序不会解除 DRM、付费或下载限制；可选画质以服务合法返回的资源为准。当前支持常规 UGC 视频，未集成登录、番剧、直播或批量收藏夹抓取。不支持多分段旧式流合并；此类流将提示不可用。

## 开发

Flutter 3.50.4 + Dart。首先运行 `python tool/scaffold.py` 生成平台 runner（需 Flutter 在 PATH 中），执行 `flutter pub get`、`flutter analyze`、`flutter test`、`flutter run`。Windows 本地封装需要 FFmpeg（PATH 或与 exe 同级）；Android 使用系统 MediaMuxer。CI 构建 Windows、Android。请勿提交真实用户 Cookie 或媒体内容。

## 致谢

基于 [PiliPlus](https://github.com/bggRGjQaUbCoE/PiliPlus) 的核心实现改编，感谢上游贡献者。详见 [NOTICE](NOTICE.md)。GPL-3.0-only。
