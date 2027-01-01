# DanmaSnag

**一条链接，把视频资料收好。**

面向 Windows 与 Android 的本地视频资料归档工具。解析 B 站视频信息，自选分P、画质和需要保存的附件。扫码登录后按本人账号实际权限获取高清资源。

- MP4（H.264、HEVC、AV1 / AAC，音视频无损封装）及独立 M4A 音轨
- 弹幕 XML、ASS、分段 PB
- 字幕 JSON、SRT、VTT，封面及元数据
- 下载队列、暂停、恢复、重试与文件导出
- 本地任务记录与 Material 3 动态配色，手机导航栏、桌面导航轨
- 下载偏好（编码、画质、音质、默认附件）、前台剪贴板监听、自动解析及确认后自动下载
- 当前分P/选中分P/全部分P预解析；成功队列完成后可关闭程序，Windows 可选关机（15 秒可取消）
- 默认下载目录、字段化文件名与日期/序号格式、实时路径预览、自动导出
- 传统分段流处理；FLV 可保留原始文件或转换为 MP4（优先无损封装）

## 开始使用

从 Releases 下载 Windows 压缩包或 Android APK。Windows 解压后双击 `danmasnag.exe`；Android 10 及以上安装 APK。APK 使用测试签名，仅供新装。解析视频链接、选择分P与附件，再在下载页导出文件。Android 导出至系统“下载/DanmaSnag”，Windows 自选目录。

仅保存您有权下载的内容。程序不会解除 DRM、付费或下载限制；可选画质以服务合法返回的资源为准。当前支持常规 UGC 视频、B 站官方扫码登录和本人 Cookie 导入；未集成番剧、直播或批量收藏夹抓取。登录凭证保存在操作系统安全存储（Android Keystore 加密原子记录），仅发送到 B 站官方接口，不写入任务/设置/日志，退出时清除。转换失败会保留原始分段供导出，不重新编码受限内容。

## 开发

Flutter 3.50.4 + Dart。首先运行 `python tool/scaffold.py` 生成平台 runner（需 Flutter 在 PATH 中），执行 `flutter pub get`、`flutter analyze`、`flutter test`、`flutter run`。Windows 本地封装需要 FFmpeg（PATH 或与 exe 同级）；Android 使用系统 MediaMuxer 优先、独立进程 FFmpegKit minimal（LGPL-3.0）；Android 系统 MediaStore 处理公开目录导出。CI 构建 Windows、Android。请勿提交真实用户 Cookie 或媒体内容。

## 致谢

基于 [PiliPlus](https://github.com/bggRGjQaUbCoE/PiliPlus) 的核心实现改编，感谢上游贡献者。详见 [NOTICE](NOTICE.md)。GPL-3.0-only。
