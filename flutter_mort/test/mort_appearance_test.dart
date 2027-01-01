import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_mort/core/preferences/mort_experience_preferences.dart';
import 'package:flutter_mort/core/theme/mort_colors.dart';
import 'package:flutter_mort/core/theme/mort_theme.dart';
import 'package:flutter_mort/core/widgets/mort_space_background.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('MORT provides distinct light-first and dark palettes', () {
    expect(MortTheme.light().brightness, Brightness.light);
    expect(MortTheme.dark().brightness, Brightness.dark);
    expect(
      MortTheme.light().extension<MortAdaptivePalette>()?.isDark,
      isFalse,
    );
    expect(
      MortTheme.dark().extension<MortAdaptivePalette>()?.isDark,
      isTrue,
    );
    expect(
      MortAdaptivePalette.light.background,
      isNot(MortAdaptivePalette.dark.background),
    );
    expect(
      MortAdaptivePalette.light.text,
      isNot(MortAdaptivePalette.dark.text),
    );
  });

  test('space background painter is quiet in light mode', () {
    final light = MortSpacePainter(
      seed: 12,
      palette: MortAdaptivePalette.light,
    );
    final dark = MortSpacePainter(
      seed: 12,
      palette: MortAdaptivePalette.dark,
    );

    expect(light.palette.isDark, isFalse);
    expect(dark.palette.isDark, isTrue);
  });

  test('appearance preference defaults to light and persists', () async {
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final initial = await container.read(
      mortExperiencePreferencesProvider.future,
    );
    expect(initial.appearanceMode, MortAppearanceMode.light);

    await container
        .read(mortExperiencePreferencesProvider.notifier)
        .setAppearanceMode(MortAppearanceMode.dark);

    final updated = container
        .read(mortExperiencePreferencesProvider)
        .requireValue;
    expect(updated.appearanceMode, MortAppearanceMode.dark);

    final saved = await SharedPreferences.getInstance();
    expect(saved.getString('mort.preference.appearance_mode'), 'dark');
  });

  testWidgets('light theme surface and text resolve to readable tokens', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: MortTheme.light(),
        home: Builder(
          builder: (context) {
            final palette = MortAdaptivePalette.of(context);
            return Scaffold(
              body: ColoredBox(
                color: palette.background,
                child: Text(
                  'MORT',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            );
          },
        ),
      ),
    );

    final palette = MortAdaptivePalette.of(
      tester.element(find.text('MORT')),
    );
    expect(palette.background, MortAdaptivePalette.light.background);
    expect(palette.text, MortAdaptivePalette.light.text);
    expect(tester.takeException(), isNull);
  });
}
