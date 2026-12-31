import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/models/profile.dart';
import '../../data/repositories/providers.dart';
import '../auth/school_email_policy.dart';
import '../utils/date_of_birth.dart';
import '../theme/mort_colors.dart';
import '../theme/mort_spacing.dart';
import '../widgets/mort_widgets.dart';

/// Server policy status for the signed-in account. Null when unavailable.
final teenEmailPolicyProvider = FutureProvider<Map<String, dynamic>?>((
  ref,
) async {
  ref.watch(authStateProvider);
  final profile = await ref.watch(currentProfileProvider.future);
  if (profile == null) return null;
  return ref.watch(profileRepositoryProvider).getTeenEmailPolicy();
});

/// True when this account was automatically transferred from Teen to Adult
/// because it does not use a school email.
final teenTransferredToAdultProvider = Provider<bool>((ref) {
  final profile = ref.watch(currentProfileProvider).value;
  if (profile == null || profile.role != UserRole.adult) return false;
  final email = ref.watch(authRepositoryProvider).currentUser?.email;
  final policy = ref.watch(teenEmailPolicyProvider).value;
  if (policy != null && policy['ok'] == true) {
    return policy['transferred_to_adult'] == true;
  }
  // Fallback before the policy RPC is deployed: an under-18 Adult account
  // with a non-school email can only exist through the transfer.
  final dob = profile.dob;
  if (dob == null || isSchoolEmail(email)) return false;
  final age = DateOfBirthParser.ageOn(dob, DateTime.now());
  return age >= 13 && age < 18;
});

/// Wraps signed-in screens and shows the dark-premium transfer notice when a
/// personal-email teen was automatically switched to an Adult account.
class TeenSchoolEmailTransferGate extends ConsumerStatefulWidget {
  const TeenSchoolEmailTransferGate({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<TeenSchoolEmailTransferGate> createState() =>
      _TeenSchoolEmailTransferGateState();
}

class _TeenSchoolEmailTransferGateState
    extends ConsumerState<TeenSchoolEmailTransferGate> {
  bool _dismissed = false;

  Future<void> _signOutForSchoolEmail() async {
    try {
      await ref.read(authRepositoryProvider).signOut();
    } catch (_) {
      // Still route to sign-in.
    }
    if (mounted) context.go('/auth/sign-in');
  }

  @override
  Widget build(BuildContext context) {
    final transferred = ref.watch(teenTransferredToAdultProvider);
    if (!transferred || _dismissed) return widget.child;
    return Column(
      children: [
        SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.all(MortSpacing.md),
            child: Semantics(
              container: true,
              liveRegion: true,
              child: MortCard(
                key: const ValueKey('teen-school-email-adult-transfer-banner'),
                color: MortColors.warning.withValues(alpha: 0.12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.school_outlined,
                          color: MortColors.warning,
                        ),
                        const SizedBox(width: MortSpacing.sm),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                teenSchoolEmailTransferTitle,
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              const SizedBox(height: MortSpacing.xs),
                              Text(
                                teenSchoolEmailTransferMessage,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: MortSpacing.sm),
                    Wrap(
                      spacing: MortSpacing.sm,
                      runSpacing: MortSpacing.xs,
                      children: [
                        MortSecondaryButton(
                          label: 'Sign out and use my school email',
                          icon: Icons.logout_rounded,
                          onPressed: _signOutForSchoolEmail,
                        ),
                        TextButton(
                          onPressed: () => setState(() => _dismissed = true),
                          child: const Text('Continue as Adult'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Expanded(child: widget.child),
      ],
    );
  }
}
