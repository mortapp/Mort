/// Teen school-email-only policy (aligned with mort-web).
///
/// Teenagers may only log in / onboard as teens with a school email. A
/// personal or other non-school email is never allowed for a teen account;
/// such a user is automatically treated and transferred as an Adult.
library;

/// Personal / consumer mailbox providers. Never a school email.
const Set<String> personalEmailDomains = {
  'gmail.com',
  'googlemail.com',
  'yahoo.com',
  'yahoo.co.uk',
  'ymail.com',
  'rocketmail.com',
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
  'protonmail.ch',
  'pm.me',
  'mail.com',
  'email.com',
  'zoho.com',
  'zohomail.com',
  'yandex.com',
  'yandex.ru',
  'gmx.com',
  'gmx.net',
  'gmx.de',
  'agentmail.to',
  'fastmail.com',
  'hey.com',
  'tutanota.com',
  'tuta.io',
  'hushmail.com',
  'comcast.net',
  'att.net',
  'sbcglobal.net',
  'verizon.net',
  'cox.net',
  'bellsouth.net',
  'charter.net',
  'earthlink.net',
};

final RegExp _personalFamily = RegExp(
  r'^(gmail|googlemail|yahoo|hotmail|outlook|live|aol)\.[a-z.]+$',
);

/// School/district domains approved by MORT operators that are not .edu
/// or k12 domains (mirrors active rows in private.school_email_domains).
const Set<String> configuredSchoolEmailDomains = {
  'herronriverside.org',
  'herronclassical.org',
  // Synthetic sandbox QA school domain used by local test fixtures.
  'mort.test',
};

final RegExp _emailShape = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s.]+$');
final RegExp _k12 = RegExp(r'(^|\.)k12\.[a-z]{2,}(\.[a-z]{2,})?$');

/// Returns the lowercase domain of [email], or null when malformed.
String? emailDomain(String? email) {
  final value = (email ?? '').trim().toLowerCase();
  if (!_emailShape.hasMatch(value)) return null;
  final domain = value.split('@').last;
  if (domain.contains('..') || !RegExp(r'^[a-z0-9.-]+$').hasMatch(domain)) {
    return null;
  }
  return domain;
}

bool isPersonalEmailDomain(String domain) =>
    personalEmailDomains.contains(domain) || _personalFamily.hasMatch(domain);

/// True when [email] is a school/academic email permitted for teen accounts.
bool isSchoolEmail(
  String? email, {
  Set<String> configuredDomains = configuredSchoolEmailDomains,
}) {
  final domain = emailDomain(email);
  if (domain == null) return false;
  if (isPersonalEmailDomain(domain)) return false;
  if (domain == 'edu' || domain.endsWith('.edu')) return true;
  if (_k12.hasMatch(domain)) return true;
  for (final configured in configuredDomains) {
    final c = configured.trim().toLowerCase();
    if (c.isEmpty) continue;
    if (domain == c || domain.endsWith('.$c')) return true;
  }
  return false;
}

/// True when a user intending to be a teen must be transferred to Adult.
bool teenRequiresAdultTransfer({
  required bool intendsTeen,
  required String? email,
}) => intendsTeen && !isSchoolEmail(email);

const String teenSchoolEmailTransferTitle = 'Switched to an Adult account';

const String teenSchoolEmailTransferMessage =
    'Teen accounts require a school email. Your personal email was '
    'automatically switched to an Adult account. If you are a teen, sign out '
    'and log in with your school email.';
