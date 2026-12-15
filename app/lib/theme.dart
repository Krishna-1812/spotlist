import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Spotlist's look: "fresh mint". Cool mint-white in the day, midnight at night, flat mint as the signature,
/// and no gradients anywhere. Headlines in Bricolage Grotesque, everything else in Plus Jakarta Sans.

// ---- palette
const brand = Color(0xFF12B886); // mint
/// The deep green for words and marks on light surfaces: dark enough that small text on white, paper or a mint
/// tint reads at 4.5:1 or better, and white text on it too.
const brandDeep = Color(0xFF067559);
const danger = Color(
  0xFFF0505A,
); // errors only; never mint, which reads as success
const aqua = Color(0xFF3DD9B8);
const rose = Color(0xFFE0607E); // liked: a softer raspberry
const ink = Color(0xFF17151A);
const paper = Color(0xFFF4FAF7); // light background
const paperCard = Color(0xFFFFFFFF);
const midnight = Color(0xFF0D0E12); // dark background
const midnightCard = Color(0xFF181A20);
const leaf = Color(0xFF1FA971); // visited / done
/// Leaf for words on light surfaces, where plain leaf is too pale to read (5.3:1 on white).
const leafDeep = Color(0xFF137A50);
const attention = Color(
  0xFFC9964F,
); // needs a look: an account with no way back in (amber)

/// Each kind of place has its own colour, used for pins, tiles and filters.
const typeColors = <String, Color>{
  // postage inks: each kind keeps its own hue, but all of them muted to the same quiet strength
  'restaurant': Color(0xFFD7735A), // clay
  'cafe': Color(0xFFA97A55), // roast
  'bar': Color(0xFF8A78B8), // plum
  'food': Color(0xFFC9964F), // ochre
  'attraction': Color(0xFF5A8DB8), // dusty blue
  'nature': Color(0xFF5E9C6A), // moss
  'shopping': Color(0xFFB9748C), // dusty rose
  'accommodation': Color(0xFF3E9C8E), // teal
  'event': Color(0xFFC4645F), // brick
  'activity': Color(0xFF6F7DB8), // indigo
  'other': Color(0xFF7E8590), // pewter
};

Color typeColor(String type) => typeColors[type] ?? typeColors['other']!;

/// Each kind of place has one icon too, drawn inside its stamp; the same set the welcome pictures use.
const typeIcons = <String, IconData>{
  'restaurant': Icons.restaurant_rounded,
  'cafe': Icons.local_cafe_rounded,
  'bar': Icons.local_bar_rounded,
  'food': Icons.bakery_dining_rounded,
  'attraction': Icons.account_balance_rounded,
  'nature': Icons.park_rounded,
  'shopping': Icons.shopping_bag_rounded,
  'accommodation': Icons.bed_rounded,
  'event': Icons.confirmation_number_rounded,
  'activity': Icons.attractions_rounded,
  'other': Icons.place_rounded,
};

IconData typeIcon(String type) => typeIcons[type] ?? typeIcons['other']!;

/// A colour made deep enough for small words or an icon on a tint of itself, or on a card (lighter at night).
Color inkOf(Color c, {required bool dark}) =>
    Color.lerp(c, dark ? Colors.white : Colors.black, dark ? 0.3 : 0.32)!;

/// A kind's colour made deep enough to draw its icon on a tint of itself.
Color typeInk(String type, {required bool dark}) =>
    inkOf(typeColor(type), dark: dark);

/// A flat, muted colour for anything with a name (lists, avatars). Same name, same colour.
Color nameColor(String seed) {
  const tones = [
    Color(0xFFD7735A), // clay
    Color(0xFFC9964F), // ochre
    Color(0xFF7D7BB8), // slate lavender
    Color(0xFF3E9C86), // sea green
    Color(0xFFB9748C), // dusty rose
    Color(0xFF5A8DB8), // dusty blue
    Color(0xFF6E9E5E), // sage
    Color(0xFF8C7A6B), // stone
  ];
  final h = seed.codeUnits.fold<int>(7, (a, b) => (a * 31 + b) & 0x7fffffff);
  return tones[h % tones.length];
}

// ---- type
/// The app's two typefaces (assets/fonts). Each is one family with all its weights, so a style that only asks for
/// a heavier weight gets the real heavier font rather than a thickened regular one.
const bodyFont = 'PlusJakartaSans';
const displayFont = 'BricolageGrotesque';

/// The six text sizes. All of the app's writing is set in one of these. Only the recap's story pages and the
/// welcome pictures, which are posters, set their own, and an emoji drawn as a picture is sized like one.
abstract final class TextSize {
  /// Tags, credits, the count on a badge.
  static const double tiny = 11;

  /// The line under a name, hints, notes.
  static const double small = 13;

  /// Reading text and most labels.
  static const double body = 15;

  /// Names in rows, buttons, fields, small headings.
  static const double title = 17;

  /// Sheet and section headings.
  static const double heading = 24;

  /// A page's own title and its big moments.
  static const double hero = 36;
}

/// How the phone's text size setting applies in the app. Reading text grows as much as the phone asks, up to
/// double; text that is big already grows less the bigger it is (a page title by about a third as much), the way
/// iOS treats its large titles, so headings never break in the middle of a word.
class SpotTextScaler extends TextScaler {
  final TextScaler phone;
  const SpotTextScaler(this.phone);

  TextScaler get _capped => phone.clamp(maxScaleFactor: 2);

  @override
  double scale(double fontSize) {
    final full = _capped.scale(fontSize);
    // a smaller text setting applies as it is
    if (full <= fontSize) {
      return full;
    }
    final big = ((fontSize - TextSize.title) / (TextSize.hero - TextSize.title))
        .clamp(0.0, 1.0);
    return fontSize + (full - fontSize) * (1 - big * 0.66);
  }

  @Deprecated('Use scale() instead.')
  @override
  double get textScaleFactor => _capped.scale(TextSize.body) / TextSize.body;

  @override
  bool operator ==(Object other) =>
      other is SpotTextScaler && other.phone == phone;

  @override
  int get hashCode => phone.hashCode;
}

TextStyle display(
  double size, {
  FontWeight weight = FontWeight.w700,
  Color? color,
  double? height,
}) => TextStyle(
  fontFamily: displayFont,
  fontSize: size,
  fontWeight: weight,
  color: color,
  height: height ?? 1.08,
  letterSpacing: -size * 0.025,
);

ThemeData buildTheme(Brightness b) {
  final dark = b == Brightness.dark;
  final bg = dark ? midnight : paper;
  final card = dark ? midnightCard : paperCard;
  final fg = dark ? const Color(0xFFF4F1EC) : ink;
  final muted = dark ? const Color(0xFF9A9AA6) : const Color(0xFF66766F);
  final scheme = ColorScheme.fromSeed(
    seedColor: brand,
    brightness: b,
    primary: dark ? const Color(0xFF5BE0B5) : brandDeep,
    // the night primary is a light mint: what sits on it is dark, so it reads
    onPrimary: dark ? const Color(0xFF00382A) : Colors.white,
    secondary: aqua,
    surface: card,
    onSurface: fg,
    surfaceContainerHighest: dark
        ? const Color(0xFF23252D)
        : const Color(0xFFE6F2EC),
    outlineVariant: dark ? const Color(0xFF2C2E36) : const Color(0xFFD9E9E1),
  );
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    brightness: b,
    fontFamily: bodyFont,
    // a phone's spacing and minimum touch size for every Material control, on any platform (desktops would
    // otherwise draw them compact, which also makes the Linux test runs differ from the phones)
    materialTapTargetSize: MaterialTapTargetSize.padded,
    visualDensity: VisualDensity.standard,
  );
  final body = base.textTheme.apply(bodyColor: fg, displayColor: fg);
  // every slot on the six sizes, so text that names no size (and Material's own widgets) lands on one too
  final text = body.copyWith(
    displayLarge: display(TextSize.hero, color: fg),
    displayMedium: display(TextSize.hero, color: fg),
    displaySmall: display(TextSize.hero, color: fg),
    headlineLarge: display(TextSize.heading, color: fg),
    headlineMedium: display(TextSize.heading, color: fg),
    headlineSmall: display(TextSize.heading, color: fg),
    titleLarge: body.titleLarge?.copyWith(
      fontSize: TextSize.heading,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.2,
    ),
    titleMedium: body.titleMedium?.copyWith(
      fontSize: TextSize.title,
      fontWeight: FontWeight.w700,
    ),
    titleSmall: body.titleSmall?.copyWith(fontSize: TextSize.body),
    bodyLarge: body.bodyLarge?.copyWith(fontSize: TextSize.title),
    bodyMedium: body.bodyMedium?.copyWith(fontSize: TextSize.body, height: 1.4),
    bodySmall: body.bodySmall?.copyWith(
      fontSize: TextSize.small,
      color: muted,
      height: 1.35,
    ),
    labelLarge: body.labelLarge?.copyWith(fontSize: TextSize.body),
    labelMedium: body.labelMedium?.copyWith(fontSize: TextSize.small),
    labelSmall: body.labelSmall?.copyWith(fontSize: TextSize.tiny),
  );

  return base.copyWith(
    scaffoldBackgroundColor: bg,
    canvasColor: bg,
    hintColor: muted,
    dividerColor: dark ? Colors.white12 : const Color(0x14000000),
    textTheme: text,
    splashFactory: InkSparkle.splashFactory,
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      // a clear bar reads as dark to Flutter, so say which status icons to use
      systemOverlayStyle: dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      foregroundColor: fg,
      titleTextStyle: display(TextSize.heading, color: fg),
    ),
    cardTheme: CardThemeData(
      color: card,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
    ),
    chipTheme: base.chipTheme.copyWith(
      shape: const StadiumBorder(),
      side: BorderSide(color: scheme.outlineVariant),
      backgroundColor: card,
      labelStyle: TextStyle(
        fontFamily: bodyFont,
        fontWeight: FontWeight.w600,
        fontSize: TextSize.small,
        color: fg,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    ),
    filledButtonTheme: FilledButtonThemeData(
      // one green for every filled action, day and night: white words read on it at 6:1
      style: FilledButton.styleFrom(
        backgroundColor: brandDeep,
        foregroundColor: Colors.white,
        minimumSize: const Size(48, 54),
        shape: const StadiumBorder(),
        textStyle: TextStyle(
          fontFamily: bodyFont,
          fontWeight: FontWeight.w700,
          fontSize: TextSize.title,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 54),
        shape: const StadiumBorder(),
        foregroundColor: fg,
        side: BorderSide(color: scheme.outlineVariant, width: 1.5),
        textStyle: TextStyle(
          fontFamily: bodyFont,
          fontWeight: FontWeight.w700,
          fontSize: TextSize.body,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        textStyle: TextStyle(
          fontFamily: bodyFont,
          fontWeight: FontWeight.w700,
          fontSize: TextSize.body,
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? const Color(0xFF20222A) : const Color(0xFFEAF4EF),
      hintStyle: TextStyle(fontFamily: bodyFont, color: muted),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(18),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(18),
        borderSide: BorderSide(color: scheme.primary, width: 1.6),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: card,
      showDragHandle: true,
      dragHandleColor: muted.withValues(alpha: 0.4),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      titleTextStyle: display(TextSize.heading, color: fg),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? const Color(0xFF2A2C34) : ink,
      actionTextColor: const Color(0xFF63E6BE),
      contentTextStyle: TextStyle(
        fontFamily: bodyFont,
        color: Colors.white,
        fontWeight: FontWeight.w600,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        selectedBackgroundColor: brand.withValues(alpha: dark ? 0.25 : 0.14),
        selectedForegroundColor: dark ? Colors.white : brandDeep,
        side: BorderSide(color: scheme.outlineVariant),
        textStyle: TextStyle(fontFamily: bodyFont, fontWeight: FontWeight.w700),
      ),
    ),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
      },
    ),
  );
}

String fmtDistance(int m) => m < 1000
    ? '$m m'
    : m < 10000
    ? '${(m / 1000).toStringAsFixed(1)} km'
    : '${(m / 1000).round()} km';
