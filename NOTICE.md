# 上游与许可证

DanmaSnag 的请求签名、视频资源模型、字幕转换、弹幕分段与断点续传逻辑参考及改编自 [PiliPlus](https://github.com/bggRGjQaUbCoE/PiliPlus)，基线提交 b730398380aaa00cd7672fd7fb5f45929a8449bb。PiliPlus 采用 GPL-3.0，致谢 PiliPlus 及其上游 PiliPalaX、pilipala 贡献者。
相关源文件：lib/http/video.dart、lib/http/download.dart、lib/utils/wbi_sign.dart、lib/utils/id_utils.dart、lib/models/video/play/url.dart、lib/utils/subtitle_utils.dart、lib/utils/danmaku_utils.dart、lib/services/download/download_manager.dart。

本项目 GPL-3.0-only。新实现包括独立的任务记录、附件导出、Android MediaMuxer、Windows FFmpeg 封装适配和 Flutter UI。使用的第三方 Flutter/Dart 依赖各遵循其许可证。Windows 发行包如随附 FFmpeg，原二进制许可证及对应源码获取方式随包提供。

Android 的 FFmpegKit minimal 2.1.0 / FFmpeg 7.1.1（LGPL-3.0）：对应源码及构建说明见 https://github.com/sk3llo/ffmpeg_kit_flutter 和 https://ffmpeg.org/releases/ 。未引入 GPL 编码器；仅用于本地资源重新封装。动态配色使用 Flutter dynamic_color。

帐号登录借鉴 PiliPlus lib/pages/login/controller.dart 中 Cookie 验证流程及 lib/http/login.dart 登录/登出实现。使用 B 站 Web Passport 扫码端点及 Flutter Secure Storage、qr_flutter，未使用其他客户端的私有 app key。

v0.3.3 Android 直接使用 FFmpegKit minimal AAR com.antonkarpenko:ffmpeg-kit-min:1.0.3 (LGPL-3.0)，封装进程独立；账号本机存储使用 Android Keystore。选轨重新对齐 PiliPlus VideoUtils、VideoQuality、BaseItem.playUrls 的质量 ID / 备用资源规则。
