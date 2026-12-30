import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_mort/core/theme/mort_colors.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('owner accent is neon green on the near-black palette', () {
    expect(MortColors.accent, const Color(0xFF00FF88));
    expect(MortColors.bg, const Color(0xFF030507));
    expect(MortColors.card, const Color(0xFF10141A));
  });

  test(
    'profile edit routes use the real editor instead of the unavailable placeholder',
    () {
      final router = File(
        'lib/core/routing/app_router.dart',
      ).readAsStringSync();
      expect(router, contains('const ProfileEditScreen()'));
      expect(
        router,
        isNot(contains('Production does not expose a profile-update RPC yet')),
      );
    },
  );

  test('profile updates omit fields the production contract rejects', () {
    final source = File(
      'lib/data/repositories/profile_repository.dart',
    ).readAsStringSync();
    final start = source.indexOf('Future<Profile> saveProfileDetails');
    final end = source.indexOf('Future<Profile> saveProfileSetup', start);
    final details = source.substring(start, end);
    expect(details, contains("'display_name': displayName"));
    expect(details, isNot(contains("'goals': goals")));
  });
}
