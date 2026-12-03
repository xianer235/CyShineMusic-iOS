import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:cy_shine_music/features/discovery/widgets/gateway_entry_card.dart';

void main() {
  testWidgets('入口卡展示说明，点击后进入探索页', (tester) async {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) =>
              const Scaffold(body: Center(child: GatewayEntryCard())),
        ),
        GoRoute(
          path: '/gateway',
          builder: (_, _) => const Scaffold(body: Text('探索页占位')),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(MaterialApp.router(routerConfig: router));

    expect(find.text('探索全网'), findsOneWidget);
    expect(find.textContaining('可直接存到 NAS'), findsOneWidget);

    await tester.tap(find.text('探索全网'));
    await tester.pumpAndSettle();

    expect(find.text('探索页占位'), findsOneWidget);
  });
}
