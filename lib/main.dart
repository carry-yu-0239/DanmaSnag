// SPDX-License-Identifier: GPL-3.0-only
import 'dart:async';
import 'dart:io';
import 'dart:ui' show FontFeature;

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'core/bili_api.dart';
import 'core/formats.dart';
import 'core/jobs.dart';
import 'core/models.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final dir = await getApplicationSupportDirectory();
  final api = BiliApi();
  final queue = JobQueue(
    Directory(p.join(dir.path, 'DanmaSnag')),
    api,
    NativeMuxer(),
  );
  String? loadError;
  try {
    await queue.load();
  } catch (_) {
    loadError = '无法读取任务记录。为保护已有文件，暂时停用写入。';
  }
  runApp(DanmaSnag(api: api, queue: queue, loadError: loadError));
}

class DanmaSnag extends StatefulWidget {
  final BiliApi api;
  final JobQueue queue;
  final String? loadError;
  const DanmaSnag({
    super.key,
    required this.api,
    required this.queue,
    this.loadError,
  });
  @override
  State<DanmaSnag> createState() => _DanmaSnagState();
}

class _DanmaSnagState extends State<DanmaSnag> {
  ThemeMode mode = ThemeMode.system;
  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) {
      final scheme = ColorScheme.fromSeed(
        seedColor: const Color(0xff297c80),
        brightness: b,
      );
      return ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        brightness: b,
        scaffoldBackgroundColor: b == Brightness.light
            ? const Color(0xfff6f8f7)
            : const Color(0xff101718),
        cardTheme: CardThemeData(
          elevation: 0,
          margin: EdgeInsets.zero,
          color: scheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: scheme.outlineVariant),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: scheme.surface,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(13)),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(13),
            borderSide: BorderSide(color: scheme.outlineVariant),
          ),
        ),
        appBarTheme: AppBarTheme(
          backgroundColor: b == Brightness.light
              ? const Color(0xfff6f8f7)
              : const Color(0xff101718),
          scrolledUnderElevation: 0,
        ),
      );
    }

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'DanmaSnag',
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      themeMode: mode,
      home: Home(
        api: widget.api,
        queue: widget.queue,
        loadError: widget.loadError,
        onTheme: () {
          setState(
            () => mode = mode == ThemeMode.dark
                ? ThemeMode.light
                : ThemeMode.dark,
          );
        },
      ),
    );
  }
}

class Home extends StatefulWidget {
  final BiliApi api;
  final JobQueue queue;
  final String? loadError;
  final VoidCallback onTheme;
  const Home({
    super.key,
    required this.api,
    required this.queue,
    required this.onTheme,
    this.loadError,
  });
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int page = 0;
  final input = TextEditingController();
  VideoInfo? info;
  CancelToken? request;
  bool loading = false,
      authorized = false,
      video = true,
      audio = false,
      danmaku = true,
      subtitles = true,
      cover = true;
  int height = 1080;
  String? error;
  final Set<int> selected = {};
  @override
  void dispose() {
    request?.cancel();
    input.dispose();
    super.dispose();
  }

  Future<void> inspect() async {
    if (loading) return;
    setState(() {
      loading = true;
      error = null;
      info = null;
      authorized = false;
      selected.clear();
    });
    request = CancelToken();
    try {
      final v = await widget.api.inspect(input.text, token: request);
      if (!mounted) return;
      if (v.parts.isEmpty) throw const ApiFailure('该链接没有可用的分P');
      setState(() {
        info = v;
        selected.add(v.parts.first.cid);
      });
    } catch (e) {
      if (!mounted) return;
      setState(
        () => error = e is ApiFailure
            ? e.message
            : e is DioException && e.response != null
            ? 'B 站请求失败（HTTP ${e.response?.statusCode}）'
            : '暂时无法解析，请检查网络后重试',
      );
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> enqueue() async {
    final v = info;
    if (v == null ||
        !authorized ||
        selected.isEmpty ||
        v.restricted ||
        widget.loadError != null)
      return;
    final jobs = v.parts
        .where((part) => selected.contains(part.cid))
        .map(
          (part) => Job(
            id: '${v.bvid}-${part.cid}-${DateTime.now().microsecondsSinceEpoch}',
            video: v,
            part: part,
            height: height,
            downloadVideo: video,
            downloadAudio: audio,
            downloadDanmaku: danmaku,
            downloadSubtitles: subtitles,
            downloadCover: cover,
          ),
        )
        .toList();
    try {
      await widget.queue.add(jobs);
      if (mounted) setState(() => page = 1);
    } catch (e) {
      if (mounted) toast(e.toString());
    }
  }

  void toast(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  Future<void> paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text != null && mounted) {
      input.text = data!.text!;
      await inspect();
    }
  }

  Future<void> export(Job j) async {
    try {
      final src = widget.queue.outputDir(j);
      if (Platform.isAndroid) {
        final n = await NativeMuxer.channel.invokeMethod<int>('export', {
          'directory': src.path,
          'name': safeName(j.name),
        });
        if (mounted) toast('已保存 $n 个文件至 下载/DanmaSnag');
      } else {
        final folder = await FilePicker.platform.getDirectoryPath(
          dialogTitle: '选择保存位置',
        );
        if (folder == null) return;
        final dest = Directory(
          p.join(
            folder,
            '${safeName(j.name)}_${j.part.cid}_${DateTime.now().millisecondsSinceEpoch}',
          ),
        );
        await dest.create(recursive: true);
        int n = 0;
        await for (final f in src.list(recursive: true, followLinks: false)) {
          if (f is File &&
              !f.path.endsWith('.part') &&
              !f.path.endsWith('.resume.json')) {
            final target = File(
              p.join(dest.path, p.relative(f.path, from: src.path)),
            );
            await target.parent.create(recursive: true);
            await f.copy(target.path);
            n++;
          }
        }
        if (mounted) toast('已保存 $n 个文件');
      }
    } catch (e) {
      if (mounted) toast('保存失败：${e is PlatformException ? e.message : e}');
    }
  }

  Future<void> openFolder(Job j) async {
    if (Platform.isWindows) {
      await Process.start('explorer.exe', [
        widget.queue.outputDir(j).path,
      ], mode: ProcessStartMode.detached);
    } else if (Platform.isLinux) {
      await Process.start('xdg-open', [
        widget.queue.outputDir(j).path,
      ], mode: ProcessStartMode.detached);
    } else {
      await export(j);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final body = LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 760;
        final content = IndexedStack(
          index: page,
          children: [discover(), downloads()],
        );
        return Row(
          children: [
            if (wide)
              NavigationRail(
                selectedIndex: page,
                onDestinationSelected: (i) => setState(() => page = i),
                labelType: NavigationRailLabelType.all,
                backgroundColor: Colors.transparent,
                destinations: const [
                  NavigationRailDestination(
                    icon: Icon(Icons.add_link),
                    label: Text('解析'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.download_outlined),
                    selectedIcon: Icon(Icons.download_done),
                    label: Text('下载'),
                  ),
                ],
              ),
            if (wide) VerticalDivider(width: 1, color: scheme.outlineVariant),
            Expanded(
              child: Column(
                children: [
                  if (widget.loadError != null)
                    MaterialBanner(
                      content: Text(widget.loadError!),
                      actions: [const SizedBox.shrink()],
                    ),
                  Expanded(child: content),
                ],
              ),
            ),
          ],
        );
      },
    );
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: scheme.primary,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(Icons.download_rounded, color: scheme.onPrimary),
            ),
            const SizedBox(width: 10),
            const Text(
              'DanmaSnag',
              style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -.7),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '切换配色',
            onPressed: widget.onTheme,
            icon: const Icon(Icons.contrast),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(top: false, child: body),
      bottomNavigationBar: MediaQuery.sizeOf(context).width < 760
          ? NavigationBar(
              selectedIndex: page,
              onDestinationSelected: (i) => setState(() => page = i),
              destinations: const [
                NavigationDestination(icon: Icon(Icons.add_link), label: '解析'),
                NavigationDestination(
                  icon: Icon(Icons.download_outlined),
                  selectedIcon: Icon(Icons.download_done),
                  label: '下载',
                ),
              ],
            )
          : null,
    );
  }

  Widget discover() {
    final scheme = Theme.of(context).colorScheme;
    final v = info;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '解析视频',
                  style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -1,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '视频、弹幕与字幕，一起收好。',
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 22),
                TextField(
                  controller: input,
                  enabled: !loading,
                  onSubmitted: (_) => inspect(),
                  decoration: InputDecoration(
                    labelText: '视频链接 / BV 号',
                    hintText: '粘贴 B 站视频链接',
                    suffixIcon: IconButton(
                      tooltip: '粘贴并解析',
                      onPressed: loading ? null : paste,
                      icon: const Icon(Icons.content_paste),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: loading ? null : inspect,
                    icon: loading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.search),
                    label: Text(loading ? '解析中…' : '解析'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 48),
                    ),
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: 14),
                  Text(error!, style: TextStyle(color: scheme.error)),
                ],
                if (v != null) ...[
                  const SizedBox(height: 24),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: LayoutBuilder(
                        builder: (context, c) {
                          final uri = Uri.tryParse(
                            v.cover.startsWith('//')
                                ? 'https:${v.cover}'
                                : v.cover.replaceFirst('http://', 'https://'),
                          );
                          final pic = ClipRRect(
                            borderRadius: BorderRadius.circular(11),
                            child: AspectRatio(
                              aspectRatio: 16 / 9,
                              child: uri != null && trustedMedia(uri)
                                  ? Image.network(
                                      uri.toString(),
                                      fit: BoxFit.cover,
                                      errorBuilder: (c, e, s) => ColoredBox(
                                        color: scheme.surfaceContainerHighest,
                                        child: const Icon(
                                          Icons.movie_outlined,
                                          size: 36,
                                        ),
                                      ),
                                    )
                                  : ColoredBox(
                                      color: scheme.surfaceContainerHighest,
                                      child: const Icon(
                                        Icons.movie_outlined,
                                        size: 36,
                                      ),
                                    ),
                            ),
                          );
                          final details = Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                v.title,
                                style: const TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                '${v.author}  ·  ${v.parts.length} 个分P',
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                v.bvid,
                                style: TextStyle(
                                  color: scheme.primary,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          );
                          return c.maxWidth > 500
                              ? Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SizedBox(width: 220, child: pic),
                                    const SizedBox(width: 16),
                                    Expanded(child: details),
                                  ],
                                )
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    pic,
                                    const SizedBox(height: 12),
                                    details,
                                  ],
                                );
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  if (v.restricted)
                    Text(
                      '此视频未开放下载',
                      style: TextStyle(
                        color: scheme.error,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '选择分P',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () => setState(() {
                          if (selected.length == v.parts.length) {
                            selected.clear();
                          } else {
                            selected.addAll(v.parts.map((p) => p.cid));
                          }
                        }),
                        child: Text(
                          selected.length == v.parts.length ? '取消全选' : '全选',
                        ),
                      ),
                    ],
                  ),
                  Card(
                    child: Column(
                      children: [
                        for (final part in v.parts)
                          CheckboxListTile(
                            value: selected.contains(part.cid),
                            onChanged: (b) => setState(
                              () => b == true
                                  ? selected.add(part.cid)
                                  : selected.remove(part.cid),
                            ),
                            title: Text('P${part.index}  ${part.title}'),
                            subtitle: Text(
                              '${part.duration ~/ 60}:${(part.duration % 60).toString().padLeft(2, '0')}',
                            ),
                            controlAffinity: ListTileControlAffinity.leading,
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    '保存选项',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 17),
                  ),
                  const SizedBox(height: 8),
                  Card(
                    child: Column(
                      children: [
                        SwitchListTile(
                          title: const Text('视频 MP4'),
                          subtitle: const Text('H.264 / AAC · 无损封装'),
                          value: video,
                          onChanged: (x) => setState(() => video = x),
                        ),
                        if (video)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 8,
                            ),
                            child: DropdownButtonFormField<int>(
                              initialValue: height,
                              decoration: const InputDecoration(
                                labelText: '最高画质',
                              ),
                              items: const [
                                DropdownMenuItem(
                                  value: 2160,
                                  child: Text('2160p · 原画优先'),
                                ),
                                DropdownMenuItem(
                                  value: 1080,
                                  child: Text('1080p'),
                                ),
                                DropdownMenuItem(
                                  value: 720,
                                  child: Text('720p'),
                                ),
                                DropdownMenuItem(
                                  value: 480,
                                  child: Text('480p'),
                                ),
                                DropdownMenuItem(
                                  value: 360,
                                  child: Text('360p'),
                                ),
                              ],
                              onChanged: (n) => setState(() => height = n!),
                            ),
                          ),
                        SwitchListTile(
                          value: audio,
                          onChanged: (x) => setState(() => audio = x),
                          title: const Text('独立音轨 M4A'),
                        ),
                        SwitchListTile(
                          value: danmaku,
                          onChanged: (x) => setState(() => danmaku = x),
                          title: const Text('弹幕'),
                          subtitle: const Text('XML / ASS / PB'),
                        ),
                        SwitchListTile(
                          value: subtitles,
                          onChanged: (x) => setState(() => subtitles = x),
                          title: const Text('字幕'),
                          subtitle: const Text('SRT / VTT / JSON'),
                        ),
                        SwitchListTile(
                          value: cover,
                          onChanged: (x) => setState(() => cover = x),
                          title: const Text('封面'),
                        ),
                      ],
                    ),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('我有权保存此内容'),
                    value: authorized,
                    onChanged: v.restricted
                        ? null
                        : (x) => setState(() => authorized = x == true),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed:
                          authorized &&
                              !v.restricted &&
                              selected.isNotEmpty &&
                              (video ||
                                  audio ||
                                  danmaku ||
                                  subtitles ||
                                  cover) &&
                              widget.loadError == null
                          ? enqueue
                          : null,
                      icon: const Icon(Icons.download),
                      label: Text('开始下载 · ${selected.length} 项'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 50),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget downloads() => ListenableBuilder(
    listenable: widget.queue,
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      final items = widget.queue.items.reversed.toList();
      String status(Job j) => switch (j.state) {
        'queued' => '等待中',
        'running' => j.stage,
        'paused' => '已暂停',
        'partial' => '部分完成',
        'done' => '已完成',
        'failed' => '下载失败',
        _ => j.state,
      };
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        children: [
          const Text(
            '下载',
            style: TextStyle(
              fontSize: 32,
              fontWeight: FontWeight.w700,
              letterSpacing: -1,
            ),
          ),
          Text(
            '${items.length} 项任务',
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 22),
          if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 70),
              child: Column(
                children: [
                  Icon(
                    Icons.download_for_offline_outlined,
                    size: 76,
                    color: scheme.outline,
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    '还没有下载',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton(
                    onPressed: () => setState(() => page = 0),
                    child: const Text('解析一个链接'),
                  ),
                ],
              ),
            ),
          for (final j in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(15),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            j.state == 'done'
                                ? Icons.check_circle
                                : Icons.movie_outlined,
                            color: j.state == 'failed'
                                ? scheme.error
                                : scheme.primary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              j.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          PopupMenuButton<String>(
                            tooltip: '更多',
                            onSelected: (s) async {
                              if (s == 'open') {
                                await openFolder(j);
                              } else if (s == 'delete') {
                                final yes = await showDialog<bool>(
                                  context: context,
                                  builder: (c) => AlertDialog(
                                    title: const Text('删除此任务？'),
                                    content: const Text(
                                      '将删除应用内已保存的文件，已导出的副本不受影响。',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(c, false),
                                        child: const Text('取消'),
                                      ),
                                      FilledButton(
                                        onPressed: () => Navigator.pop(c, true),
                                        child: const Text('删除'),
                                      ),
                                    ],
                                  ),
                                );
                                if (yes == true) await widget.queue.remove(j);
                              }
                            },
                            itemBuilder: (_) => [
                              if (j.state == 'done' || j.state == 'partial')
                                const PopupMenuItem(
                                  value: 'open',
                                  child: Text('打开保存目录'),
                                ),
                              if (j.state != 'running')
                                const PopupMenuItem(
                                  value: 'delete',
                                  child: Text('删除'),
                                ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      LinearProgressIndicator(
                        value: j.progress.clamp(0, 1).toDouble(),
                        minHeight: 5,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              status(j),
                              style: TextStyle(color: scheme.onSurfaceVariant),
                            ),
                          ),
                          Text(
                            '${(j.progress * 100).round()}%',
                            style: const TextStyle(
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                      if (j.errors.isNotEmpty)
                        ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          title: Text(
                            '详情 · ${j.errors.length}',
                            style: TextStyle(color: scheme.error),
                          ),
                          children: [
                            for (final e in j.errors)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(e),
                                ),
                              ),
                          ],
                        ),
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (j.state == 'queued' || j.state == 'running')
                            OutlinedButton.icon(
                              onPressed: () => widget.queue.pause(j),
                              icon: const Icon(Icons.pause),
                              label: const Text('暂停'),
                            ),
                          if (j.state == 'paused' ||
                              j.state == 'failed' ||
                              j.state == 'partial')
                            OutlinedButton.icon(
                              onPressed: () => widget.queue.retry(j),
                              icon: const Icon(Icons.refresh),
                              label: Text(j.state == 'paused' ? '继续' : '重试'),
                            ),
                          if (j.state == 'done' || j.state == 'partial')
                            FilledButton.tonalIcon(
                              onPressed: () => export(j),
                              icon: const Icon(Icons.save_alt),
                              label: const Text('导出文件'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}
