import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_mort/core/security/verification_intake_policy.dart';

void main() {
  group('canCollectVerificationDocuments', () {
    test('legacy runtime flag alone cannot enable document collection', () {
      expect(
        canCollectVerificationDocuments({
          'real_document_collection': true,
          'maintenance_mode': false,
        }),
        isFalse,
      );
    });

    test('explicit false second approval keeps document collection disabled', () {
      expect(
        canCollectVerificationDocuments({
          'real_document_collection': true,
          'verification_intake_approved': false,
          'maintenance_mode': false,
        }),
        isFalse,
      );
    });

    test('approval cannot override the legacy document collection switch', () {
      expect(
        canCollectVerificationDocuments({
          'real_document_collection': false,
          'verification_intake_approved': true,
          'maintenance_mode': false,
        }),
        isFalse,
      );
    });

    test('maintenance mode always closes document collection', () {
      expect(
        canCollectVerificationDocuments({
          'real_document_collection': true,
          'verification_intake_approved': true,
          'maintenance_mode': true,
        }),
        isFalse,
      );
    });

    test('collection is available only with both switches and no maintenance', () {
      expect(
        canCollectVerificationDocuments({
          'real_document_collection': true,
          'verification_intake_approved': true,
          'maintenance_mode': false,
        }),
        isTrue,
      );
    });

    test('truthy non-boolean values do not enable document collection', () {
      expect(
        canCollectVerificationDocuments({
          'real_document_collection': 'true',
          'verification_intake_approved': 1,
          'maintenance_mode': false,
        }),
        isFalse,
      );
    });
  });
}
