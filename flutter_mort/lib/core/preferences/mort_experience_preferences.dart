import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum MortAppearanceMode {
  light,
  dark,
  system;

  ThemeMode get themeMode => switch (this) {
    MortAppearanceMode.light => ThemeMode.light,
    MortAppearanceMode.dark => ThemeMode.dark,
    MortAppearanceMode.system => ThemeMode.system,
  };

  static MortAppearanceMode fromPreference(String? value) {
    return MortAppearanceMode.values.firstWhere(
      (mode) => mode.name == value,
      orElse: () => MortAppearanceMode.light,
    );
  }
}

class MortExperiencePreferences {
  const MortExperiencePreferences({
    this.appearanceMode = MortAppearanceMode.light,
    this.reducedMotion = false,
    this.reducedTransparency = false,
    this.highContrast = false,
    this.hapticsEnabled = true,
  });

  final MortAppearanceMode appearanceMode;

  final bool reducedMotion;
  final bool reducedTransparency;
  final bool highContrast;
  final bool hapticsEnabled;

  MortExperiencePreferences copyWith({
    MortAppearanceMode? appearanceMode,
    bool? reducedMotion,
    bool? reducedTransparency,
    bool? highContrast,
    bool? hapticsEnabled,
  }) => MortExperiencePreferences(
    appearanceMode: appearanceMode ?? this.appearanceMode,
    reducedMotion: reducedMotion ?? this.reducedMotion,
    reducedTransparency: reducedTransparency ?? this.reducedTransparency,
    highContrast: highContrast ?? this.highContrast,
    hapticsEnabled: hapticsEnabled ?? this.hapticsEnabled,
  );
}

class MortExperiencePreferencesController
    extends AsyncNotifier<MortExperiencePreferences> {
  static const _reducedMotionKey = 'mort.preference.reduced_motion';
  static const _reducedTransparencyKey = 'mort.preference.reduced_transparency';
  static const _highContrastKey = 'mort.preference.high_contrast';
  static const _hapticsEnabledKey = 'mort.preference.haptics_enabled';
  static const _appearanceModeKey = 'mort.preference.appearance_mode';

  @override
  Future<MortExperiencePreferences> build() async {
    final preferences = await SharedPreferences.getInstance();
    return MortExperiencePreferences(
      appearanceMode: MortAppearanceMode.fromPreference(
        preferences.getString(_appearanceModeKey),
      ),
      reducedMotion: preferences.getBool(_reducedMotionKey) ?? false,
      reducedTransparency:
          preferences.getBool(_reducedTransparencyKey) ?? false,
      highContrast: preferences.getBool(_highContrastKey) ?? false,
      hapticsEnabled: preferences.getBool(_hapticsEnabledKey) ?? true,
    );
  }

  Future<void> setAppearanceMode(MortAppearanceMode value) async {
    final current = state.value ?? const MortExperiencePreferences();
    final next = current.copyWith(appearanceMode: value);
    state = AsyncData(next);
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved = await preferences.setString(_appearanceModeKey, value.name);
      if (!saved) throw StateError('Appearance preference was not saved.');
    } catch (_) {
      state = AsyncData(current);
      rethrow;
    }
  }

  Future<void> setReducedMotion(bool value) => _save(
    key: _reducedMotionKey,
    value: value,
    update: (current) => current.copyWith(reducedMotion: value),
  );

  Future<void> setReducedTransparency(bool value) => _save(
    key: _reducedTransparencyKey,
    value: value,
    update: (current) => current.copyWith(reducedTransparency: value),
  );

  Future<void> setHighContrast(bool value) => _save(
    key: _highContrastKey,
    value: value,
    update: (current) => current.copyWith(highContrast: value),
  );

  Future<void> setHapticsEnabled(bool value) => _save(
    key: _hapticsEnabledKey,
    value: value,
    update: (current) => current.copyWith(hapticsEnabled: value),
  );

  Future<void> applyOnboardingPreferences({
    required bool reducedMotion,
    required bool highContrast,
  }) async {
    await setReducedMotion(reducedMotion);
    await setHighContrast(highContrast);
  }

  Future<void> _save({
    required String key,
    required bool value,
    required MortExperiencePreferences Function(
      MortExperiencePreferences current,
    )
    update,
  }) async {
    final current = state.value ?? const MortExperiencePreferences();
    final next = update(current);
    state = AsyncData(next);
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved = await preferences.setBool(key, value);
      if (!saved) throw StateError('Preference was not saved.');
    } catch (_) {
      state = AsyncData(current);
      rethrow;
    }
  }
}

final mortExperiencePreferencesProvider =
    AsyncNotifierProvider<
      MortExperiencePreferencesController,
      MortExperiencePreferences
    >(MortExperiencePreferencesController.new);

class MortExperiencePreferencesScope extends InheritedWidget {
  const MortExperiencePreferencesScope({
    super.key,
    required this.preferences,
    required super.child,
  });

  final MortExperiencePreferences preferences;

  static MortExperiencePreferences of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<MortExperiencePreferencesScope>()
          ?.preferences ??
      const MortExperiencePreferences();

  @override
  bool updateShouldNotify(MortExperiencePreferencesScope oldWidget) =>
      preferences != oldWidget.preferences;
}

class MortHaptics {
  const MortHaptics._();

  static Future<void> selectionClick(BuildContext context) async {
    if (MortExperiencePreferencesScope.of(context).hapticsEnabled) {
      await HapticFeedback.selectionClick();
    }
  }

  static Future<void> success(BuildContext context) async {
    if (MortExperiencePreferencesScope.of(context).hapticsEnabled) {
      await HapticFeedback.mediumImpact();
    }
  }

  static Future<void> warning(BuildContext context) async {
    if (MortExperiencePreferencesScope.of(context).hapticsEnabled) {
      await HapticFeedback.vibrate();
    }
  }
}
