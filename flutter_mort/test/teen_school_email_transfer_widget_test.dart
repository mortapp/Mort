import 'package:flutter/material.dart';
import 'package:flutter_mort/core/auth/school_email_policy.dart';
import 'package:flutter_mort/core/theme/mort_theme.dart';
import 'package:flutter_mort/core/utils/date_of_birth.dart';
import 'package:flutter_mort/core/widgets/teen_school_email_transfer_gate.dart';
import 'package:flutter_mort/data/models/onboarding_progress.dart';
import 'package:flutter_mort/data/models/profile.dart';
import 'package:flutter_mort/data/repositories/auth_repository.dart';
import 'package:flutter_mort/data/repositories/profile_repository.dart';
import 'package:flutter_mort/data/repositories/providers.dart';
import 'package:flutter_mort/features/onboarding/compact_onboarding.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'helpers/mort_widget_harness.dart';

User _user(String email) => User(
  id: '00000000-0000-4000-8000-000000000201',
  appMetadata: const {},
  userMetadata: const {},
  aud: 'authenticated',
  email: email,
  createdAt: '2026-12-01T00:00:00Z',
);

class _EmailAuthRepository extends AuthRepository {
  _EmailAuthRepository(this.email);
  final String email;
  int signOuts = 0;

  @override
  User? get currentUser => _user(email);

  @override
  Future<void> signOut() async {
    signOuts++;
  }
}

OnboardingProgressV2 _progress(OnboardingStepV2 step) => OnboardingProgressV2(
  completed: false,
  activeStep: step,
  primarySteps: OnboardingProgressV2.contractSteps,
  completedSteps: const [],
  missingRequirements: const ['next_step'],
  role: UserRole.teen,
  revision: DateTime.utc(2026, 12, 24),
);

class _RecordingProfileRepository extends ProfileRepository {
  Map<String, dynamic>? accountPayload;

  @override
  Future<OnboardingProgressV2> getOnboardingProgressV2() async =>
      _progress(OnboardingStepV2.account);

  @override
  Future<OnboardingProgressV2> saveOnboardingAccountV2({
    required Map<String, dynamic> payload,
    required String clientRequestId,
  }) async {
    accountPayload = payload;
    return _progress(OnboardingStepV2.workPreferences);
  }

  @override
  Future<Map<String, dynamic>?> getTeenEmailPolicy() async => null;
}

String _dob(int age) {
  final today = DateTime.now();
  return DateOfBirthParser.display(DateTime(today.year - age, 1, 1));
}

Future<void> _pumpOnboarding(
  WidgetTester tester,
  _RecordingProfileRepository repo,
  _EmailAuthRepository auth,
) async {
  tester.view.physicalSize = const Size(1080, 2408);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        profileRepositoryProvider.overrideWithValue(repo),
        currentProfileProvider.overrideWith((ref) async => null),
        authRepositoryProvider.overrideWithValue(auth),
      ],
      child: MaterialApp(
        theme: mortTestTheme(MortTheme.dark()),
        home: const CompactOnboardingScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _fillAndSave(WidgetTester tester, int age) async {
  await tester.enterText(find.byType(TextFormField).at(0), _dob(age));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextFormField).at(1), 'Alex');
  await tester.enterText(find.byType(TextFormField).at(2), 'alex_local');
  await tester.enterText(find.byType(TextFormField).at(3), 'Indianapolis');
  await tester.ensureVisible(find.text('Save account'));
  await tester.tap(find.text('Save account'));
  await tester.pumpAndSettle();
  expect(find.text('Confirm birthday and account'), findsOneWidget);
  await tester.tap(find.text('Save account').last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('school email lets an under-18 user onboard as a teen', (
    tester,
  ) async {
    final repo = _RecordingProfileRepository();
    await _pumpOnboarding(
      tester,
      repo,
      _EmailAuthRepository('student@myschool.edu'),
    );
    await tester.enterText(find.byType(TextFormField).at(0), _dob(16));
    await tester.pumpAndSettle();
    expect(find.text('Teen account'), findsOneWidget);
    expect(find.text(teenSchoolEmailTransferTitle), findsNothing);

    await _fillAndSave(tester, 16);
    expect(repo.accountPayload?['role'], 'teen');
  });

  testWidgets(
    'personal email automatically transfers an under-18 teen to Adult',
    (tester) async {
      final repo = _RecordingProfileRepository();
      await _pumpOnboarding(
        tester,
        repo,
        _EmailAuthRepository('teen.personal@gmail.com'),
      );
      await tester.enterText(find.byType(TextFormField).at(0), _dob(16));
      await tester.pumpAndSettle();
      expect(find.text(teenSchoolEmailTransferTitle), findsOneWidget);
      expect(find.text(teenSchoolEmailTransferMessage), findsOneWidget);
      expect(find.text('Sign out and use my school email'), findsOneWidget);
      expect(find.text('Teen account'), findsNothing);

      await _fillAndSave(tester, 16);
      expect(repo.accountPayload?['role'], 'adult');
      // The under-18 general-area location is kept for the transfer.
      expect(repo.accountPayload?['approximate_area'], 'Indianapolis');
    },
  );

  testWidgets('adult with a personal email is unaffected', (tester) async {
    final repo = _RecordingProfileRepository();
    await _pumpOnboarding(
      tester,
      repo,
      _EmailAuthRepository('grownup@gmail.com'),
    );
    await tester.enterText(find.byType(TextFormField).at(0), _dob(30));
    await tester.pumpAndSettle();
    expect(find.text(teenSchoolEmailTransferTitle), findsNothing);
    expect(find.text('Post or hire'), findsOneWidget);
  });

  group('transfer notice gate', () {
    Profile profile(UserRole role, {DateTime? dob}) => Profile(
      id: '00000000-0000-4000-8000-000000000201',
      role: role,
      displayName: 'Alex',
      username: 'alex_local',
      dob: dob,
      city: null,
      state: null,
      onboardingCompleted: true,
      accountStatus: 'active',
      verificationStatus: 'not_started',
      paymentPreference: 'none',
    );

    Future<void> pumpGate(
      WidgetTester tester, {
      required Profile profile,
      required String email,
      Map<String, dynamic>? policy,
    }) async {
      final repo = _PolicyProfileRepository(policy);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            profileRepositoryProvider.overrideWithValue(repo),
            currentProfileProvider.overrideWith((ref) async => profile),
            authRepositoryProvider.overrideWithValue(
              _EmailAuthRepository(email),
            ),
          ],
          child: MaterialApp(
            theme: mortTestTheme(MortTheme.dark()),
            home: const TeenSchoolEmailTransferGate(
              child: Scaffold(body: Text('home')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('shows the notice for a transferred Adult account', (
      tester,
    ) async {
      await pumpGate(
        tester,
        profile: profile(UserRole.adult),
        email: 'teen@gmail.com',
        policy: const {
          'ok': true,
          'school_email': false,
          'teen_allowed': false,
          'role': 'adult',
          'transferred_to_adult': true,
        },
      );
      expect(find.text('home'), findsOneWidget);
      expect(find.text(teenSchoolEmailTransferTitle), findsOneWidget);
      expect(find.text('Sign out and use my school email'), findsOneWidget);
    });

    testWidgets('teen with a school email sees no transfer notice', (
      tester,
    ) async {
      await pumpGate(
        tester,
        profile: profile(UserRole.teen),
        email: 'teen@school.k12.in.us',
        policy: const {
          'ok': true,
          'school_email': true,
          'teen_allowed': true,
          'role': 'teen',
          'transferred_to_adult': false,
        },
      );
      expect(find.text(teenSchoolEmailTransferTitle), findsNothing);
    });

    testWidgets('ordinary adult with a personal email sees no notice', (
      tester,
    ) async {
      await pumpGate(
        tester,
        profile: profile(UserRole.adult, dob: DateTime(1990, 1, 1)),
        email: 'adult@outlook.com',
        policy: const {
          'ok': true,
          'school_email': false,
          'teen_allowed': false,
          'role': 'adult',
          'transferred_to_adult': false,
        },
      );
      expect(find.text(teenSchoolEmailTransferTitle), findsNothing);
    });

    testWidgets('guardian accounts are unaffected', (tester) async {
      await pumpGate(
        tester,
        profile: profile(UserRole.guardian, dob: DateTime(1985, 1, 1)),
        email: 'guardian@yahoo.com',
        policy: const {
          'ok': true,
          'school_email': false,
          'role': 'guardian',
          'transferred_to_adult': false,
        },
      );
      expect(find.text(teenSchoolEmailTransferTitle), findsNothing);
    });
  });
}

class _PolicyProfileRepository extends ProfileRepository {
  _PolicyProfileRepository(this.policy);
  final Map<String, dynamic>? policy;

  @override
  Future<Map<String, dynamic>?> getTeenEmailPolicy() async => policy;
}
