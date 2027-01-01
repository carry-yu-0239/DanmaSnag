import 'dart:io';

import 'package:danmasnag/core/bili_api.dart';
import 'package:danmasnag/core/jobs.dart';
import 'package:danmasnag/core/preferences.dart';
import 'package:danmasnag/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void checkLayout(WidgetTester tester, String label) {
  final error = tester.takeException();
  if (error is FlutterError) {
    for (final diagnostic in error.diagnostics) {
      debugPrint(diagnostic.toStringDeep());
    }
  }
  expect(error, isNull, reason: label);
}

void main() {
  testWidgets('mobile and desktop navigation', (tester) async {
    final dir = Directory.systemTemp.createTempSync('danma-ui');
    final api = BiliApi();
    final queue = JobQueue(dir, api, NativeMuxer());
    final prefs = Preferences(dir);
    addTearDown(() async {
      queue.dispose();
      api.dio.close(force: true);
      api.account.dispose();
      prefs.dispose();
      dir.deleteSync(recursive: true);
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(DanmaSnag(api: api, queue: queue, prefs: prefs));
    await tester.pumpAndSettle();
    expect(find.text('解析视频'), findsOneWidget);
    await tester.tap(find.byType(NavigationDestination).at(1));
    await tester.pumpAndSettle();
    expect(find.text('还没有下载'), findsOneWidget);
    await tester.tap(find.byType(NavigationDestination).at(2));
    await tester.pumpAndSettle();
    expect(find.text('扫码登录'), findsOneWidget);
    expect(find.text('下载完成后的动作'), findsOneWidget);
    expect(find.text('监听剪贴板'), findsOneWidget);
    tester.view.physicalSize = const Size(1200, 800);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(tester.takeException(), isNull);
    for (final mode in ['light', 'dark']) {
      await tester.runAsync(
        () => prefs.update({'theme': mode, 'dynamicColor': false}),
      );
      for (final size in [
        const Size(320, 568),
        const Size(390, 844),
        const Size(844, 390),
        const Size(1200, 800),
      ]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        checkLayout(tester, '$mode $size');
        if (size.width < 760)
          expect(find.byType(NavigationBar), findsOneWidget);
        else
          expect(find.byType(NavigationRail), findsOneWidget);
        for (var index = 0; index < 3; index++) {
          final dest = size.width < 760
              ? find.byType(NavigationDestination).at(index)
              : find.descendant(
                  of: find.byType(NavigationRail),
                  matching: find.text(['解析', '下载', '设置'][index]),
                );
          await tester.tap(dest);
          await tester.pumpAndSettle();
          checkLayout(tester, '$mode $size tab $index');
        }
        final settings = find.text('文件命名格式');
        await tester.ensureVisible(settings);
        await tester.pumpAndSettle();
        checkLayout(tester, '命名设置 $mode $size');
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
