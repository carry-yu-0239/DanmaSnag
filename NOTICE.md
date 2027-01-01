# 上游与许可证

DanmaSnag 的请求签名、视频资源模型、字幕转换、弹幕分段与断点续传逻辑参考及改编自 [PiliPlus](https://github.com/bggRGjQaUbCoE/PiliPlus)，基线提交 b730398380aaa00cd7672fd7fb5f45929a8449bb。PiliPlus 采用 GPL-3.0，致谢 PiliPlus 及其上游 PiliPalaX、pilipala 贡献者。
相关源文件：lib/http/video.dart、lib/http/download.dart、lib/utils/wbi_sign.dart、lib/utils/id_utils.dart、lib/models/video/play/url.dart、lib/utils/subtitle_utils.dart、lib/utils/danmaku_utils.dart、lib/services/download/download_manager.dart。

本项目 GPL-3.0-only。新实现包括独立的任务记录、附件导出、Android MediaMuxer、Windows FFmpeg 封装适配和 Flutter UI。使用的第三方 Flutter/Dart 依赖各遵循其许可证。Windows 发行包如随附 FFmpeg，原二进制许可证及对应源码获取方式随包提供。
