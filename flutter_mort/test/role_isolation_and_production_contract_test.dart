import 'dart:io';

import 'package:flutter_mort/core/routing/route_access.dart';
import 'package:flutter_mort/data/models/profile.dart';
import 'package:flutter_test/flutter_test.dart';

Profile _profile(UserRole role) {
  return Profile(
    id: 'user-id',
    role: role,
    displayName: 'MORT User',
    username: null,
    dob: DateTime(2010, 1, 1),
    city: 'Indianapolis',
    state: 'IN',
    onboardingCompleted: true,
    accountStatus: 'active',
    verificationStatus: 'not_started',
    paymentPreference: 'none',
  );
}

void main() {
  test('every role pair except a matching role is rejected', () {
    for (final actual in UserRole.values) {
      for (final required in UserRole.values) {
        expect(
          evaluateRouteAccess(
            hasSession: true,
            profile: _profile(actual),
            requiredRole: required,
          ),
          actual == required
              ? RouteAccessDecision.allow
              : RouteAccessDecision.wrongRole,
          reason: '${actual.name} -> ${required.name}',
        );
      }
    }
  });

  test('role-prefixed router surfaces declare the matching required role', () {
    final router = File('lib/core/routing/app_router.dart').readAsStringSync();

    expect(router, contains('requiredRole: UserRole.teen'));
    expect(router, contains('role: UserRole.teen'));
    expect(router, contains('role: UserRole.adult'));
    expect(router, contains('role: UserRole.guardian'));
    expect(router, contains('role: UserRole.admin'));
    expect(router, contains("path: '/teen/jobs/:id'"));
    expect(router, contains("path: '/adult/jobs/:id'"));
    expect(router, contains("path: '/guardian/approvals/:applicationId'"));
    expect(router, contains("path: '/admin/reports/:id'"));
    expect(router, contains("redirect: (_, _) => '/teen/profile'"));
  });

  test('staff and safety queues use production table names', () {
    final router = File('lib/core/routing/app_router.dart').readAsStringSync();
    final safety = File(
      'lib/data/repositories/safety_repository.dart',
    ).readAsStringSync();
    final admin = File(
      'lib/data/repositories/admin_repository.dart',
    ).readAsStringSync();
    final detail = File(
      'lib/features/admin/admin_moderation_detail_screen.dart',
    ).readAsStringSync();

    expect(router, contains("table: 'safety_reports'"));
    expect(router, contains("table: 'verification_cases'"));
    expect(router, isNot(contains("table: 'reports'")));
    expect(router, isNot(contains("table: 'identity_verifications'")));
    expect(safety, contains(".from('safety_reports')"));
    expect(safety, isNot(contains(".from('reports')")));
    expect(admin, contains(".from('safety_reports')"));
    expect(detail, contains('reportRecord'));
    expect(detail, contains('updateReportStatus'));
  });

  test('accepted applications expose proof submission and review routes', () {
    final applications = File(
      'lib/features/jobs/application_screens.dart',
    ).readAsStringSync();
    final progress = File(
      'lib/features/jobs/job_progress_screen.dart',
    ).readAsStringSync();

    expect(applications, contains("'/teen/proof/\${application.id}'"));
    expect(applications, contains("'/adult/proof-review/\${application.id}'"));
    expect(progress, contains("'/teen/proof/\${status.applicationId}'"));
    expect(
      progress,
      contains("'/adult/proof-review/\${status.applicationId}'"),
    );
  });

  test('remote sign-out clears user-scoped providers', () {
    final app = File('lib/app.dart').readAsStringSync();
    expect(app, contains('invalidateUserScopedProviders(ref)'));
    expect(app, contains('MortAuthStartupStage.unauthenticated'));
  });
}
