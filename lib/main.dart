// SPDX-License-Identifier: GPL-3.0-only
import 'dart:async';
import 'dart:io';
import 'dart:ui' show FontFeature;

import 'package:dio/dio.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'core/bili_api.dart';
import 'core/jobs.dart';
import 'core/models.dart';
import 'core/preferences.dart';
import 'core/export.dart';
import 'settings.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final Directory dir;
  try {
    if (Platform.isAndroid) {
      final nativePath = await NativeMuxer.channel.invokeMethod<String>(
        'appSupportPath',
      );
      if (nativePath == null || nativePath.isEmpty)
        throw const FileSystemException('应用存储路径不可用');
      dir = Directory(nativePath);
    } else {
      dir = await getApplicationSupportDirectory();
    }
  } catch (_) {
    // Do not create an alternate temporary archive that hides the user's files.
    runApp(const StartupFailureApp());
    return;
  }
  final api = BiliApi();
  final queue = JobQueue(
    Directory(p.join(dir.path, 'DanmaSnag')),
    api,
    NativeMuxer(),
  );
  final prefs = Preferences(queue.root);
  String? loadError;
  try {
    await queue.load();
  } catch (_) {
    loadError = '无法读取任务记录。为保护已有文件，暂时停用写入。';
  }
  try {
    await prefs.load();
  } catch (_) {
    loadError ??= "无法读取设置，为保护原有数据，暂时停用下载。";
  }
  runApp(DanmaSnag(api: api, queue: queue, prefs: prefs, loadError: loadError));
  unawaited(api.account.restore());
  if (Platform.isAndroid && loadError == null) {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        await NativeMuxer.channel.invokeMethod<void>('startupReady');
      } catch (_) {}
    });
  }
}

class StartupFailureApp extends StatelessWidget {
  const StartupFailureApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      colorSchemeSeed: const Color(0xff136638),
    ),
    home: Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.folder_off_outlined, size: 48),
                const SizedBox(height: 16),
                const Text(
                  '无法读取应用存储',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                const Text('已有任务和文件不会被清除。请重试启动。', textAlign: TextAlign.center),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: () => main(),
                  icon: const Icon(Icons.refresh),
                  label: const Text('重试'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class DanmaSnag extends StatefulWidget {
  final BiliApi api;
  final JobQueue queue;
  final String? loadError;
  final Preferences? prefs;
  const DanmaSnag({
    super.key,
    required this.api,
    required this.queue,
    this.loadError,
    this.prefs,
  });
  @override
  State<DanmaSnag> createState() => _DanmaSnagState();
}

class _DanmaSnagState extends State<DanmaSnag> {
  late final Preferences prefs = widget.prefs ?? Preferences(widget.queue.root);
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: prefs,
    builder: (context, _) => DynamicColorBuilder(
      builder: (light, dark) {
        ThemeData theme(Brightness b) {
          final dynamicScheme = prefs.get<bool>("dynamicColor")
              ? (b == Brightness.light ? light : dark)
              : null;
          final scheme =
              dynamicScheme ??
              ColorScheme.fromSeed(
                seedColor: Color(prefs.get<int>("seed")),
                brightness: b,
              );
          return ThemeData(
            useMaterial3: true,
            colorScheme: scheme,
            brightness: b,
            scaffoldBackgroundColor: scheme.surface,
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
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(13),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(13),
                borderSide: BorderSide(color: scheme.outlineVariant),
              ),
            ),
            appBarTheme: AppBarTheme(
              backgroundColor: scheme.surface,
              scrolledUnderElevation: 0,
            ),
          );
        }

        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: 'DanmaSnag',
          theme: theme(Brightness.light),
          darkTheme: theme(Brightness.dark),
          themeMode: switch (prefs.get<String>("theme")) {
            "dark" => ThemeMode.dark,
            "light" => ThemeMode.light,
            _ => ThemeMode.system,
          },
          home: Home(
            api: widget.api,
            queue: widget.queue,
            loadError: widget.loadError,
            prefs: prefs,
          ),
        );
      },
    ),
  );
}

class Home extends StatefulWidget {
  final BiliApi api;
  final JobQueue queue;
  final String? loadError;
  final Preferences prefs;
  const Home({
    super.key,
    required this.api,
    required this.queue,
    required this.prefs,
    this.loadError,
  });
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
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
  final Map<int, String> parsed = {};
  final Map<int, MediaPlan> plans = {};
  Timer? clipboardTimer, debounce;
  String? lastClipboard, lastInspected;
  bool foreground = true, readingClipboard = false, finishing = false;
  int completedBatch = 0;
  int accountGeneration = 0;
  String codec = 'avc';
  int audioQuality = 30280;
  Preferences get prefs => widget.prefs;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    completedBatch = widget.queue.completedBatch;
    widget.queue.addListener(queueChanged);
    accountGeneration = widget.api.account.generation;
    widget.api.account.addListener(accountChanged);
    prefs.addListener(syncClipboard);
    applyDefaults();
    syncClipboard();
  }

  void accountChanged() {
    if (accountGeneration == widget.api.account.generation) return;
    accountGeneration = widget.api.account.generation;
    if (!mounted || info == null) return;
    request?.cancel();
    setState(() {
      plans.clear();
      parsed.clear();
      authorized = false;
      error = '登录状态已变化，请重新解析以刷新可用画质';
    });
  }

  void applyDefaults() {
    video = prefs.get<bool>('video');
    audio = prefs.get<bool>('audio');
    danmaku = prefs.get<bool>('danmaku');
    subtitles = prefs.get<bool>('subtitles');
    cover = prefs.get<bool>('cover');
    height = prefs.get<int>('height');
    codec = prefs.get<String>('codec');
    audioQuality = prefs.get<int>('audioQuality');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    syncClipboard();
  }

  bool validInput(String text) {
    if (RegExp(r'https?://b23\.tv/[A-Za-z0-9]+').hasMatch(text)) return true;
    try {
      VideoReference.parse(text);
      return true;
    } catch (_) {
      return false;
    }
  }

  void syncClipboard() {
    clipboardTimer?.cancel();
    clipboardTimer = null;
    if (foreground && prefs.get<bool>('clipboard'))
      clipboardTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => checkClipboard(),
      );
  }

  Future<void> checkClipboard() async {
    if (!foreground || readingClipboard || loading || page != 0) return;
    readingClipboard = true;
    try {
      final v = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
      if (!mounted || v == null || v == lastClipboard) return;
      lastClipboard = v;
      if (!validInput(v) ||
          RegExp(r'^\d+$').hasMatch(v) ||
          v == input.text.trim())
        return;
      // Clipboard text is never sent unless recognized as a Bilibili reference.
      input.text = v;
      if (prefs.get<bool>('autoParse')) await inspect();
    } catch (_) {
    } finally {
      readingClipboard = false;
    }
  }

  void autoInput(String value) {
    debounce?.cancel();
    if (prefs.get<bool>('autoParse') &&
        validInput(value) &&
        value.trim() != lastInspected)
      debounce = Timer(const Duration(milliseconds: 650), () {
        if (mounted && !loading) inspect();
      });
  }

  Future<void> queueChanged() async {
    if (completedBatch == widget.queue.completedBatch) return;
    completedBatch = widget.queue.completedBatch;
    final action = prefs.get<String>('completion');
    if (action == 'none' || finishing || !mounted || !foreground) return;
    finishing = true;
    final yes = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (c) => _CompletionDialog(action: action),
    );
    finishing = false;
    if (!mounted) return;
    await prefs.set('completion', 'none');
    if (yes != true ||
        !foreground ||
        widget.queue.busy ||
        widget.queue.items.any((j) => j.state == 'queued'))
      return;
    if (action == 'shutdown' && Platform.isWindows) {
      final res = await Process.run('shutdown.exe', ['/s', '/t', '0']);
      if (res.exitCode != 0 && mounted) toast('无法关机：系统拒绝了请求');
    } else if (action == 'close') {
      if (Platform.isAndroid)
        await SystemNavigator.pop();
      else
        exit(0);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    prefs.removeListener(syncClipboard);
    widget.queue.removeListener(queueChanged);
    widget.api.account.removeListener(accountChanged);
    clipboardTimer?.cancel();
    debounce?.cancel();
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
      parsed.clear();
      plans.clear();
      applyDefaults();
    });
    lastInspected = input.text.trim();
    request = CancelToken();
    try {
      final v = await widget.api.inspect(input.text, token: request);
      if (!mounted) return;
      if (v.parts.isEmpty) throw const ApiFailure('该链接没有可用的分P');
      setState(() {
        info = v;
        final match = RegExp(r'[?&]p=(\d+)').firstMatch(input.text);
        final current =
            v.parts
                .where((p) => p.index == int.tryParse(match?.group(1) ?? '1'))
                .firstOrNull ??
            v.parts.first;
        if (prefs.get<String>('scope') == 'all')
          selected.addAll(v.parts.map((p) => p.cid));
        else if (prefs.get<String>('scope') == 'current')
          selected.add(current.cid);
      });
      if (!v.restricted && selected.isNotEmpty) {
        await preflight(
          v,
          v.parts.where((p) => selected.contains(p.cid)).toList(),
        );
        await maybeAutoDownload(v);
      }
    } catch (e) {
      if (!mounted) return;
      setState(
        () => error = request?.isCancelled == true
            ? '已取消解析'
            : e is ApiFailure
            ? e.message
            : e is DioException && e.response != null
            ? 'B 站请求失败（HTTP ${e.response?.statusCode}）'
            : '暂时无法解析，请检查网络后重试',
      );
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> preflight(VideoInfo v, List<Part> parts) async {
    if (!(video || audio)) return;
    for (final part in parts) {
      if (!mounted || request?.isCancelled == true) break;
      try {
        final plan = await widget.api.media(
          v,
          part,
          token: request,
          height: height,
        );
        if (!mounted) return;
        plans[part.cid] = plan;
        setState(() => parsed[part.cid] = planLabel(plan));
      } catch (e) {
        if (request?.isCancelled == true) break;
        if (mounted) setState(() => parsed[part.cid] = '暂无法解析资源，可重试');
      }
    }
  }

  Future<void> maybeAutoDownload(VideoInfo v) async {
    if (!mounted ||
        request?.isCancelled == true ||
        !prefs.get<bool>('autoDownload') ||
        v.restricted ||
        selected.isEmpty ||
        widget.loadError != null)
      return;
    final ready = selected.where((cid) {
      if (!(video || audio)) return true;
      final plan = plans[cid];
      if (plan == null) return false;
      return (!video ||
              plan.chooseVideo(
                    height,
                    codec: codec,
                    supported: const {'avc', 'hevc', 'av1'},
                  ) !=
                  null ||
              plan.segments.isNotEmpty) &&
          (!audio || plan.chooseAudio(audioQuality) != null);
    }).toSet();
    if (ready.isEmpty || !(video || audio || danmaku || subtitles || cover))
      return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('自动下载'),
        content: Text('解析完成：${ready.length} 个分P。确认你有权保存这些内容后开始下载。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('确认并下载'),
          ),
        ],
      ),
    );
    if (yes == true && mounted) {
      setState(() {
        selected
          ..clear()
          ..addAll(ready);
        authorized = true;
      });
      await enqueue();
    }
  }

  String planLabel(MediaPlan plan) {
    final v = plan.chooseVideo(
      height,
      codec: codec,
      supported: const {'avc', 'hevc', 'av1'},
    );
    final a = plan.chooseAudio(audioQuality);
    return [
      if (v != null)
        '${qualityLabel(v.qualityHeight)} · ${codecLabel(v.family)}${v.width > 0 && v.height > 0 ? ' · ${v.width}×${v.height}' : ''}'
      else if (plan.segments.isNotEmpty)
        '传统分段流',
      if (a != null) audioQualities[a.id]?.split(' · ').first ?? 'AAC',
    ].join(' · ');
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
            preferences: {
              ...prefs.snapshot(),
              "codec": codec,
              "audioQuality": audioQuality,
            },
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
      if (mounted)
        setState(() {
          page = 1;
          authorized = false;
        });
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
      final config = j.preferences.isEmpty ? prefs.snapshot() : j.preferences;
      String? folder;
      if (!Platform.isAndroid &&
          (config['defaultDirectory'] != true ||
              (config['directory']?.toString() ?? '').isEmpty)) {
        folder = await FilePicker.platform.getDirectoryPath(
          dialogTitle: '选择保存位置',
        );
        if (folder == null) return;
      }
      final saved = await exportJob(
        j,
        widget.queue.outputDir(j),
        config,
        directory: folder,
      );
      j.exportedPath = saved;
      await widget.queue.persist();
      if (mounted) toast('已保存至 $saved');
    } catch (e) {
      if (mounted) toast('保存失败：${e is PlatformException ? e.message : e}');
    }
  }

  Future<void> openFolder(Job j) async {
    if (Platform.isWindows) {
      await Process.start('explorer.exe', [
        j.exportedPath.isNotEmpty
            ? j.exportedPath
            : widget.queue.outputDir(j).path,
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
          children: [
            discover(),
            downloads(),
            SettingsPage(prefs: prefs, account: widget.api.account),
          ],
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
                  NavigationRailDestination(
                    icon: Icon(Icons.settings_outlined),
                    selectedIcon: Icon(Icons.settings),
                    label: Text('设置'),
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
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.asset(
                'assets/app_icon.png',
                width: 34,
                height: 34,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(width: 10),
            const Flexible(
              child: Text(
                'DanmaSnag',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  letterSpacing: -.7,
                ),
              ),
            ),
          ],
        ),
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
                NavigationDestination(
                  icon: Icon(Icons.settings_outlined),
                  selectedIcon: Icon(Icons.settings),
                  label: '设置',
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
                const SizedBox(height: 18),
                ListenableBuilder(
                  listenable: widget.api.account,
                  builder: (context, _) {
                    final a = widget.api.account;
                    return Card(
                      child: ListTile(
                        leading: Icon(
                          a.profile == null
                              ? Icons.person_outline
                              : Icons.verified_user_outlined,
                          color: scheme.primary,
                        ),
                        title: Text(
                          a.profile == null
                              ? (a.hasSession ? '已保存账号' : '登录 B 站')
                              : a.profile!.name,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          a.hasSession && !a.verified
                              ? a.status
                              : a.profile == null
                              ? '登录以获取账号可用的高清画质'
                              : a.profile!.membership,
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => setState(() => page = 2),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: input,
                  enabled: !loading,
                  onSubmitted: (_) => inspect(),
                  onChanged: autoInput,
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
                if (loading)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () => request?.cancel(),
                      icon: const Icon(Icons.close),
                      label: const Text('取消解析'),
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
                            onChanged: loading
                                ? null
                                : (b) => setState(
                                    () => b == true
                                        ? selected.add(part.cid)
                                        : selected.remove(part.cid),
                                  ),
                            title: Text('P${part.index}  ${part.title}'),
                            subtitle: Text(
                              '${part.duration ~/ 60}:${(part.duration % 60).toString().padLeft(2, '0')}${parsed[part.cid]?.isNotEmpty == true ? ' · ${parsed[part.cid]}' : ''}',
                            ),
                            controlAffinity: ListTileControlAffinity.leading,
                          ),
                      ],
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: loading || selected.isEmpty || v.restricted
                          ? null
                          : () async {
                              setState(() => loading = true);
                              request = CancelToken();
                              try {
                                await preflight(
                                  v,
                                  v.parts
                                      .where((p) => selected.contains(p.cid))
                                      .toList(),
                                );
                                await maybeAutoDownload(v);
                              } finally {
                                if (mounted) setState(() => loading = false);
                              }
                            },
                      icon: const Icon(Icons.manage_search),
                      label: const Text('解析选中项'),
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
                          subtitle: Text('${codecLabel(codec)} 优先 · 无损封装'),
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
                                labelText: '优先画质',
                              ),
                              items: [
                                for (final h in heights)
                                  DropdownMenuItem(
                                    value: h,
                                    child: Text(qualityLabel(h)),
                                  ),
                              ],
                              onChanged: (n) => setState(() {
                                height = n!;
                                for (final e in plans.entries)
                                  parsed[e.key] = planLabel(e.value);
                              }),
                            ),
                          ),
                        if (video)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 8,
                            ),
                            child: DropdownButtonFormField<String>(
                              initialValue: codec,
                              decoration: const InputDecoration(
                                labelText: '视频编码',
                              ),
                              items: [
                                for (final e in codecs.entries)
                                  DropdownMenuItem(
                                    value: e.key,
                                    child: Text(e.value),
                                  ),
                              ],
                              onChanged: (v) => setState(() {
                                codec = v!;
                                for (final e in plans.entries)
                                  parsed[e.key] = planLabel(e.value);
                              }),
                            ),
                          ),
                        if (video || audio)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 8,
                            ),
                            child: DropdownButtonFormField<int>(
                              initialValue: audioQuality,
                              decoration: const InputDecoration(
                                labelText: '音质',
                              ),
                              items: [
                                for (final e in audioQualities.entries)
                                  DropdownMenuItem(
                                    value: e.key,
                                    child: Text(e.value),
                                  ),
                              ],
                              onChanged: (v) => setState(() {
                                audioQuality = v!;
                                for (final e in plans.entries)
                                  parsed[e.key] = planLabel(e.value);
                              }),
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
                          !loading &&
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
                              if (!Platform.isAndroid &&
                                  (j.state == 'done' || j.state == 'partial'))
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
                      if (j.exportedPath.isNotEmpty)
                        Text(
                          "已导出：${j.exportedPath}",
                          style: Theme.of(context).textTheme.bodySmall,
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

class _CompletionDialog extends StatefulWidget {
  final String action;
  const _CompletionDialog({required this.action});
  @override
  State<_CompletionDialog> createState() => _CompletionDialogState();
}

class _CompletionDialogState extends State<_CompletionDialog> {
  int remaining = 15;
  Timer? timer;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (remaining <= 1) {
        timer?.cancel();
        Navigator.pop(context, true);
      } else
        setState(() => remaining--);
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('下载全部完成'),
    content: Text(
      '将在 $remaining 秒后${widget.action == 'shutdown' ? '关闭计算机' : '关闭程序'}。',
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, true),
        child: const Text('立即执行'),
      ),
    ],
  );
}
