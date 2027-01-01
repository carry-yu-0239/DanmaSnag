// SPDX-License-Identifier: GPL-3.0-only
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'core/preferences.dart';
import 'core/models.dart';
import 'core/account.dart';
import 'account_page.dart';

class SettingsPage extends StatefulWidget {
  final Preferences prefs;
  final BiliAccount account;
  const SettingsPage({super.key, required this.prefs, required this.account});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  Preferences get prefs => widget.prefs;
  final template = TextEditingController();
  @override
  void initState() {
    super.initState();
    template.text = prefs.get<String>('template');
  }

  @override
  void dispose() {
    template.dispose();
    super.dispose();
  }

  Future<void> change(String key, Object value) async {
    try {
      await prefs.set(key, value);
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法保存设置，请检查存储空间')));
    }
  }

  Widget section(String title, String description, List<Widget> children) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            description,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 10),
          Card(child: Column(children: children)),
        ],
      ),
    );
  }

  Widget toggle(
    String key,
    String title, {
    String? sub,
    IconData? icon,
    bool enabled = true,
  }) => SwitchListTile(
    secondary: icon == null ? null : Icon(icon),
    title: Text(title),
    subtitle: sub == null ? null : Text(sub),
    value: prefs.get<bool>(key),
    onChanged: enabled ? (v) => change(key, v) : null,
  );
  Widget choice<T>(
    String key,
    String title,
    Map<T, String> values, {
    String? sub,
    IconData? icon,
  }) {
    final current = prefs.get<T>(key);
    return ListTile(
      leading: icon == null ? null : Icon(icon),
      title: Text(title),
      subtitle: Text(
        [
          values[current] ?? values.values.first,
          if (sub != null) sub,
        ].join(' · '),
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () async {
        final chosen = await showModalBottomSheet<T>(
          context: context,
          showDragHandle: true,
          builder: (c) => SafeArea(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        title,
                        style: Theme.of(c).textTheme.titleLarge,
                      ),
                    ),
                  ),
                  for (final e in values.entries)
                    ListTile(
                      title: Text(e.value),
                      leading: Icon(
                        e.key == current
                            ? Icons.radio_button_checked
                            : Icons.radio_button_off,
                      ),
                      onTap: () => Navigator.pop(c, e.key),
                    ),
                  const SizedBox(height: 12),
                ],
              ),
            ),
          ),
        );
        if (chosen == null || !mounted) return;
        if (key == 'completion' && chosen == 'shutdown') {
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('下载完成后关机？'),
              content: const Text('仅本次运行生效。所有任务成功后将显示可取消的倒计时；失败或暂停不会触发。'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: const Text('启用'),
                ),
              ],
            ),
          );
          if (confirmed != true) return;
        }
        await change(key, chosen as Object);
      },
    );
  }

  Future<void> chooseDirectory() async {
    if (Platform.isAndroid) {
      final c = TextEditingController(text: prefs.get<String>('directory'));
      final v = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('下载子目录'),
          content: TextField(
            controller: c,
            decoration: const InputDecoration(
              labelText: '下载/DanmaSnag 下的文件夹',
              hintText: '留空使用 DanmaSnag',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, c.text.trim()),
              child: const Text('保存'),
            ),
          ],
        ),
      );
      c.dispose();
      if (v != null) await change('directory', v);
    } else {
      final v = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择默认下载目录',
      );
      if (v != null) await change('directory', v);
    }
  }

  void appendField(String value) {
    final sel = template.selection;
    final start = sel.isValid ? sel.start : template.text.length,
        end = sel.isValid ? sel.end : template.text.length;
    template.text = template.text.replaceRange(start, end, value);
    template.selection = TextSelection.collapsed(offset: start + value.length);
    change('template', template.text);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: prefs,
    builder: (context, _) {
      final cs = Theme.of(context).colorScheme;
      final preview = renderName(
        prefs.snapshot(),
        const VideoInfo(
          bvid: 'BV1Example01',
          aid: 12345,
          title: '示例视频',
          author: '示例UP主',
          description: '',
          cover: '',
          parts: [],
          restricted: false,
          authorId: 987,
          category: '科技',
          chapter: '第一章',
          pubdate: 1798761600,
        ),
        const Part(123, 2, 60, '精彩片段'),
        quality: qualityLabel(prefs.get<int>('height')),
        codec: codecLabel(prefs.get<String>('codec')),
        audio:
            audioQualities[prefs.get<int>('audioQuality')]
                ?.split(' · ')
                .first ??
            'AAC',
      ).join('/');
      final all = ['video', 'audio', 'danmaku', 'subtitles', 'cover'];
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 36),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 800),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '设置',
                    style: Theme.of(context).textTheme.headlineLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '下载、自动化与外观偏好',
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                  const SizedBox(height: 22),
                  AccountCard(account: widget.account),
                  const SizedBox(height: 24),
                  section('下载行为', '自动处理链接和已完成的任务', [
                    choice(
                      'completion',
                      '下载完成后的动作',
                      {...completionActions}..removeWhere(
                        (k, v) => k == 'shutdown' && !Platform.isWindows,
                      ),
                      icon: Icons.power_settings_new,
                      sub: Platform.isWindows ? '仅成功任务触发' : '手机不支持关机',
                    ),
                    toggle(
                      'clipboard',
                      '监听剪贴板',
                      sub: '仅在应用前台识别 B 站视频链接',
                      icon: Icons.content_paste,
                    ),
                    toggle(
                      'autoParse',
                      '视频自动解析',
                      sub: '输入或剪贴板出现有效链接后自动解析',
                      icon: Icons.auto_awesome,
                    ),
                    choice(
                      'scope',
                      '视频解析范围',
                      scopes,
                      sub: '控制分P资源预解析与自动选中范围',
                      icon: Icons.video_library_outlined,
                    ),
                    toggle(
                      'autoDownload',
                      '解析后自动下载',
                      sub: '每次仍需确认有权保存，成功解析的分P将进入队列',
                      icon: Icons.downloading,
                    ),
                  ]),
                  section('音视频偏好', '优先选择可用的合法资源，实际画质以服务返回为准', [
                    choice(
                      'codec',
                      '优先视频编码',
                      codecs,
                      icon: Icons.video_settings_outlined,
                    ),
                    choice('height', '优先视频画质', {
                      for (final h in heights) h: qualityLabel(h),
                    }, icon: Icons.high_quality_outlined),
                    choice(
                      'audioQuality',
                      '优先视频音质',
                      audioQualities,
                      icon: Icons.graphic_eq,
                    ),
                    toggle(
                      'convertFlv',
                      '下载 FLV 后转换为 MP4',
                      sub: '优先无损重新封装，失败保留原始分段',
                      icon: Icons.transform,
                    ),
                  ]),
                  section('保存位置', '默认目录开启后，完成的任务将自动导出', [
                    SwitchListTile(
                      secondary: const Icon(Icons.folder_open),
                      title: const Text('使用默认下载目录'),
                      value: prefs.get<bool>('defaultDirectory'),
                      onChanged: (v) async {
                        if (v &&
                            !Platform.isAndroid &&
                            prefs.get<String>('directory').isEmpty) {
                          await chooseDirectory();
                          if (prefs.get<String>('directory').isEmpty) return;
                        }
                        await change('defaultDirectory', v);
                      },
                    ),
                    ListTile(
                      leading: const Icon(Icons.folder_outlined),
                      title: const Text('默认下载目录'),
                      subtitle: Text(
                        Platform.isAndroid
                            ? '下载/DanmaSnag${prefs.get<String>('directory').isEmpty ? '' : '/${prefs.get<String>('directory')}'}'
                            : prefs.get<String>('directory').isEmpty
                            ? '尚未设置'
                            : prefs.get<String>('directory'),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: chooseDirectory,
                    ),
                  ]),
                  section('默认下载内容', '每次解析仍可单独调整', [
                    CheckboxListTile(
                      value: all.every((k) => prefs.get<bool>(k)),
                      title: const Text('所有内容'),
                      onChanged: (v) =>
                          prefs.update({for (final k in all) k: v == true}),
                    ),
                    for (final e in {
                      'video': '视频',
                      'audio': '独立音轨',
                      'danmaku': '弹幕',
                      'subtitles': '字幕',
                      'cover': '封面',
                    }.entries)
                      toggle(e.key, e.value),
                  ]),
                  section('文件命名', '使用字段组合路径和文件名，“/”创建子目录', [
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextField(
                            controller: template,
                            minLines: 2,
                            maxLines: 4,
                            onChanged: (v) => change('template', v),
                            decoration: const InputDecoration(
                              labelText: '文件命名格式',
                              helperText: '字段置于大括号内；非法文件字符会自动替换',
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              for (final field in namingFields)
                                ActionChip(
                                  label: Text(field),
                                  onPressed: () => appendField('{$field}'),
                                ),
                              for (final symbol in [
                                '/',
                                '_',
                                '-',
                                '+',
                                ',',
                                '.',
                                '&',
                                '#',
                                '(',
                                ')',
                                '[',
                                ']',
                                '{',
                                '}',
                                ' ',
                              ])
                                ActionChip(
                                  label: Text(symbol == ' ' ? '空格' : symbol),
                                  onPressed: () => appendField(symbol),
                                ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: cs.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '预览',
                                  style: TextStyle(
                                    color: cs.primary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text('$preview.mp4'),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    choice('dateFormat', '时间格式', {
                      'yyyy-MM-dd': 'yyyy-MM-dd',
                      'yyyyMMdd': 'yyyyMMdd',
                      'yyyy-MM-dd_HHmm': 'yyyy-MM-dd_HHmm',
                    }),
                    choice('indexFormat', '序号格式', {
                      'natural': '自然数（1, 2, 3）',
                      'two': '两位（01, 02）',
                      'three': '三位（001, 002）',
                    }),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: OutlinedButton.icon(
                          onPressed: () {
                            template.text = defaultTemplate;
                            prefs.update({
                              'template': defaultTemplate,
                              'dateFormat': 'yyyy-MM-dd',
                              'indexFormat': 'natural',
                            });
                          },
                          icon: const Icon(Icons.restore),
                          label: const Text('恢复默认'),
                        ),
                      ),
                    ),
                  ]),
                  section('外观', 'Material 3 自适应色彩与布局', [
                    choice('theme', '主题', {
                      'system': '跟随系统',
                      'light': '浅色',
                      'dark': '深色',
                    }, icon: Icons.contrast),
                    toggle(
                      'dynamicColor',
                      '系统动态配色',
                      sub: '支持的设备自动读取系统色板',
                      icon: Icons.palette_outlined,
                    ),
                    if (!prefs.get<bool>('dynamicColor'))
                      choice('seed', '主题颜色', {
                        0xff136638: '森林绿',
                        0xff297c80: '青绿',
                        0xff6750a4: '紫罗兰',
                        0xff3367ad: '蓝',
                        0xff66774a: '橄榄绿',
                        0xffa74945: '珊瑚红',
                      }),
                  ]),
                  const SizedBox(height: 8),
                  Text(
                    'DanmaSnag 0.3.1 · GPL-3.0',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );
}
