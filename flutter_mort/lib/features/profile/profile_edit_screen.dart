import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/user_facing_error.dart';
import '../../core/theme/mort_spacing.dart';
import '../../core/widgets/mort_widgets.dart';
import '../../data/models/profile.dart';
import '../../data/repositories/providers.dart';
import 'profile_avatar_widgets.dart';

/// Edits only the public-safe profile fields accepted by `update_my_profile`.
/// Role, date of birth, username, and eligibility fields stay read-only.
class ProfileEditScreen extends ConsumerStatefulWidget {
  const ProfileEditScreen({super.key});

  @override
  ConsumerState<ProfileEditScreen> createState() => _ProfileEditScreenState();
}

class _ProfileEditScreenState extends ConsumerState<ProfileEditScreen> {
  final _name = TextEditingController();
  final _bio = TextEditingController();
  final _availability = TextEditingController();
  final _area = TextEditingController();
  final _categories = TextEditingController();
  bool _loaded = false;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _bio.dispose();
    _availability.dispose();
    _area.dispose();
    _categories.dispose();
    super.dispose();
  }

  void _hydrate(Profile profile) {
    if (_loaded) return;
    _name.text = profile.displayName ?? '';
    _bio.text = profile.bio ?? '';
    _availability.text = profile.availability ?? '';
    _area.text = profile.approximateArea ?? '';
    _categories.text = profile.preferredJobCategories.join(', ');
    _loaded = true;
  }

  Future<void> _save(Profile profile) async {
    if (_busy) return;
    final name = _name.text.trim();
    if (name.isEmpty || name.length > 80) {
      MortToast.show(context, 'Enter a display name of 1 to 80 characters.');
      return;
    }
    final categories = _categories.text
        .split(',')
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
    setState(() => _busy = true);
    try {
      await ref.read(profileRepositoryProvider).updateMyProfile({
        'display_name': name,
        'bio': _bio.text.trim(),
        'availability': _availability.text.trim(),
        'approximate_area': _area.text.trim(),
        'preferred_job_categories': categories,
      }, expectedUpdatedAt: profile.updatedAt);
      ref.invalidate(currentProfileProvider);
      if (!mounted) return;
      MortToast.show(context, 'Profile saved.');
    } catch (error) {
      if (mounted) MortToast.show(context, userFacingError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final profileAsync = ref.watch(currentProfileProvider);
    return profileAsync.when(
      loading: () => const MortScreen(
        children: [
          MortHeader(eyebrow: 'Account', title: 'Profile details'),
          MortSkeletonCard(),
        ],
      ),
      error: (error, _) => MortScreen(
        children: [
          const MortHeader(eyebrow: 'Account', title: 'Profile details'),
          MortErrorState(
            title: 'Profile unavailable',
            message: userFacingError(error),
            action: MortButton(
              label: 'Retry',
              icon: Icons.refresh,
              onPressed: () => ref.invalidate(currentProfileProvider),
            ),
          ),
        ],
      ),
      data: (profile) {
        if (profile == null) {
          return const MortScreen(
            children: [
              MortHeader(eyebrow: 'Account', title: 'Profile details'),
              MortErrorState(
                title: 'Profile unavailable',
                message: 'Sign in again to edit your profile.',
              ),
            ],
          );
        }
        _hydrate(profile);
        return MortScreen(
          children: [
            const MortHeader(
              eyebrow: 'Account',
              title: 'Profile details',
              subtitle:
                  'Update your public name, bio, availability, general area, interests, and profile picture.',
            ),
            ProfileAvatarEditor(profile: profile),
            const SizedBox(height: MortSpacing.md),
            MortTextField(label: 'Display name', controller: _name),
            const SizedBox(height: MortSpacing.sm),
            MortTextField(label: 'Bio', controller: _bio),
            const SizedBox(height: MortSpacing.sm),
            MortTextField(label: 'Availability', controller: _availability),
            const SizedBox(height: MortSpacing.sm),
            MortTextField(
              label: 'General area',
              controller: _area,
              hint: 'City or neighborhood only. Do not enter an exact address.',
            ),
            const SizedBox(height: MortSpacing.sm),
            MortTextField(
              label: 'Interests',
              controller: _categories,
              hint: 'Comma-separated job categories',
            ),
            const SizedBox(height: MortSpacing.md),
            MortButton(
              label: 'Save profile',
              icon: Icons.save_outlined,
              busy: _busy,
              onPressed: _busy ? null : () => _save(profile),
            ),
          ],
        );
      },
    );
  }
}
