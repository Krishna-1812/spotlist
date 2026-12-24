import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../haptics.dart';
import '../map_tiles.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'account.dart';
import 'auth.dart';
import 'collections.dart';
import 'friends.dart';
import 'import.dart';
import 'rate.dart';
import 'safety.dart';

/// Everything saved, as a file. Nobody should have to stay for the sake of their own list.
Future<void> showExport(BuildContext context) async {
  Haptics.tap();
  final box = context.findRenderObject() as RenderBox?;
  final from = box == null || !box.hasSize
      ? null
      : box.localToGlobal(Offset.zero) & box.size;
  final format = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Take your places with you', style: display(24)),
            const SizedBox(height: 8),
            Text(
              'Names, addresses, notes, ratings and the links they came from.',
              style: TextStyle(color: Theme.of(ctx).hintColor, height: 1.4),
            ),
            const SizedBox(height: 18),
            MainButton(
              label: 'Spreadsheet',
              icon: Icons.table_chart_rounded,
              onTap: () => Navigator.pop(ctx, 'csv'),
            ),
            const SizedBox(height: 10),
            SoftButton(
              label: 'Map file',
              icon: Icons.map_rounded,
              onTap: () => Navigator.pop(ctx, 'kml'),
            ),
            const SizedBox(height: 12),
            Text(
              'The map file opens in Google My Maps and Google Earth.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Theme.of(ctx).hintColor, height: 1.4),
            ),
          ],
        ),
      ),
    ),
  );
  if (format == null || !context.mounted) return;
  final bytes = await guard(
    context,
    () => context.read<AppState>().api.exportPlaces(format),
  );
  if (bytes == null) return;
  final name = 'spotlist-places.$format';
  await SharePlus.instance.share(
    ShareParams(
      files: [
        XFile.fromData(
          bytes,
          name: name,
          mimeType: format == 'kml'
              ? 'application/vnd.google-earth.kml+xml'
              : 'text/csv',
        ),
      ],
      fileNameOverrides: [name],
      sharePositionOrigin: from,
    ),
  );
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  /// Taps on the version line; seven of them open the developer options.
  int _versionTaps = 0;
  bool _developer = false;

  void _tapVersion() {
    if (_developer) return;
    _versionTaps++;
    if (_versionTaps >= 4 && _versionTaps < 7) {
      Haptics.select();
      setState(() {});
    } else if (_versionTaps >= 7) {
      Haptics.success();
      setState(() => _developer = true);
      toast(context, 'Developer options are on');
    }
  }

  Future<void> _confirmDelete(BuildContext context, AppState s) async {
    Haptics.warning();
    final n = s.places.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete your account?'),
        content: Text(
          '${n == 0 ? 'Your account' : 'Your $n ${n == 1 ? 'save' : 'saves'}'}, lists, screenshots, votes and friendships '
          'will be deleted straight away. This cannot be undone.\n\n'
          "Places you added to a friend's list stay in their list.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep my account'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFC02F3A),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final done = await guard(
      context,
      () => s.deleteAccount().then((_) => true),
    );
    if (done == true && context.mounted) {
      Haptics.thud();
      Navigator.of(context).popUntil((r) => r.isFirst);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final me = s.me;
    final theme = Theme.of(context);
    final name = me?.displayName ?? '';
    return Scaffold(
      appBar: AppBar(title: const Text('You')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
        children: [
          if (me != null)
            FadeSlideIn(
              // a passport page: who you are on top, the tally below the tear line
              child: Ticket(
                color: brandDeep,
                top: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'SPOTLIST PASSPORT',
                        style: tagStyle(
                          context,
                          color: Colors.white.withValues(alpha: 0.8),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Container(
                            width: 62,
                            height: 62,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.white.withValues(alpha: 0.25),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.7),
                                width: 2,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              initialOf(name),
                              textScaler: TextScaler.noScaling,
                              style: display(
                                28,
                                color: Colors.white,
                                weight: FontWeight.w800,
                              ),
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                WholeWords(
                                  child: Text(
                                    name,
                                    style: display(
                                      24,
                                      color: Colors.white,
                                      weight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                                if (me.username.isNotEmpty)
                                  WholeWords(
                                    child: Text(
                                      '@${me.username}',
                                      style: TextStyle(
                                        color: Colors.white.withValues(
                                          alpha: 0.85,
                                        ),
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                bottom: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 14, 8, 16),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _Stat('${me.saves}', me.saves == 1 ? 'save' : 'saves'),
                      _Stat('${me.cities}', me.cities == 1 ? 'city' : 'cities'),
                      _Stat(
                        '${me.countries}',
                        me.countries == 1 ? 'country' : 'countries',
                      ),
                      _Stat('${me.visited}', 'been'),
                    ],
                  ),
                ),
              ),
            ),
          const SectionLabel(
            'Appearance',
            padding: EdgeInsets.fromLTRB(4, 24, 4, 10),
          ),
          SegmentedButton<ThemeMode>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: ThemeMode.system,
                label: WholeWords(child: Text('Auto')),
                icon: Icon(Icons.brightness_auto_rounded),
              ),
              ButtonSegment(
                value: ThemeMode.light,
                label: WholeWords(child: Text('Day')),
                icon: Icon(Icons.light_mode_rounded),
              ),
              ButtonSegment(
                value: ThemeMode.dark,
                label: WholeWords(child: Text('Night')),
                icon: Icon(Icons.dark_mode_rounded),
              ),
            ],
            selected: {s.themeMode},
            onSelectionChanged: (v) {
              Haptics.select();
              s.setTheme(v.first);
            },
          ),
          const SizedBox(height: 12),
          _Group(
            children: [
              _Row(
                icon: Icons.vibration_rounded,
                color: const Color(0xFFD7735A),
                title: 'Haptics',
                subtitle:
                    'Feel taps, pins landing and saves through your phone',
                trailing: Switch.adaptive(
                  value: s.haptics,
                  activeTrackColor: brandDeep,
                  onChanged: (v) => s.setHaptics(v),
                ),
              ),
            ],
          ),
          const SectionLabel(
            'Friends & lists',
            padding: EdgeInsets.fromLTRB(4, 24, 4, 10),
          ),
          _Group(
            children: [
              _Row(
                icon: Icons.download_rounded,
                color: const Color(0xFFB9748C),
                title: 'Bring in old saves',
                subtitle:
                    'Instagram saved posts, Google Maps lists, screenshots or a pile of links',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const ImportScreen()),
                ),
              ),
              if (s.places.isNotEmpty)
                Builder(
                  // its own context: the share sheet on an iPad points at this row
                  builder: (row) => _Row(
                    icon: Icons.upload_rounded,
                    color: const Color(0xFF6F7DB8),
                    title: 'Take your places with you',
                    subtitle:
                        'A file with every save, for a spreadsheet or another map',
                    onTap: () => showExport(row),
                  ),
                ),
              _Row(
                icon: Icons.emoji_events_rounded,
                color: const Color(0xFFC9964F),
                title: 'Your ranking',
                subtitle: s.scores.isEmpty
                    ? 'Rate the places you went to'
                    : '${s.scores.length} ${s.scores.length == 1 ? 'place' : 'places'} scored out of 10',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const RankingScreen()),
                ),
              ),
              _Row(
                icon: Icons.people_alt_rounded,
                color: const Color(0xFF7D7BB8),
                title: 'Friends',
                subtitle: s.friendsInfo.friends.isEmpty
                    ? 'Swap maps: send your link to a friend'
                    : '${s.friendsInfo.friends.length} ${s.friendsInfo.friends.length == 1 ? 'friend' : 'friends'} · add more',
                onTap: () => showAddFriends(context),
              ),
              _Row(
                icon: Icons.visibility_rounded,
                color: const Color(0xFF5A8DB8),
                title: 'What friends see',
                subtitle: switch (s.me?.shareMode ?? 'all') {
                  'lists' => 'Only the spots in your lists',
                  'none' => 'Nothing: your map is private',
                  _ => 'All your saves. Notes stay private',
                },
                onTap: () => showShareSettings(context),
              ),
              _Row(
                icon: Icons.block_rounded,
                color: const Color(0xFF64748B),
                title: 'Blocked people',
                subtitle: "They can't find, add or invite you",
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const BlockedScreen()),
                ),
              ),
              _Row(
                icon: Icons.sort_rounded,
                color: const Color(0xFF3E9C86),
                title: 'Sort saves into lists',
                subtitle:
                    'Spotlist files each new save into a list like "Bengaluru Street Food" or "Himalayan Treks"',
                trailing: Switch.adaptive(
                  value: s.me?.autoLists ?? true,
                  activeTrackColor: brandDeep,
                  onChanged: (v) {
                    Haptics.select();
                    guard(context, () => s.setAutoLists(v).then((_) => true));
                  },
                ),
              ),
              _Row(
                icon: Icons.group_add_rounded,
                color: const Color(0xFF6E9E5E),
                title: "Join a friend's list",
                subtitle: 'Paste their invite link or code',
                onTap: () => showJoinDialog(context),
              ),
              _Row(
                icon: Icons.ios_share_rounded,
                color: brand,
                title: 'Share from any app',
                subtitle:
                    'In Instagram, TikTok, YouTube or Google Maps tap Share, then Spotlist. It saves while you carry on.',
              ),
            ],
          ),
          if (_developer) ...[
            const SectionLabel(
              'Developer',
              padding: EdgeInsets.fromLTRB(4, 24, 4, 10),
            ),
            _Group(
              children: [
                _Row(
                  icon: Icons.dns_rounded,
                  color: const Color(0xFF5A8DB8),
                  title: 'Spotlist server',
                  subtitle: s.server,
                  onTap: () async {
                    final ctl = TextEditingController(text: s.server);
                    final v = await showDialog<String>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Server address'),
                        content: TextField(
                          controller: ctl,
                          keyboardType: TextInputType.url,
                        ),
                        actions: [
                          FilledButton(
                            onPressed: () => Navigator.pop(ctx, ctl.text),
                            child: const Text('Save'),
                          ),
                        ],
                      ),
                    );
                    if (v != null && v.trim().isNotEmpty) await s.setServer(v);
                  },
                ),
                _Row(
                  icon: Icons.bolt_rounded,
                  color: leaf,
                  title: 'Check connection',
                  onTap: () async {
                    final h = await guard(context, () => s.api.health());
                    if (h != null && context.mounted) {
                      Haptics.success();
                      toast(context, switch (h['ai_problem']) {
                        'credit' =>
                          'Connected, but link reading is out of credit',
                        'auth' =>
                          'Connected, but the link reading key was refused',
                        _ =>
                          h['ai'] == true
                              ? 'Connected. Everything is working.'
                              : 'Connected, but link reading is off',
                      });
                    }
                  },
                ),
              ],
            ),
          ],
          const SectionLabel(
            'About',
            padding: EdgeInsets.fromLTRB(4, 24, 4, 10),
          ),
          _Group(
            children: [
              _Row(
                icon: Icons.favorite_rounded,
                color: rose,
                title: 'Tell a friend',
                subtitle: 'Send them Spotlist so you can swap maps',
                onTap: () => showAddFriends(context),
              ),
              _Row(
                icon: Icons.support_rounded,
                color: const Color(0xFF3E9C86),
                title: 'Help',
                subtitle: 'Fix something, report something or write to us',
                onTap: () => openUrl(context, '${s.server}/help', inApp: true),
              ),
              _Row(
                icon: Icons.lock_rounded,
                color: const Color(0xFF64748B),
                title: 'Privacy',
                subtitle:
                    'What we keep, what friends see, and how to delete it',
                onTap: () =>
                    openUrl(context, '${s.server}/privacy', inApp: true),
              ),
              _Row(
                icon: Icons.gavel_rounded,
                color: const Color(0xFF64748B),
                title: 'Terms and ground rules',
                onTap: () => openUrl(context, '${s.server}/terms', inApp: true),
              ),
              _Row(
                icon: Icons.child_care_rounded,
                color: const Color(0xFF64748B),
                title: 'Child safety',
                onTap: () =>
                    openUrl(context, '${s.server}/child-safety', inApp: true),
              ),
              _Row(
                icon: Icons.description_rounded,
                color: const Color(0xFF64748B),
                title: 'Open-source licences',
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: 'Spotlist',
                  applicationVersion: appVersionLabel,
                ),
              ),
            ],
          ),
          const SectionLabel(
            'Account',
            padding: EdgeInsets.fromLTRB(4, 24, 4, 10),
          ),
          _Group(
            children: [
              if (me != null && !me.canSignInElsewhere)
                _Row(
                  icon: Icons.lock_open_rounded,
                  color: const Color(0xFFC9964F),
                  title: 'Keep your account safe',
                  subtitle: s.googleReady
                      ? 'Add Google or an email. Without one, a new phone means starting over'
                      : 'Add an email and password. Without one, a new phone means starting over',
                  onTap: () => showSecureSheet(context),
                ),
              if (me?.google == true)
                _Row(
                  icon: Icons.verified_user_rounded,
                  color: leaf,
                  title: 'Google',
                  subtitle: me!.email.isEmpty
                      ? 'Continue with Google on any phone'
                      : 'Continue with Google as ${me.email}',
                ),
              if (me != null &&
                  me.canSignInElsewhere &&
                  !me.google &&
                  s.googleReady)
                _Row(
                  icon: Icons.add_moderator_rounded,
                  color: const Color(0xFF5A8DB8),
                  title: 'Add Google',
                  subtitle: 'A second way in, with no password to remember',
                  onTap: () => showSecureSheet(context),
                ),
              if (me != null && (me.hasPassword || me.google))
                _Row(
                  icon: me.hasPassword
                      ? Icons.lock_rounded
                      : Icons.password_rounded,
                  color: me.hasPassword ? leaf : brandDeep,
                  title: me.hasPassword ? 'Change password' : 'Add a password',
                  subtitle: me.hasPassword
                      ? 'Sign in with ${me.email.isNotEmpty ? me.email : '@${me.username}'} on any phone'
                      : 'Sign in with your email too, not only Google',
                  onTap: () => showPasswordSheet(context),
                ),
              if (me != null &&
                  me.email.isNotEmpty &&
                  !me.emailVerified &&
                  (s.authOptions?.emailCodes ?? false))
                _Row(
                  icon: Icons.mark_email_unread_rounded,
                  color: const Color(0xFFC9964F),
                  title: 'Confirm your email',
                  subtitle: 'So we know a reset code would reach you',
                  onTap: () => showConfirmEmailSheet(context),
                ),
              _Row(
                icon: Icons.logout_rounded,
                color: brandDeep,
                title: 'Sign out',
                onTap: () async {
                  final m = s.me;
                  final protected = m?.canSignInElsewhere == true;
                  final way = m == null
                      ? ''
                      : m.hasPassword
                      ? 'with ${m.email.isNotEmpty ? m.email : '@${m.username}'} and your password'
                      : 'with Google';
                  final ok = await showDialog<String>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('Sign out?'),
                      content: Text(
                        protected
                            ? 'Sign back in any time $way.'
                            : "There's no Google or email on this account, so you won't be able to sign back in. "
                                  'Your saves would stay out of reach for good.',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('Cancel'),
                        ),
                        if (!protected)
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, 'out'),
                            child: const Text('Sign out anyway'),
                          ),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: brandDeep,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: () => Navigator.pop(
                            ctx,
                            protected ? 'out' : 'password',
                          ),
                          child: Text(protected ? 'Sign out' : 'Keep it safe'),
                        ),
                      ],
                    ),
                  );
                  if (ok == 'password' && context.mounted) {
                    await showSecureSheet(context);
                    return;
                  }
                  if (ok == 'out' && context.mounted) {
                    Haptics.thud();
                    await s.signOut();
                    if (context.mounted) {
                      Navigator.of(context).popUntil((r) => r.isFirst);
                    }
                  }
                },
              ),
              _Row(
                icon: Icons.delete_forever_rounded,
                color: const Color(0xFFE5484D),
                title: 'Delete account',
                subtitle: 'Removes your saves, lists and friends for good',
                onTap: () => _confirmDelete(context, s),
              ),
            ],
          ),
          const SizedBox(height: 28),
          Center(
            child: Column(
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: brand,
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: const Icon(
                        Icons.location_on_rounded,
                        color: Colors.white,
                        size: 14,
                      ),
                    ),
                    const SizedBox(width: 7),
                    Text(
                      'Spotlist',
                      style: display(16, weight: FontWeight.w800),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _tapVersion,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 10,
                      horizontal: 24,
                    ),
                    child: Text(
                      _versionTaps >= 4 && !_developer
                          ? '${7 - _versionTaps} more ${7 - _versionTaps == 1 ? 'tap' : 'taps'} for developer options'
                          : 'Version $appVersionLabel',
                      style: TextStyle(
                        color: theme.hintColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                Text(
                  'Map data ${tilesFor(dark: theme.brightness == Brightness.dark)?.credit ?? mapAttribution}',
                  style: TextStyle(color: theme.hintColor, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  final String value, label;
  const _Stat(this.value, this.label);
  @override
  Widget build(BuildContext context) => Expanded(
    child: Column(
      children: [
        CountUp(
          value: int.tryParse(value) ?? 0,
          text: (v) => '$v',
          style: display(24, color: Colors.white, weight: FontWeight.w800),
        ),
        const SizedBox(height: 2),
        WholeWords(
          child: Text(
            label,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.85),
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );
}

/// Rows grouped on one rounded card, separated by hairlines.
class _Group extends StatelessWidget {
  final List<Widget> children;
  const _Group({required this.children});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (final (i, c) in children.indexed) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 64,
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
              ),
            c,
          ],
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;
  const _Row({
    required this.icon,
    required this.color,
    required this.title,
    this.subtitle,
    this.onTap,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap == null
        ? null
        : () {
            Haptics.select();
            onTap!();
          },
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(icon, color: Colors.white, size: 19),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                if (subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      subtitle!,
                      style: TextStyle(
                        color: Theme.of(context).hintColor,
                        fontSize: 13,
                        height: 1.35,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (trailing != null) trailing!,
          if (onTap != null)
            Icon(
              Icons.chevron_right_rounded,
              color: Theme.of(context).hintColor.withValues(alpha: 0.6),
            ),
        ],
      ),
    ),
  );
}
