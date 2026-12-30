import 'package:flutter_mort/core/errors/mort_error.dart';
import 'package:flutter_mort/core/routing/route_access.dart';
import 'package:flutter_mort/data/models/profile.dart';
import 'package:flutter_mort/data/repositories/guardian_repository.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('bare guardian invite UUID is treated as a completed link', () {
    expect(
      GuardianRepository.parseGuardianInviteAcceptResponse(
        '11111111-1111-4111-8111-111111111111',
      ),
      {'ok': true, 'link_id': '11111111-1111-4111-8111-111111111111'},
    );
  });

  test('structured guardian invite success keeps the link id', () {
    expect(
      GuardianRepository.parseGuardianInviteAcceptResponse({
        'ok': true,
        'link_id': '22222222-2222-4222-8222-222222222222',
      }),
      {'ok': true, 'link_id': '22222222-2222-4222-8222-222222222222'},
    );
  });

  test('structured guardian invite rejection is not treated as success', () {
    expect(
      () => GuardianRepository.parseGuardianInviteAcceptResponse({
        'ok': false,
        'code': 'guardian_invite_invalid_or_expired',
      }),
      throwsA(isA<MortCodedError>()),
    );
  });

  test('role prefixes resolve to the matching account role', () {
    expect(requiredRoleForPath('/teen/jobs'), UserRole.teen);
    expect(requiredRoleForPath('/adult/home'), UserRole.adult);
    expect(requiredRoleForPath('/guardian/approvals'), UserRole.guardian);
    expect(requiredRoleForPath('/admin/reports'), UserRole.admin);
    expect(requiredRoleForPath('/financial'), UserRole.teen);
    expect(requiredRoleForPath('/messages'), isNull);
    expect(requiredRoleForPath('/settings'), isNull);
  });
}
