import 'package:flutter/material.dart';
import 'package:flutter_mort/core/config/app_config.dart';
import 'package:flutter_mort/features/auth/google_auth_screens.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _activationProfileUnderTest = bool.fromEnvironment(
  'MORT_GOOGLE_AUTH_ACTIVATION_TEST',
  defaultValue: false,
);

void main() {
  test('Google Auth compile configuration matches the active profile', () {
    if (_activationProfileUnderTest) {
      expect(AppConfig.releaseStage, 'closed_test');
      expect(AppConfig.googleAuthEnabled, isTrue);
      expect(
        AppConfig.authRedirectUrl,
        'com.mortapp.mobile://app/auth-callback',
      );
      expect(AppConfig.validationErrors, isEmpty);
      expect(AppConfig.publicMarketplaceEnabled, isFalse);
      expect(AppConfig.marketplacePaymentsEnabled, isFalse);
      expect(AppConfig.adsEnabled, isFalse);
      expect(AppConfig.iapEnabled, isFalse);
      expect(AppConfig.remotePushEnabled, isFalse);
      return;
    }

    expect(AppConfig.googleAuthEnabled, isFalse);
  });

  testWidgets('Google provider visibility matches the active profile', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: Scaffold(body: GoogleAuthSection())),
      ),
    );
    await tester.pump();

    if (!_activationProfileUnderTest) {
      expect(find.text('Continue with Google'), findsNothing);
      semantics.dispose();
      return;
    }

    expect(find.text('Continue with Google'), findsOneWidget);
    final googleSemantics = find.byWidgetPredicate(
      (widget) =>
          widget is Semantics &&
          widget.properties.label == 'Continue with Google',
    );
    expect(googleSemantics, findsOneWidget);
    expect(tester.widget<Semantics>(googleSemantics).properties.button, isTrue);
    expect(
      tester.widget<Semantics>(googleSemantics).properties.enabled,
      isTrue,
    );
    expect(
      tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
      isNotNull,
    );
    semantics.dispose();
  });
}
