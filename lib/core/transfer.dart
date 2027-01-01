// SPDX-License-Identifier: GPL-3.0-only
// Resume logic adapted from PiliPlus DownloadManager. Hardened range validation.
import 'dart:io';
import 'dart:convert';

import 'package:dio/dio.dart';

import 'bili_api.dart';

class Transfer {
  final Dio dio;
  final bool Function(Uri) allowed;
  Transfer(this.dio, {this.allowed = trustedMedia});
  Future<void> fetch(
    Uri uri,
    File target,
    CancelToken token,
    void Function(double?) progress, {
    required String assetKey,
  }) async {
    if (!allowed(uri)) throw const ApiFailure('不受支持的资源地址');
    if (await target.exists()) {
      if (await target.length() > 0) {
        progress(1);
        return;
      }
    }
    await target.parent.create(recursive: true);
    final part = File('${target.path}.part'),
        state = File('${target.path}.resume.json');
    var offset = await part.exists() ? await part.length() : 0;
    String? validator;
    if (offset > 0 && await state.exists()) {
      try {
        final j = jsonDecode(await state.readAsString());
        if (j['key'] == assetKey) validator = j['etag'] as String?;
      } catch (_) {}
    }
    if (validator == null || validator.startsWith('W/')) offset = 0;
    final r = await dio.getUri<ResponseBody>(
      uri,
      options: Options(
        responseType: ResponseType.stream,
        followRedirects: false,
        headers: {
          if (offset > 0) 'Range': 'bytes=$offset-',
          if (offset > 0) 'If-Range': validator,
        },
        validateStatus: (s) => s == 200 || s == 206,
      ),
      cancelToken: token,
    );
    final body = r.data!;
    final ct = r.headers.value('content-type') ?? '';
    if (ct.contains('text/html') || ct.contains('application/json'))
      throw const ApiFailure('服务器未返回媒体文件');
    final size = int.tryParse(r.headers.value('content-length') ?? '');
    final etag = r.headers.value('etag');
    int? total;
    if (r.statusCode == 206) {
      final m = RegExp(
        r'^bytes (\d+)-(\d+)/(\d+)$',
      ).firstMatch(r.headers.value('content-range') ?? '');
      if (m == null ||
          int.parse(m[1]!) != offset ||
          int.parse(m[2]!) < offset ||
          int.parse(m[2]!) >= int.parse(m[3]!) ||
          (offset > 0 && etag != null && etag != validator)) {
        await part.delete().catchError((_) => part);
        await state.delete().catchError((_) => state);
        throw const ApiFailure('续传校验失败，请重试');
      }
      total = int.parse(m[3]!);
      if (int.parse(m[2]!) != total - 1) throw const ApiFailure('服务器返回不完整的范围');
    } else {
      offset = 0;
      total = size;
    }
    await state.writeAsString(
      jsonEncode({'key': assetKey, 'etag': etag}),
      flush: true,
    );
    final sink = await part.open(
      mode: offset == 0 ? FileMode.write : FileMode.append,
    );
    var received = offset;
    try {
      await for (final chunk in body.stream) {
        if (token.isCancelled) throw const ApiFailure('已暂停');
        await sink.writeFrom(chunk);
        received += chunk.length;
        if (total != null && received > total)
          throw const ApiFailure('文件长度超出预期');
        progress(total != null && total > 0 ? received / total : null);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    if (received == 0 || total != null && received != total)
      throw const ApiFailure('文件未完整接收');
    if (token.isCancelled) throw const ApiFailure('已暂停');
    await part.rename(target.path);
    if (await state.exists()) await state.delete();
    progress(1);
  }
}
