import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Spotlist's look: "fresh mint". Cool mint-white in the day, midnight at night, flat mint as the signature,
/// and no gradients anywhere. Headlines in Bricolage Grotesque, everything else in Plus Jakarta Sans.

// ---- type. Every weight is its own file in pubspec.yaml: leave one out and the phone fakes it by smearing the regular.
const bodyFont = 'Jakarta';
const headlineFont = 'Bricolage';

// ---- palette
const brand = Color(
  0xFF0BA37B,
); // mint, deep enough for white icons to read on it
const brandDeep = Color(
  0xFF087A5F,
); // buttons and mint words: white on it, or it on paper, reads clearly
const mintNight = Color(
  0xFF4FD8AE,
); // the same mint after dark, with ink on top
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

const _tones = [
  // deep enough that white words read on every one of them
  Color(0xFFB8563D), // clay
  Color(0xFF94691F), // ochre
  Color(0xFF6765A8), // slate lavender
  Color(0xFF2B7F6B), // sea green
  Color(0xFFA35874), // dusty rose
  Color(0xFF3F7199), // dusty blue
  Color(0xFF4F7A3F), // sage
  Color(0xFF77665A), // stone
];

/// Somebody's own colour: the same on their badge, their lists and their add-me card.
Color personColor(int? id, String name) => nameColor('${id ?? ''}$name');

/// A flat, muted colour for anything with a name (lists, avatars). Same name, same colour.
Color nameColor(String seed) {
  final h = seed.codeUnits.fold<int>(7, (a, b) => (a * 31 + b) & 0x7fffffff);
  return _tones[h % _tones.length];
}

/// A list's own colour. The server hands each new list the [tone] its owner uses least and keeps it, so your lists
/// differ from each other, renaming one doesn't repaint it, and the share picture matches.
Color listColor(int id, int? tone) => _tones[(tone ?? id * 3) % _tones.length];

/// The colour of the main button, and what is written on it.
Color actionColor(BuildContext c) =>
    Theme.of(c).brightness == Brightness.dark ? mintNight : brandDeep;

/// Red words that read clearly on the page, by day and after dark.
Color dangerInk(BuildContext c) => Theme.of(c).brightness == Brightness.dark
    ? const Color(0xFFFF8A90)
    : const Color(0xFFC02F3A);

/// Green words ("You saved this too") that read clearly on the page, by day and after dark.
Color goodInk(BuildContext c) =>
    Theme.of(c).brightness == Brightness.dark ? leaf : const Color(0xFF12704A);

/// White or ink, whichever reads better on [fill].
Color inkOn(Color fill) {
  final l = fill.computeLuminance();
  return 1.05 / (l + 0.05) >= (l + 0.05) / (ink.computeLuminance() + 0.05)
      ? Colors.white
      : ink;
}

/// The phone asks for less movement: things appear in place instead of flying in.
bool calm(BuildContext c) => MediaQuery.maybeDisableAnimationsOf(c) ?? false;

// ---- type
TextStyle display(
  double size, {
  FontWeight weight = FontWeight.w700,
  Color? color,
  double? height,
}) => TextStyle(
  fontFamily: headlineFont,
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
  final muted = dark ? const Color(0xFFA9A9B4) : const Color(0xFF56655E);
  final scheme = ColorScheme.fromSeed(
    seedColor: brand,
    brightness: b,
    primary: dark ? mintNight : brandDeep,
    onPrimary: dark ? ink : Colors.white,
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
  );
  final body = base.textTheme.apply(bodyColor: fg, displayColor: fg);
  final text = body.copyWith(
    displayLarge: display(44, color: fg),
    displayMedium: display(36, color: fg),
    displaySmall: display(30, color: fg),
    headlineLarge: display(28, color: fg),
    headlineMedium: display(24, color: fg),
    headlineSmall: display(21, color: fg),
    titleLarge: body.titleLarge?.copyWith(
      fontWeight: FontWeight.w700,
      letterSpacing: -0.2,
    ),
    titleMedium: body.titleMedium?.copyWith(fontWeight: FontWeight.w700),
    // this typeface reads thin at its regular weight, above all light on dark
    bodyLarge: body.bodyLarge?.copyWith(fontWeight: FontWeight.w500),
    bodyMedium: body.bodyMedium?.copyWith(
      height: 1.4,
      fontWeight: FontWeight.w500,
    ),
    bodySmall: body.bodySmall?.copyWith(
      color: muted,
      height: 1.35,
      fontWeight: FontWeight.w500,
    ),
  );
  return base.copyWith(
    scaffoldBackgroundColor: bg,
    canvasColor: bg,
    hintColor: muted,
    dividerColor: dark ? Colors.white12 : const Color(0x14000000),
    textTheme: text,
    splashFactory: InkSparkle.splashFactory,
    // one back arrow everywhere, on both phones
    actionIconTheme: ActionIconThemeData(
      backButtonIconBuilder: (_) => const Icon(Icons.arrow_back_rounded),
    ),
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
      titleTextStyle: display(22, color: fg),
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
        fontSize: 13.5,
        color: fg,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 54),
        shape: const StadiumBorder(),
        textStyle: TextStyle(
          fontFamily: bodyFont,
          fontWeight: FontWeight.w700,
          fontSize: 16,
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
          fontSize: 15,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        textStyle: TextStyle(
          fontFamily: bodyFont,
          fontWeight: FontWeight.w700,
          fontSize: 14.5,
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? const Color(0xFF20222A) : const Color(0xFFEAF4EF),
      hintStyle: TextStyle(color: muted),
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
    popupMenuTheme: PopupMenuThemeData(
      color: card,
      surfaceTintColor: Colors.transparent,
      elevation: 10,
      shadowColor: Colors.black.withValues(alpha: 0.28),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      menuPadding: const EdgeInsets.symmetric(vertical: 8),
      position: PopupMenuPosition.under,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      titleTextStyle: display(22, color: fg),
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

String fmtDistance(int m) =>
    m < 1000 ? '$m m' : '${(m / 1000).toStringAsFixed(1)} km';

/// The reader's text size, as phones themselves apply it: small words grow all the way (up to double), big headings
/// grow less, because they were easy to read already.
class ReaderScaler extends TextScaler {
  final double k;
  const ReaderScaler._(this.k);

  factory ReaderScaler.of(TextScaler phone) =>
      ReaderScaler._((phone.scale(14) / 14).clamp(0.85, 2.0));

  @override
  double scale(double fontSize) {
    if (k <= 1) return fontSize * k;
    // full growth up to 16, easing to a third of it at 34 and above
    final t = ((fontSize - 16) / 18).clamp(0.0, 1.0);
    return fontSize * (1 + (k - 1) * (1 - 0.67 * t));
  }

  @override
  // ignore: deprecated_member_use
  double get textScaleFactor => k;

  @override
  bool operator ==(Object other) => other is ReaderScaler && other.k == k;
  @override
  int get hashCode => k.hashCode;
}

/// Room for [px] of words (all their lines together) at the reader's text size.
double wordsRoom(BuildContext context, double px) =>
    px * MediaQuery.textScalerOf(context).scale(14) / 14;

/// Whether the reader has turned text up far enough that side-by-side things should stack.
bool bigText(BuildContext context) => wordsRoom(context, 1) > 1.35;
