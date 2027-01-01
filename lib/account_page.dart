// SPDX-License-Identifier: GPL-3.0-only
import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'core/account.dart';

class AccountCard extends StatelessWidget {
  final BiliAccount account;
  const AccountCard({super.key, required this.account});
  void toast(BuildContext context, String s) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  Future<void> qr(BuildContext context) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => _QrDialog(account: account),
    );
  }

  Future<void> cookie(BuildContext context) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => _CookieDialog(account: account),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: account,
    builder: (context, _) {
      final profile = account.profile, cs = Theme.of(context).colorScheme;
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 26,
                    backgroundColor: cs.primaryContainer,
                    foregroundColor: cs.onPrimaryContainer,
                    child: Icon(
                      profile == null
                          ? Icons.person_outline
                          : Icons.verified_user_outlined,
                      size: 28,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          profile?.name ??
                              (account.hasSession ? '已保存账号' : '哔哩哔哩账号'),
                          style: Theme.of(context).textTheme.titleLarge,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          profile == null
                              ? account.status
                              : 'UID ${profile.uid} · ${account.verified ? profile.membership : "本机已登录 · 待验证"}',
                          style: TextStyle(color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  if (account.checking)
                    const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                !account.hasSession
                    ? '登录后按账号权限获取可用画质、音轨和字幕。'
                    : account.verified
                    ? '登录状态已通过 B 站接口验证，可用画质以实际返回为准。'
                    : '本机登录态已保留，服务器验证尚未完成。',
                style: Theme.of(
                  context,
                ).textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
              if (account.warning.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    account.warning,
                    style: TextStyle(color: cs.error),
                  ),
                ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  if (!account.hasSession) ...[
                    FilledButton.icon(
                      onPressed: account.checking ? null : () => qr(context),
                      icon: const Icon(Icons.qr_code_scanner),
                      label: const Text('扫码登录'),
                    ),
                    OutlinedButton.icon(
                      onPressed: account.checking
                          ? null
                          : () => cookie(context),
                      icon: const Icon(Icons.key_outlined),
                      label: const Text('Cookie 导入'),
                    ),
                  ] else ...[
                    OutlinedButton.icon(
                      onPressed: account.checking ? null : account.refresh,
                      icon: const Icon(Icons.refresh),
                      label: const Text('验证登录态'),
                    ),
                    TextButton.icon(
                      onPressed: account.checking
                          ? null
                          : () async {
                              final yes = await showDialog<bool>(
                                context: context,
                                builder: (c) => AlertDialog(
                                  title: const Text('退出登录？'),
                                  content: const Text(
                                    '将清除本应用的登录凭证，现有下载文件和任务记录不受影响。',
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.pop(c, false),
                                      child: const Text('取消'),
                                    ),
                                    FilledButton(
                                      onPressed: () => Navigator.pop(c, true),
                                      child: const Text('退出'),
                                    ),
                                  ],
                                ),
                              );
                              if (yes == true) {
                                await account.signOut();
                                if (context.mounted) toast(context, '已退出登录');
                              }
                            },
                      icon: const Icon(Icons.logout),
                      label: const Text('退出登录'),
                    ),
                  ],
                  if (!account.hasSession && account.status != '未登录')
                    TextButton(
                      onPressed: account.checking ? null : account.refresh,
                      child: const Text('重试验证'),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _CookieDialog extends StatefulWidget {
  final BiliAccount account;
  const _CookieDialog({required this.account});
  @override
  State<_CookieDialog> createState() => _CookieDialogState();
}

class _CookieDialogState extends State<_CookieDialog> {
  final controller = TextEditingController();
  String? error;
  bool busy = false, hidden = true;
  @override
  void dispose() {
    controller.clear();
    controller.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.account.importCookie(controller.text);
      if (!mounted) return;
      controller.clear();
      setState(() => busy = false);
      Navigator.pop(context);
    } catch (e) {
      if (mounted)
        setState(() {
          error = e is AccountFailure ? e.message : '验证失败，请检查网络或登录凭证';
          busy = false;
        });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: AlertDialog(
      title: const Text('导入本人登录 Cookie'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('从本人已登录的 B 站浏览器会话复制 Cookie。在本机安全存储中保存，退出登录时清除。'),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              obscureText: hidden,
              autocorrect: false,
              enableSuggestions: false,
              enabled: !busy,
              decoration: InputDecoration(
                labelText: 'Cookie',
                hintText: 'SESSDATA=…; bili_jct=…',
                suffixIcon: IconButton(
                  onPressed: () => setState(() => hidden = !hidden),
                  icon: Icon(hidden ? Icons.visibility_off : Icons.visibility),
                ),
              ),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: busy ? null : submit,
          child: Text(busy ? '验证中…' : '验证并登录'),
        ),
      ],
    ),
  );
}

class _QrDialog extends StatefulWidget {
  final BiliAccount account;
  const _QrDialog({required this.account});
  @override
  State<_QrDialog> createState() => _QrDialogState();
}

class _QrDialogState extends State<_QrDialog> {
  QrChallenge? challenge;
  CancelToken? token;
  String status = '正在获取二维码…';
  bool loading = true;
  int generation = 0;
  @override
  void initState() {
    super.initState();
    start();
  }

  Future<void> start() async {
    token?.cancel();
    final current = ++generation, request = CancelToken();
    token = request;
    setState(() {
      challenge = null;
      loading = true;
      status = '正在获取二维码…';
    });
    try {
      final qr = await widget.account.startQr(token: request);
      if (!mounted || current != generation) return;
      setState(() {
        challenge = qr;
        loading = false;
        status = '请打开哔哩哔哩 App 扫码';
      });
      while (mounted && current == generation && !request.isCancelled) {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (!mounted || current != generation || request.isCancelled) return;
        final poll = await widget.account.pollQr(qr, token: request);
        if (!mounted || current != generation) return;
        switch (poll.progress) {
          case QrProgress.waiting:
            break;
          case QrProgress.scanned:
            setState(() => status = '已扫码，在 B 站确认登录');
            break;
          case QrProgress.expired:
            setState(() {
              challenge = null;
              status = '二维码已过期，请刷新';
            });
            return;
          case QrProgress.success:
            setState(() {
              loading = true;
              status = '正在验证账号…';
            });
            await widget.account.signIn(poll.cookies, token: request);
            if (mounted && current == generation && !request.isCancelled)
              Navigator.pop(context);
            return;
        }
      }
    } catch (e) {
      if (mounted && current == generation && !request.isCancelled)
        setState(() {
          loading = false;
          challenge = null;
          status = e is AccountFailure ? e.message : '登录请求失败，请重试';
        });
    }
  }

  @override
  void dispose() {
    generation++;
    token?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('B 站扫码登录'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (challenge != null)
            Container(
              color: Colors.white,
              padding: const EdgeInsets.all(8),
              child: QrImageView(
                data: challenge!.url,
                size: 220,
                backgroundColor: Colors.white,
                version: QrVersions.auto,
              ),
            ),
          if (loading)
            const Padding(
              padding: EdgeInsets.all(20),
              child: CircularProgressIndicator(),
            ),
          const SizedBox(height: 14),
          Text(status, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Text(
            '同一台手机可截图后，从官方 App 的扫一扫相册入口识别。',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      OutlinedButton.icon(
        onPressed: loading ? null : start,
        icon: const Icon(Icons.refresh),
        label: const Text('刷新二维码'),
      ),
    ],
  );
}
