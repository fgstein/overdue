import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:overdue/src/app/app_services.dart';
import 'package:overdue/src/app/overdue_app.dart';
import 'package:overdue/src/core/local_date.dart';
import 'package:overdue/src/data/database_opener.dart';
import 'package:overdue/src/platform/platform_integration.dart';
import 'package:overdue/src/sync/token_store.dart';

import '../sync/fake_gitlab.dart';
import 'app_test.dart' show settle;

void main() {
  testWidgets('add a project from Settings → GitLab; the indicator shows the state', (tester) async {
    late AppServices services;
    final gitlab = FakeGitLab();
    final tokens = MemoryTokenStore();
    late Directory dir;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('overdue-ui');
      services = await AppServices.create(
        db: openMemoryDatabase(),
        platform: HeadlessIntegration(supportsGitLabSync: true),
        clock: FixedClock(DateTime(2026, 12, 9, 10)),
        dataDir: dir,
        tokenStore: tokens,
        gitLabClientFactory: gitlab.create,
      );
      await services.sync!.start(firstDelay: Duration.zero);
    });
    tester.view.physicalSize = const Size(1200, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(OverdueApp(services: services, dataPath: dir.path));
    await settle(tester);

    // Off by default: no indicator, the privacy notice says fully offline.
    expect(find.byKey(const ValueKey('sync-indicator')), findsNothing);
    await tester.tap(find.text('Settings').last);
    await settle(tester);
    expect(find.text('100% offline'), findsOneWidget);

    await tester.tap(find.text('GitLab synchronisation'));
    await settle(tester);
    await tester.tap(find.text('Add a project'));
    await settle(tester);
    await tester.enterText(find.byKey(const ValueKey('project-url')), 'https://gitlab.test/team/app');
    await tester.enterText(find.byKey(const ValueKey('project-token')), 'glpat-good');
    await tester.pump();
    await tester.tap(find.text('Check and add'));
    await settle(tester, rounds: 8);

    expect(find.text('team/app'), findsOneWidget);
    expect(tokens.values, {'gitlab.test': 'glpat-good'});
    expect(find.text('glpat-••••good'), findsOneWidget, reason: 'the token is only shown masked');
    expect(find.byKey(const ValueKey('sync-indicator')), findsOneWidget);
    expect(find.byTooltip('Synchronised with GitLab — Today 10:00'), findsOneWidget);

    await tester.runAsync(() async {
      await services.dispose();
      await dir.delete(recursive: true);
    });
  });
}
