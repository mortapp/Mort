import 'package:flutter/material.dart';
import 'package:flutter_mort/core/theme/mort_theme.dart';
import 'package:flutter_mort/core/widgets/mort_widgets.dart';
import 'package:flutter_mort/features/adult/adult_shell.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'helpers/mort_widget_harness.dart';

void main() {
  testMortWidgets(
    'Adult shell exposes Home Explore Post Inbox Profile and preserves state',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2408);
      tester.view.devicePixelRatio = 3;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final router = _adultRouter();
      addTearDown(router.dispose);
      await tester.pumpWidget(
        MaterialApp.router(
          theme: mortTestTheme(MortTheme.light()),
          routerConfig: router,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Home content'), findsOneWidget);
      for (final label in ['Home', 'Explore', 'Post', 'Inbox', 'Profile']) {
        expect(find.text(label).last, findsOneWidget);
      }

      await tester.tap(find.text('Explore').last);
      await tester.pumpAndSettle();
      expect(find.text('Explore content'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('adult-explore-search')),
        'Yard work',
      );

      await tester.tap(find.text('Inbox').last);
      await tester.pumpAndSettle();
      expect(find.text('Inbox content'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Explore content'), findsOneWidget);
      expect(find.text('Yard work'), findsOneWidget);

      await tester.tap(find.byTooltip('Post a job'));
      await tester.pumpAndSettle();
      expect(find.text('Post job content'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Explore content'), findsOneWidget);
      expect(find.byTooltip('Post a job'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Adult shell removes navigation while the keyboard is open', (
    tester,
  ) async {
    final router = _adultRouter();
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: mortTestTheme(MortTheme.light()),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Explore').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('adult-explore-search')));
    await tester.pump();
    expect(find.text('Post'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

GoRouter _adultRouter() => GoRouter(
  initialLocation: '/adult/home',
  routes: [
    StatefulShellRoute.indexedStack(
      builder: (_, _, navigationShell) =>
          AdultShell(navigationShell: navigationShell),
      branches: [
        _branch('/adult/home', 'Home'),
        _branch('/adult/explore', 'Explore', includeSearch: true),
        _branch('/adult/inbox', 'Inbox'),
        _branch('/adult/profile', 'Profile'),
      ],
    ),
    GoRoute(
      path: '/adult/post-job',
      builder: (_, _) => const MortScreen(
        children: [Text('Post job content')],
      ),
    ),
  ],
);

StatefulShellBranch _branch(
  String path,
  String title, {
  bool includeSearch = false,
}) => StatefulShellBranch(
  routes: [
    GoRoute(
      path: path,
      builder: (_, _) => MortScreen(
        children: [
          MortGlassHeader(title: title, showBack: false),
          Text('$title content'),
          if (includeSearch)
            const TextField(
              key: Key('adult-explore-search'),
              decoration: InputDecoration(labelText: 'Search local jobs'),
            ),
        ],
      ),
    ),
  ],
);
