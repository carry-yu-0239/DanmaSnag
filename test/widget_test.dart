import 'dart:io';

import 'package:danmasnag/core/bili_api.dart';
import 'package:danmasnag/core/jobs.dart';
import 'package:danmasnag/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('mobile and desktop navigation', (tester) async {
    final dir = Directory.systemTemp.createTempSync('danma-ui');
    final api = BiliApi();
    final queue = JobQueue(dir, api, NativeMuxer());
    addTearDown(() async {
      queue.dispose();
      api.dio.close(force: true);
      api.account.dispose();
      dir.deleteSync(recursive: true);
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(DanmaSnag(api: api, queue: queue));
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
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
