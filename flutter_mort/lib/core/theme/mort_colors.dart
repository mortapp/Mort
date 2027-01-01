import 'package:flutter/material.dart';

/// MORT monochrome palette: space black, graphite, silver, white, and a
/// restrained cool-blue signal accent.
class MortColors {
  const MortColors._();

  // -- Black family --
  // Darkened one notch below the original Rose Gold 2.0 pass so God Black
  // reads as the dominant surface across more of the app, not just the
  // deepest corner of the gradient.
  static const godBlack = Color(0xFF030507);
  static const black = Color(0xFF0A0D11);
  static const softBlack = Color(0xFF10141A);
  static const raisedBlack = Color(0xFF151B22);

  // -- White family --
  static const white = Color(0xFFF4F7FB);
  static const godWhite = Color(0xFFF4F7FB);
  static const softWhite = Color(0xFFDCE2E8);

  // -- Silver family --
  static const silver = Color(0xFFB8C1CB);
  static const silverBright = Color(0xFFE7EDF3);
  static const silverDark = Color(0xFF89939F);

  // Compatibility aliases retained while feature screens migrate to the
  // canonical monochrome names.
  static const roseGold = silver;
  static const roseGoldDeep = silverDark;
  static const roseGoldBright = silverBright;
  static const roseGoldHighlight = white;
  static const roseGoldShadow = Color(0xFF3B4652);
  static const roseGoldVeryDark = black;
  static const roseGoldLight = silverBright;
  static const roseGoldDark = silverDark;
  static const roseGoldMid = silver;
  static const neon = accent;
  static const neonDeep = lightBlueDeep;

  // -- Baby Blue family (supporting identity color) --
  static const babyBlue = Color(0xFFA7DFFF);
  static const babyBlueDeep = Color(0xFF75C7F7);
  static const babyBlueSoft = Color(0xFFD3F0FF);

  // Cool blue is reserved for information, safety, location, and verified
  // system state.
  static const lightBlue = babyBlueDeep;
  static const lightBlueSoft = babyBlueSoft;
  static const lightBlueDeep = Color(0xFF16384B);
  static const safetyBlue = lightBlue;

  // Legacy aliases kept source-compatible while feature surfaces migrate.
  static const godPink = silverBright;
  static const godPinkSoft = silver;
  static const godPinkDeep = silverDark;

  // -- Background / surface aliases used throughout the app --
  static const bg = godBlack;
  static const bgSecondary = black;
  static const bgElevated = raisedBlack;
  static const card = softBlack;
  static const cardAlt = raisedBlack;
  static const glass = Color(0xCC10141A);
  static const glassPressed = Color(0xE01A222B);
  static const line = Color(0xFF27303A);
  static const lineStrong = Color(0xFF3A4652);

  // -- Text --
  static const text = godWhite;
  static const textSoft = softWhite;
  static const textMuted = silverDark;
  static const textDisabled = Color(0xFF52565E);

  // -- Semantic states --
  static const success = Color(0xFF35B779);
  static const successDeep = Color(0xFF1E7A50);
  static const successSoft = Color(0xFF85D9B1);
  static const warning = Color(0xFFD59A42);
  static const danger = Color(0xFFD44A5C);
  static const dangerDeep = Color(0xFF912E3B);

  // -- Payment-specific semantic tokens (approved Rork mapping) --
  // Keep the MORT V7 palette intact while exposing the dedicated Payment OS
  // color names required by the approved UI authority.
  static const paymentSuccess = Color(0xFF46C483);
  static const paymentSuccessDeep = Color(0xFF2E8F62);
  static const paymentWarning = Color(0xFFD9A94F);
  static const paymentDanger = Color(0xFFE5605E);
  static const paymentDangerDeep = Color(0xFFB64645);
  static const paymentInfo = Color(0xFF8FB4D9);
  static const paymentInfoSoft = Color(0xFFC5D9ED);
  static const paymentInfoDeep = Color(0xFF5E7EAB);

  static const receiptPaper = Color(0xFFF3F0E7);
  static const receiptInk = Color(0xFF191D22);
  static const receiptMutedInk = Color(0xFF4E5560);
  static const receiptRule = Color(0xFFC9C3B2);
  static const receiptEdge = Color(0xFFDDD8C9);

  static const paymentSilverHigh = Color(0xFFE9EEF4);
  static const paymentSilverMid = Color(0xFFC4CDD7);
  static const paymentSilverLow = Color(0xFF9BA6B2);
  static const paymentOnSilver = Color(0xFF0B0E13);
  static const paymentSilverCta = paymentSilverHigh;
  static const paymentSilverCtaBright = paymentSilverHigh;
  static const paymentSilverCtaDeep = paymentSilverLow;

  static const premium = accent;

  // -- Canonical gradients --
  // Neutral metallic silver used by legacy gradient call sites.
  static const metallicGradient = <Color>[
    silverDark,
    silver,
    silverBright,
    white,
    silverBright,
    silver,
    silverDark,
  ];

  static const darkRoseGoldGradient = <Color>[
    godBlack,
    roseGoldShadow,
    roseGold,
  ];

  static const backgroundGradient = <Color>[godBlack, black, softBlack];

  static const silverMetallicGradient = <Color>[
    silverDark,
    silverBright,
    silver,
    silverDark,
  ];

  static const babyBlueGradient = <Color>[babyBlueDeep, babyBlue, babyBlueSoft];

  static const godPinkGradient = <Color>[black, silver, white];

  static const signatureGradient = <Color>[silverDark, silverBright, accent];

  static const accent = Color(0xFFDCE7F2);
}

/// Theme-aware MORT surfaces. Feature code can continue using the legacy
/// static colors while shared navigation, cards, fields, and headers migrate
/// to a coherent light-first palette.
@immutable
class MortAdaptivePalette extends ThemeExtension<MortAdaptivePalette> {
  const MortAdaptivePalette({
    required this.isDark,
    required this.background,
    required this.backgroundSecondary,
    required this.surface,
    required this.surfaceRaised,
    required this.surfaceSoft,
    required this.glass,
    required this.glassPressed,
    required this.border,
    required this.borderStrong,
    required this.text,
    required this.textSoft,
    required this.textMuted,
    required this.silver,
    required this.silverBright,
    required this.primary,
    required this.onPrimary,
    required this.navigationSurface,
    required this.navigationIndicator,
    required this.icon,
    required this.star,
    required this.infoSurface,
    required this.infoText,
  });

  static const light = MortAdaptivePalette(
    isDark: false,
    background: Color(0xFFF6F6F4),
    backgroundSecondary: Color(0xFFEEF0F1),
    surface: Color(0xFFFFFFFF),
    surfaceRaised: Color(0xFFFFFFFF),
    surfaceSoft: Color(0xFFF1F2F3),
    glass: Color(0xFFF9FAFA),
    glassPressed: Color(0xFFE9EBED),
    border: Color(0xFFDDE1E4),
    borderStrong: Color(0xFFC3C9CE),
    text: Color(0xFF15181B),
    textSoft: Color(0xFF40464D),
    textMuted: Color(0xFF70777F),
    silver: Color(0xFF78818A),
    silverBright: Color(0xFFD4D9DE),
    primary: Color(0xFF191D21),
    onPrimary: Color(0xFFFFFFFF),
    navigationSurface: Color(0xF8FFFFFF),
    navigationIndicator: Color(0xFFE7EAEC),
    icon: Color(0xFF4D555D),
    star: Color(0xFFB7BEC4),
    infoSurface: Color(0xFFF0F2F4),
    infoText: Color(0xFF414951),
  );

  static const dark = MortAdaptivePalette(
    isDark: true,
    background: Color(0xFF030507),
    backgroundSecondary: Color(0xFF0A0D11),
    surface: Color(0xFF10141A),
    surfaceRaised: Color(0xFF151B22),
    surfaceSoft: Color(0xFF12171D),
    glass: Color(0xCC10141A),
    glassPressed: Color(0xE01A222B),
    border: Color(0xFF27303A),
    borderStrong: Color(0xFF3A4652),
    text: Color(0xFFF4F7FB),
    textSoft: Color(0xFFDCE2E8),
    textMuted: Color(0xFF89939F),
    silver: Color(0xFFB8C1CB),
    silverBright: Color(0xFFE7EDF3),
    primary: Color(0xFFE7EDF3),
    onPrimary: Color(0xFF030507),
    navigationSurface: Color(0xF0151B22),
    navigationIndicator: Color(0xFF28303A),
    icon: Color(0xFFDCE2E8),
    star: Color(0xFFC4CDD7),
    infoSurface: Color(0xFF1C242C),
    infoText: Color(0xFFDCE2E8),
  );

  final bool isDark;
  final Color background;
  final Color backgroundSecondary;
  final Color surface;
  final Color surfaceRaised;
  final Color surfaceSoft;
  final Color glass;
  final Color glassPressed;
  final Color border;
  final Color borderStrong;
  final Color text;
  final Color textSoft;
  final Color textMuted;
  final Color silver;
  final Color silverBright;
  final Color primary;
  final Color onPrimary;
  final Color navigationSurface;
  final Color navigationIndicator;
  final Color icon;
  final Color star;
  final Color infoSurface;
  final Color infoText;

  static MortAdaptivePalette of(BuildContext context) {
    return Theme.of(context).extension<MortAdaptivePalette>() ??
        (Theme.of(context).brightness == Brightness.dark ? dark : light);
  }

  @override
  MortAdaptivePalette copyWith({
    bool? isDark,
    Color? background,
    Color? backgroundSecondary,
    Color? surface,
    Color? surfaceRaised,
    Color? surfaceSoft,
    Color? glass,
    Color? glassPressed,
    Color? border,
    Color? borderStrong,
    Color? text,
    Color? textSoft,
    Color? textMuted,
    Color? silver,
    Color? silverBright,
    Color? primary,
    Color? onPrimary,
    Color? navigationSurface,
    Color? navigationIndicator,
    Color? icon,
    Color? star,
    Color? infoSurface,
    Color? infoText,
  }) => MortAdaptivePalette(
    isDark: isDark ?? this.isDark,
    background: background ?? this.background,
    backgroundSecondary: backgroundSecondary ?? this.backgroundSecondary,
    surface: surface ?? this.surface,
    surfaceRaised: surfaceRaised ?? this.surfaceRaised,
    surfaceSoft: surfaceSoft ?? this.surfaceSoft,
    glass: glass ?? this.glass,
    glassPressed: glassPressed ?? this.glassPressed,
    border: border ?? this.border,
    borderStrong: borderStrong ?? this.borderStrong,
    text: text ?? this.text,
    textSoft: textSoft ?? this.textSoft,
    textMuted: textMuted ?? this.textMuted,
    silver: silver ?? this.silver,
    silverBright: silverBright ?? this.silverBright,
    primary: primary ?? this.primary,
    onPrimary: onPrimary ?? this.onPrimary,
    navigationSurface: navigationSurface ?? this.navigationSurface,
    navigationIndicator: navigationIndicator ?? this.navigationIndicator,
    icon: icon ?? this.icon,
    star: star ?? this.star,
    infoSurface: infoSurface ?? this.infoSurface,
    infoText: infoText ?? this.infoText,
  );

  @override
  MortAdaptivePalette lerp(
    covariant ThemeExtension<MortAdaptivePalette>? other,
    double t,
  ) {
    if (other is! MortAdaptivePalette) return this;
    return MortAdaptivePalette(
      isDark: t < 0.5 ? isDark : other.isDark,
      background: Color.lerp(background, other.background, t)!,
      backgroundSecondary: Color.lerp(
        backgroundSecondary,
        other.backgroundSecondary,
        t,
      )!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceRaised: Color.lerp(surfaceRaised, other.surfaceRaised, t)!,
      surfaceSoft: Color.lerp(surfaceSoft, other.surfaceSoft, t)!,
      glass: Color.lerp(glass, other.glass, t)!,
      glassPressed: Color.lerp(glassPressed, other.glassPressed, t)!,
      border: Color.lerp(border, other.border, t)!,
      borderStrong: Color.lerp(borderStrong, other.borderStrong, t)!,
      text: Color.lerp(text, other.text, t)!,
      textSoft: Color.lerp(textSoft, other.textSoft, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      silver: Color.lerp(silver, other.silver, t)!,
      silverBright: Color.lerp(silverBright, other.silverBright, t)!,
      primary: Color.lerp(primary, other.primary, t)!,
      onPrimary: Color.lerp(onPrimary, other.onPrimary, t)!,
      navigationSurface: Color.lerp(
        navigationSurface,
        other.navigationSurface,
        t,
      )!,
      navigationIndicator: Color.lerp(
        navigationIndicator,
        other.navigationIndicator,
        t,
      )!,
      icon: Color.lerp(icon, other.icon, t)!,
      star: Color.lerp(star, other.star, t)!,
      infoSurface: Color.lerp(infoSurface, other.infoSurface, t)!,
      infoText: Color.lerp(infoText, other.infoText, t)!,
    );
  }
}
