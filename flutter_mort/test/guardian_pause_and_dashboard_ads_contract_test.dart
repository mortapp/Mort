import 'dart:io';

import 'package:flutter_mort/features/ads/data/admob_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'guardian pause prefers the production RPC and keeps a generic fallback',
    () {
      final source = File(
        'lib/data/repositories/guardian_repository.dart',
      ).readAsStringSync();
      expect(source, contains('mort_set_guardian_pause_v1'));
      expect(source, contains('set_teen_pause'));
    },
  );

  test('dashboard home does not mount a banner ad', () {
    final home = File('lib/features/mort_screens.dart').readAsStringSync();
    expect(home, isNot(contains('MortBannerAd(')));
    const service = AdMobService();
    expect(
      service.bannerDecision(placement: 'adult_dashboard').canShow,
      isFalse,
    );
    expect(
      service.bannerDecision(placement: 'teen_dashboard').canShow,
      isFalse,
    );
    expect(service.bannerDecision(placement: 'dashboard').canShow, isFalse);
  });

  test('rewarded ad requests stay blocked before the SDK for teens', () {
    const service = AdMobService();
    expect(
      service.rewardedDecision(placement: 'profile_spark').canShow,
      isFalse,
    );
    final button = File(
      'lib/features/ads/widgets/mort_rewarded_ad_button.dart',
    ).readAsStringSync();
    expect(button, contains('teenOrUnknown: _teenOrUnknown()'));
    expect(
      button.indexOf('rewardedDecision'),
      lessThan(button.indexOf('RewardedAd.load')),
    );
  });
}
