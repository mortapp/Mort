import 'package:flutter_mort/core/auth/school_email_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('school email classifier', () {
    test('academic and school domains allow teen accounts', () {
      for (final email in [
        'teen@example.edu',
        'Teen@Stanford.EDU',
        'kid@students.university.edu',
        'pupil@ips.k12.in.us',
        'pupil@k12.in.us',
        'pupil@student.k12.oh.us',
        'student@herronriverside.org',
        'student@herronclassical.org',
        'student@mail.herronclassical.org',
      ]) {
        expect(isSchoolEmail(email), isTrue, reason: email);
      }
    });

    test('personal and consumer domains are never school emails', () {
      for (final domain in [
        'gmail.com',
        'googlemail.com',
        'yahoo.com',
        'icloud.com',
        'me.com',
        'mac.com',
        'outlook.com',
        'hotmail.com',
        'live.com',
        'msn.com',
        'aol.com',
        'proton.me',
        'protonmail.com',
        'pm.me',
        'mail.com',
        'zoho.com',
        'yandex.com',
        'gmx.com',
        'agentmail.to',
      ]) {
        expect(isSchoolEmail('person@$domain'), isFalse, reason: domain);
      }
    });

    test('unknown, non-school, and malformed emails are not school emails', () {
      for (final email in [
        'person@example.com',
        'person@company.io',
        'not-an-email',
        'missing@domain',
        '',
        null,
        'a@b..edu',
      ]) {
        expect(isSchoolEmail(email), isFalse, reason: '$email');
      }
    });

    test('configured district domains can be extended', () {
      expect(isSchoolEmail('s@district.example.org'), isFalse);
      expect(
        isSchoolEmail(
          's@district.example.org',
          configuredDomains: {'district.example.org'},
        ),
        isTrue,
      );
    });
  });

  group('teen to adult transfer decision', () {
    test('school email keeps an intended teen as teen', () {
      expect(
        teenRequiresAdultTransfer(intendsTeen: true, email: 'teen@school.edu'),
        isFalse,
      );
    });

    test(
      'personal email requires a school email and does not create an adult',
      () {
        expect(
          teenRequiresSchoolEmail(intendsTeen: true, email: 'teen@gmail.com'),
          isTrue,
        );
        expect(
          teenRequiresAdultTransfer(intendsTeen: true, email: 'teen@gmail.com'),
          isTrue,
        );
      },
    );

    test('adult and business intentions are unaffected by personal email', () {
      expect(
        teenRequiresAdultTransfer(intendsTeen: false, email: 'adult@gmail.com'),
        isFalse,
      );
    });
  });
}
