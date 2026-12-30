import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'tokens.dart';

/// Themes shipped with the app. The teal one is the original look; the
/// Catppuccin flavours and OLED match Legacy Calendar's palette, and the two
/// adaptive themes take their accents from the phone's wallpaper where the
/// platform supports it — Adaptive also follows its light/dark setting, while
/// OLED Adaptive stays pure black.
enum AppThemeId {
  teal,
  oled,
  oledAdaptive,
  catppuccinMocha,
  catppuccinMacchiato,
  catppuccinFrappe,
  catppuccinLatte,
  adaptive,
}

/// Colours used to draw the theme's swatch in the picker.
class AppThemePreview {
  const AppThemePreview({
    required this.canvas,
    required this.raised,
    required this.accent,
    required this.text,
  });

  final Color canvas;
  final Color raised;
  final Color accent;
  final Color text;
}

class AppTheme {
  const AppTheme({
    required this.id,
    required this.label,
    required this.description,
    required this.brightness,
    this._preview,
  });

  final AppThemeId id;

  /// Short name shown on the pill in the appearance settings.
  final String label;

  /// Full name used in accessibility labels and descriptions.
  final String description;

  /// The brightness of the fixed palette; adaptive themes ignore this and
  /// follow the platform.
  final Brightness brightness;
  final AppThemePreview? _preview;

  /// The swatch in the picker: read off the theme's own scheme so a palette
  /// edit and its swatch cannot disagree. Adaptive, which has two faces,
  /// supplies its own.
  AppThemePreview get preview {
    final given = _preview;
    if (given != null) return given;
    final scheme = schemeFor(id, brightness);
    return AppThemePreview(
      canvas: scheme.surface,
      raised: scheme.surfaceContainer,
      accent: scheme.primary,
      text: scheme.onSurface,
    );
  }

  /// Whether the accents come from the phone's own palette (Material You)
  /// rather than the theme's fixed one.
  bool get usesSystemAccents =>
      id == AppThemeId.adaptive || id == AppThemeId.oledAdaptive;

  /// Whether the whole theme follows the platform's light/dark setting. The
  /// background stays pure black whatever the system says, so OLED Adaptive
  /// does not.
  bool get followsSystem => id == AppThemeId.adaptive;
}

const appThemes = <AppTheme>[
  AppTheme(
    id: AppThemeId.teal,
    label: 'Teal',
    description: 'The original Legacy Tracker look',
    brightness: Brightness.dark,
  ),
  AppTheme(
    id: AppThemeId.oled,
    label: 'OLED',
    description: 'Pure black for OLED screens',
    brightness: Brightness.dark,
  ),
  AppTheme(
    id: AppThemeId.oledAdaptive,
    label: 'OLED Adaptive',
    description: "Pure black with your phone's accents",
    brightness: Brightness.dark,
  ),
  AppTheme(
    id: AppThemeId.catppuccinMocha,
    label: 'Mocha',
    description: 'Catppuccin Mocha',
    brightness: Brightness.dark,
  ),
  AppTheme(
    id: AppThemeId.catppuccinMacchiato,
    label: 'Macchiato',
    description: 'Catppuccin Macchiato',
    brightness: Brightness.dark,
  ),
  AppTheme(
    id: AppThemeId.catppuccinFrappe,
    label: 'Frappé',
    description: 'Catppuccin Frappé',
    brightness: Brightness.dark,
  ),
  AppTheme(
    id: AppThemeId.catppuccinLatte,
    label: 'Latte',
    description: 'Catppuccin Latte',
    brightness: Brightness.light,
  ),
  AppTheme(
    id: AppThemeId.adaptive,
    label: 'Adaptive',
    description: 'Follows your phone',
    brightness: Brightness.dark,
    preview: AppThemePreview(
      canvas: Color(0xFF0E1513),
      raised: Color(0xFFEFF1F5),
      accent: Color(0xFF82D5C8),
      text: Color(0xFF4C4F69),
    ),
  ),
];

const defaultAppThemeId = AppThemeId.teal;

AppTheme appThemeFor(AppThemeId id) {
  return appThemes.firstWhere(
    (theme) => theme.id == id,
    orElse: () => appThemes.first,
  );
}

/// The scheme for a fixed palette. Adaptive themes need the platform's
/// brightness (and, when available, its dynamic colours), so callers resolve
/// those through [adaptiveScheme].
ColorScheme schemeFor(AppThemeId id, Brightness brightness) {
  switch (id) {
    case AppThemeId.teal:
    case AppThemeId.adaptive:
      return ColorScheme.fromSeed(
        seedColor: Colors.teal,
        brightness: brightness,
      );
    case AppThemeId.oled:
    case AppThemeId.oledAdaptive:
      // With nothing to adapt to, OLED Adaptive is just OLED; the app layers
      // the phone's accents over these surfaces in its DynamicColorBuilder.
      return _oledScheme();
    case AppThemeId.catppuccinMocha:
      return _catppuccinScheme(_CatppuccinPalette.mocha);
    case AppThemeId.catppuccinMacchiato:
      return _catppuccinScheme(_CatppuccinPalette.macchiato);
    case AppThemeId.catppuccinFrappe:
      return _catppuccinScheme(_CatppuccinPalette.frappe);
    case AppThemeId.catppuccinLatte:
      return _catppuccinScheme(_CatppuccinPalette.latte);
  }
}

/// The fallback for Adaptive when the platform has no dynamic colours.
ColorScheme adaptiveScheme(Brightness brightness) {
  return schemeFor(AppThemeId.adaptive, brightness);
}

ThemeData buildThemeFor(AppThemeId id) {
  final theme = appThemeFor(id);
  final scheme = schemeFor(id, theme.brightness);
  return buildAppTheme(scheme);
}

extension AppControlColors on ColorScheme {
  /// Saturated fill for selected controls and primary buttons.
  Color get primaryAction => _blackLabelFill(primary);

  /// Lower-chroma fill for tonal buttons, with the same black foreground.
  Color get secondaryAction => _blackLabelFill(
    brightness == Brightness.light
        ? secondaryContainer
        : Color.lerp(secondary, surface, 0.18)!,
  );
}

// Lighten a dark accent only as far as necessary for 4.5:1 against black.
Color _blackLabelFill(Color color) {
  const minimumLuminance = 0.175;
  if (color.computeLuminance() >= minimumLuminance) return color;
  var low = 0.0;
  var high = 1.0;
  for (var i = 0; i < 10; i++) {
    final midpoint = (low + high) / 2;
    if (Color.lerp(color, Colors.white, midpoint)!.computeLuminance() <
        minimumLuminance) {
      low = midpoint;
    } else {
      high = midpoint;
    }
  }
  return Color.lerp(color, Colors.white, high)!;
}

/// Tonal and regular filled buttons share a Flutter theme. Apply this style to
/// tonal actions so they keep their own lower-emphasis fill.
ButtonStyle tonalActionStyle(ColorScheme scheme) => FilledButton.styleFrom(
  backgroundColor: scheme.secondaryAction,
  foregroundColor: Colors.black,
);

/// A low raised surface that settles into the background while pressed.
final raisedActionStyle = ButtonStyle(
  elevation: WidgetStateProperty.resolveWith(
    (states) =>
        states.contains(WidgetState.disabled) ||
            states.contains(WidgetState.pressed)
        ? 0
        : 2,
  ),
  shadowColor: const WidgetStatePropertyAll(Colors.black),
  surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
  backgroundBuilder: (context, states, child) {
    if (states.contains(WidgetState.disabled)) {
      return child ?? const SizedBox.shrink();
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: const StadiumBorder(),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.white.withValues(alpha: 0.26), Colors.transparent],
          stops: const [0, 0.68],
        ),
      ),
      child: child,
    );
  },
);

ThemeData buildAppTheme(ColorScheme scheme) {
  final dark = scheme.brightness == Brightness.dark;
  final primaryAction = scheme.primaryAction;
  const actionLabel = TextStyle(fontSize: 14, fontWeight: FontWeight.w700);
  WidgetStateProperty<Color?> selectionColor(Color selected, Color rest) =>
      WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) return null;
        return states.contains(WidgetState.selected) ? selected : rest;
      });
  WidgetStateColor pickerColor(Color selected, Color rest) =>
      WidgetStateColor.resolveWith(
        (states) => states.contains(WidgetState.selected) ? selected : rest,
      );
  final rounded16 = RoundedRectangleBorder(borderRadius: AppShape.lg);
  // The OLED themes have a pure-black canvas and only very subtle steps
  // above it; their raised greys carry the layering, no outlines needed.
  final pureBlack = scheme.surface == const Color(0xFF000000);
  final overlayStyle =
      (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: scheme.surface,
        systemNavigationBarIconBrightness: dark
            ? Brightness.light
            : Brightness.dark,
      );

  return ThemeData(
    useMaterial3: true,
    brightness: scheme.brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    canvasColor: scheme.surface,
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant,
      thickness: 1,
      space: 1,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      centerTitle: false,
      systemOverlayStyle: overlayStyle,
      // M3 titleLarge: 22/28.
      titleTextStyle: TextStyle(
        fontSize: 22,
        height: 28 / 22,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: scheme.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: AppShape.md),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: kNavigationBarHeight,
      // The people drawer paints itself with surfaceContainerLow too, so the
      // bar and the sheet read as one surface in every theme.
      backgroundColor: scheme.surfaceContainerLow,
      indicatorColor: primaryAction,
      surfaceTintColor: Colors.transparent,
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          color: states.contains(WidgetState.selected)
              ? Colors.black
              : scheme.onSurfaceVariant,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontSize: 12,
          fontWeight: states.contains(WidgetState.selected)
              ? FontWeight.w700
              : FontWeight.w500,
          color: states.contains(WidgetState.selected)
              ? scheme.onSurface
              : scheme.onSurfaceVariant,
        ),
      ),
    ),
    listTileTheme: ListTileThemeData(
      shape: rounded16,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      iconColor: scheme.onSurfaceVariant,
      textColor: scheme.onSurface,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHigh,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      prefixIconColor: scheme.onSurfaceVariant,
      suffixIconColor: scheme.onSurfaceVariant,
      hintStyle: TextStyle(color: scheme.onSurfaceVariant),
      labelStyle: TextStyle(color: scheme.onSurfaceVariant),
      border: OutlineInputBorder(
        borderRadius: AppShape.lg,
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: AppShape.lg,
        borderSide: BorderSide(color: scheme.primary, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: AppShape.lg,
        borderSide: BorderSide(color: scheme.error),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: primaryAction,
        foregroundColor: Colors.black,
        minimumSize: const Size.fromHeight(52),
        shape: const StadiumBorder(),
        textStyle: actionLabel,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: scheme.onSurface,
        shape: const StadiumBorder(),
        textStyle: actionLabel,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(textStyle: actionLabel),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: primaryAction,
      foregroundColor: Colors.black,
      extendedTextStyle: actionLabel,
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: selectionColor(
          primaryAction,
          scheme.surfaceContainerHighest,
        ),
        foregroundColor: selectionColor(Colors.black, scheme.onSurfaceVariant),
        textStyle: WidgetStateProperty.resolveWith(
          (states) => actionLabel.copyWith(
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w500,
          ),
        ),
        side: const WidgetStatePropertyAll(BorderSide.none),
        shape: const WidgetStatePropertyAll(StadiumBorder()),
      ),
    ),
    chipTheme: ChipThemeData(
      selectedColor: primaryAction,
      checkmarkColor: Colors.black,
      labelStyle: WidgetStateTextStyle.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return TextStyle(color: scheme.onSurface.withValues(alpha: 0.38));
        }
        return states.contains(WidgetState.selected)
            ? actionLabel.copyWith(color: Colors.black)
            : TextStyle(color: scheme.onSurface);
      }),
    ),
    timePickerTheme: TimePickerThemeData(
      hourMinuteColor: pickerColor(
        primaryAction,
        scheme.surfaceContainerHighest,
      ),
      hourMinuteTextColor: pickerColor(Colors.black, scheme.onSurface),
      dayPeriodColor: pickerColor(
        primaryAction,
        scheme.surfaceContainerHighest,
      ),
      dayPeriodTextColor: pickerColor(Colors.black, scheme.onSurfaceVariant),
      dialHandColor: primaryAction,
      dialTextColor: pickerColor(Colors.black, scheme.onSurface),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: AppShape.xl),
      // M3 headlineSmall: 24/32.
      titleTextStyle: TextStyle(
        fontSize: 24,
        height: 32 / 24,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      contentTextStyle: TextStyle(
        fontSize: 14,
        height: 1.4,
        color: scheme.onSurfaceVariant,
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      shape: rounded16,
      color: scheme.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      textStyle: TextStyle(fontSize: 14, color: scheme.onSurface),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: scheme.surfaceContainerLow,
      modalBarrierColor: Colors.black.withValues(alpha: dark ? 0.55 : 0.3),
      shape: const RoundedRectangleBorder(borderRadius: AppShape.sheetTop),
      showDragHandle: true,
      dragHandleColor: scheme.outlineVariant,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: scheme.inverseSurface,
      contentTextStyle: TextStyle(color: scheme.onInverseSurface),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: selectionColor(primaryAction, Colors.transparent),
      checkColor: selectionColor(Colors.black, Colors.black),
    ),
    radioTheme: RadioThemeData(
      fillColor: selectionColor(primaryAction, scheme.outline),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: selectionColor(Colors.black, scheme.outline),
      trackColor: selectionColor(
        primaryAction,
        pureBlack ? scheme.outline : scheme.surfaceContainerHighest,
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: scheme.primary),
  );
}

/// [base] with an OLED surface ramp pasted over it. The accents stay whatever
/// [base] was seeded with, which is what lets OLED Adaptive reuse the same
/// surfaces under the phone's own palette.
///
/// The ramp follows shadcn's dark theme: a true-black canvas with a short
/// neutral-zinc scale for elevated surfaces, separated by subtle steps in
/// lightness rather than outlines. The lowest levels stay #000000 so the bulk
/// of the panel is genuinely off; cards, fields and pills keep just enough
/// grey to read as raised.
///
/// Every grey is achromatic (R == G == B): the ramp was once lifted from the
/// teal palette and carried a green cast that showed through OLED Adaptive
/// even when the phone's accents were another hue.
ColorScheme oledSurfaces(ColorScheme base) {
  const black = Color(0xFF000000);
  const foreground = Color(0xFFF4F4F4);
  return base.copyWith(
    surface: black,
    surfaceDim: black,
    surfaceContainerLowest: black,
    surfaceContainerLow: black,
    // shadcn's zinc scale, neutralised: card / secondary / border tones.
    surfaceContainer: const Color(0xFF141414),
    surfaceContainerHigh: const Color(0xFF1F1F1F),
    surfaceContainerHighest: const Color(0xFF2A2A2A),
    surfaceBright: const Color(0xFF2A2A2A),
    onSurface: foreground,
    onSurfaceVariant: const Color(0xFFA1A1A1),
    outline: const Color(0xFF6E6E6E),
    outlineVariant: const Color(0xFF2E2E2E),
    inverseSurface: const Color(0xFF2A2A2A),
    onInverseSurface: foreground,
    surfaceTint: Colors.transparent,
    shadow: black,
    scrim: black,
  );
}

ColorScheme _oledScheme() {
  return oledSurfaces(
    ColorScheme.fromSeed(seedColor: Colors.teal, brightness: Brightness.dark),
  );
}

class _CatppuccinPalette {
  const _CatppuccinPalette({
    required this.isLight,
    required this.base,
    required this.mantle,
    required this.crust,
    required this.surface0,
    required this.surface1,
    required this.surface2,
    required this.overlay2,
    required this.subtext0,
    required this.text,
    required this.mauve,
    required this.red,
    required this.peach,
    required this.green,
    required this.lavender,
  });

  final bool isLight;
  final Color base;
  final Color mantle;
  final Color crust;
  final Color surface0;
  final Color surface1;
  final Color surface2;
  final Color overlay2;
  final Color subtext0;
  final Color text;
  final Color mauve;
  final Color red;
  final Color peach;
  final Color green;
  final Color lavender;

  Brightness get brightness => isLight ? Brightness.light : Brightness.dark;

  static const mocha = _CatppuccinPalette(
    isLight: false,
    base: Color(0xFF1E1E2E),
    mantle: Color(0xFF181825),
    crust: Color(0xFF11111B),
    surface0: Color(0xFF313244),
    surface1: Color(0xFF45475A),
    surface2: Color(0xFF585B70),
    overlay2: Color(0xFF9399B2),
    subtext0: Color(0xFFA6ADC8),
    text: Color(0xFFCDD6F4),
    mauve: Color(0xFFCBA6F7),
    red: Color(0xFFF38BA8),
    peach: Color(0xFFFAB387),
    green: Color(0xFFA6E3A1),
    lavender: Color(0xFFB4BEFE),
  );

  static const macchiato = _CatppuccinPalette(
    isLight: false,
    base: Color(0xFF24273A),
    mantle: Color(0xFF1E2030),
    crust: Color(0xFF181926),
    surface0: Color(0xFF363A4F),
    surface1: Color(0xFF494D64),
    surface2: Color(0xFF5B6078),
    overlay2: Color(0xFF939AB7),
    subtext0: Color(0xFFA5ADCB),
    text: Color(0xFFCAD3F5),
    mauve: Color(0xFFC6A0F6),
    red: Color(0xFFED8796),
    peach: Color(0xFFF5A97F),
    green: Color(0xFFA6DA95),
    lavender: Color(0xFFB7BDF8),
  );

  static const frappe = _CatppuccinPalette(
    isLight: false,
    base: Color(0xFF303446),
    mantle: Color(0xFF292C3C),
    crust: Color(0xFF232634),
    surface0: Color(0xFF414559),
    surface1: Color(0xFF51576D),
    surface2: Color(0xFF626880),
    overlay2: Color(0xFF949CBB),
    subtext0: Color(0xFFA5ADCE),
    text: Color(0xFFC6D0F5),
    mauve: Color(0xFFCA9EE6),
    red: Color(0xFFE78284),
    peach: Color(0xFFEF9F76),
    green: Color(0xFFA6D189),
    lavender: Color(0xFFBABBF1),
  );

  static const latte = _CatppuccinPalette(
    isLight: true,
    base: Color(0xFFEFF1F5),
    mantle: Color(0xFFE6E9EF),
    crust: Color(0xFFDCE0E8),
    surface0: Color(0xFFCCD0DA),
    surface1: Color(0xFFBCC0CC),
    surface2: Color(0xFFACB0BE),
    overlay2: Color(0xFF7C7F93),
    subtext0: Color(0xFF6C6F85),
    text: Color(0xFF4C4F69),
    mauve: Color(0xFF8839EF),
    red: Color(0xFFD20F39),
    peach: Color(0xFFFE640B),
    green: Color(0xFF40A02B),
    lavender: Color(0xFF7287FD),
  );
}

ColorScheme _catppuccinScheme(_CatppuccinPalette p) {
  final dark = !p.isLight;
  final onAccent = p.isLight ? p.base : p.crust;
  final primaryContainer = _blend(p.mauve, p.base, dark ? 0.24 : 0.16);
  // Secondary stays in the theme's own violet family (mauve softened toward
  // the muted overlay grey) instead of Catppuccin's teal, so counters, the
  // tab switchers and the pills built on it follow the theme like the primary
  // does. Latte's is pulled toward text to keep 4.5:1 under onSecondary.
  final softened = Color.lerp(p.mauve, p.overlay2, 0.5)!;
  final secondary = p.isLight ? Color.lerp(softened, p.text, 0.2)! : softened;
  final secondaryContainer = _blend(softened, p.base, dark ? 0.26 : 0.22);
  final tertiaryContainer = _blend(p.peach, p.base, dark ? 0.20 : 0.18);
  final errorContainer = _blend(p.red, p.base, dark ? 0.24 : 0.16);
  final bright = p.isLight ? const Color(0xFFF8F9FB) : p.surface1;

  return ColorScheme(
    brightness: p.brightness,
    primary: p.mauve,
    onPrimary: onAccent,
    primaryContainer: primaryContainer,
    onPrimaryContainer: p.text,
    secondary: secondary,
    onSecondary: onAccent,
    secondaryContainer: secondaryContainer,
    onSecondaryContainer: p.text,
    tertiary: p.peach,
    onTertiary: onAccent,
    tertiaryContainer: tertiaryContainer,
    onTertiaryContainer: p.text,
    error: p.red,
    onError: onAccent,
    errorContainer: errorContainer,
    onErrorContainer: p.text,
    surface: p.base,
    onSurface: p.text,
    onSurfaceVariant: p.subtext0,
    surfaceDim: p.crust,
    surfaceBright: bright,
    surfaceContainerLowest: p.isLight ? bright : p.crust,
    surfaceContainerLow: p.mantle,
    surfaceContainer: p.isLight ? p.mantle : p.surface0,
    surfaceContainerHigh: p.isLight ? p.crust : p.surface1,
    surfaceContainerHighest: p.isLight ? p.surface0 : p.surface2,
    outline: p.overlay2,
    outlineVariant: p.surface2,
    shadow: Colors.black,
    scrim: Colors.black,
    inverseSurface: p.text,
    onInverseSurface: p.base,
    inversePrimary: p.lavender,
    surfaceTint: Colors.transparent,
  );
}

Color _blend(Color foreground, Color background, double alpha) {
  return Color.alphaBlend(foreground.withValues(alpha: alpha), background);
}
