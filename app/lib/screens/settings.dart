import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../haptics.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'account.dart';
import 'auth.dart';
import 'cities.dart';
import 'friends.dart';
import 'import.dart';
import 'rate.dart';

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
              backgroundColor: const Color(0xFFE5484D),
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

  /// Pick a city or a country from the passport and the map takes you there.
  Future<void> _goTo(AppState s) async {
    final pick = await pickCity(context, s);
    if (pick == null || !mounted) return;
    Haptics.select();
    s.showOnMap(placesFor(s, pick), fresh: false);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final me = s.me;
    final theme = Theme.of(context);
    final name = me?.displayName ?? '';
    return TabPage(
      title: 'You',
      onRefresh: () async {
        await guard(context, () => s.refreshAll().then((_) => true));
      },
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
          sliver: SliverList.list(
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
                                  name.isEmpty ? '?' : name[0].toUpperCase(),
                                  style: display(
                                    TextSize.heading,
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
                                    Text(
                                      name,
                                      style: display(
                                        TextSize.heading,
                                        color: Colors.white,
                                        weight: FontWeight.w800,
                                      ),
                                    ),
                                    if (me.username.isNotEmpty)
                                      Text(
                                        '@${me.username}',
                                        style: TextStyle(
                                          color: Colors.white.withValues(
                                            alpha: 0.85,
                                          ),
                                          fontWeight: FontWeight.w600,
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
                        children: [
                          _Stat(
                            '${me.saves}',
                            me.saves == 1 ? 'save' : 'saves',
                          ),
                          _Stat(
                            '${me.cities}',
                            me.cities == 1 ? 'city' : 'cities',
                            onTap: me.cities == 0 ? null : () => _goTo(s),
                          ),
                          _Stat(
                            '${me.countries}',
                            me.countries == 1 ? 'country' : 'countries',
                            onTap: me.countries == 0 ? null : () => _goTo(s),
                          ),
                          _Stat('${me.visited}', 'been'),
                        ],
                      ),
                    ),
                  ),
                ),
              if (me != null && !me.canSignInElsewhere)
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: _KeepSafeCard(saves: me.saves),
                ),
              const SectionLabel(
                'Appearance',
                padding: EdgeInsets.fromLTRB(4, 24, 4, 10),
              ),
              SegmentedButton<ThemeMode>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: ThemeMode.system,
                    label: Text('Auto'),
                    icon: Icon(Icons.brightness_auto_rounded),
                  ),
                  ButtonSegment(
                    value: ThemeMode.light,
                    label: Text('Day'),
                    icon: Icon(Icons.light_mode_rounded),
                  ),
                  ButtonSegment(
                    value: ThemeMode.dark,
                    label: Text('Night'),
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
                    title: 'Haptics',
                    subtitle:
                        'Feel taps, pins landing and saves through your phone',
                    trailing: Switch.adaptive(
                      value: s.haptics,
                      activeTrackColor: brand,
                      onChanged: (v) => s.setHaptics(v),
                    ),
                  ),
                ],
              ),
              const SectionLabel(
                'Saving & sharing',
                padding: EdgeInsets.fromLTRB(4, 24, 4, 10),
              ),
              _Group(
                children: [
                  _Row(
                    icon: Icons.download_rounded,
                    title: 'Bring in old saves',
                    subtitle:
                        'Instagram saved posts, Google Maps lists, screenshots or a pile of links',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const ImportScreen()),
                    ),
                  ),
                  _Row(
                    icon: Icons.emoji_events_rounded,
                    title: 'Your ranking',
                    subtitle: s.scores.isEmpty
                        ? 'Rate the places you went to'
                        : '${s.scores.length} ${s.scores.length == 1 ? 'place' : 'places'} scored out of 10',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const RankingScreen()),
                    ),
                  ),
                  _Row(
                    icon: Icons.visibility_rounded,
                    title: 'What friends see',
                    subtitle: switch (s.me?.shareMode ?? 'all') {
                      'lists' => 'Only the spots in your lists',
                      'none' => 'Nothing: your map is private',
                      _ => 'All your saves. Notes stay private',
                    },
                    onTap: () => showShareSettings(context),
                  ),
                  _Row(
                    icon: Icons.sort_rounded,
                    title: 'Sort saves into lists',
                    subtitle:
                        'Spotlist files each new save into a list like "Bengaluru Street Food" or "Himalayan Treks"',
                    trailing: Switch.adaptive(
                      value: s.me?.autoLists ?? true,
                      activeTrackColor: brand,
                      onChanged: (v) {
                        Haptics.select();
                        guard(
                          context,
                          () => s.setAutoLists(v).then((_) => true),
                        );
                      },
                    ),
                  ),
                  _Row(
                    icon: Icons.ios_share_rounded,
                    title: 'Share from any app',
                    subtitle:
                        'In Instagram, TikTok, YouTube or Google Maps tap Share, then Spotlist. It saves while you keep watching.',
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
                        if (v != null && v.trim().isNotEmpty)
                          await s.setServer(v);
                      },
                    ),
                    _Row(
                      icon: Icons.bolt_rounded,
                      title: 'Check connection',
                      onTap: () async {
                        final h = await guard(context, () => s.api.health());
                        if (h != null && context.mounted) {
                          Haptics.success();
                          toast(
                            context,
                            'Connected · reading ${h['ai'] == true ? 'on' : 'off'} · places ${h['places_provider']}',
                          );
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
                    title: 'Tell a friend',
                    subtitle: 'Send them Spotlist so you can swap maps',
                    onTap: () => showAddFriends(context),
                  ),
                  _Row(
                    icon: Icons.lock_rounded,
                    title: 'Privacy',
                    subtitle:
                        'What we keep, what friends see, and how to delete it',
                    onTap: () =>
                        openUrl(context, '${s.server}/privacy', inApp: true),
                  ),
                  _Row(
                    icon: Icons.description_rounded,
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
                  if (me?.google == true)
                    _Row(
                      icon: Icons.verified_user_rounded,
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
                      title: 'Add Google',
                      subtitle: 'A second way in, with no password to remember',
                      onTap: () => showSecureSheet(context),
                    ),
                  if (me != null && (me.hasPassword || me.google))
                    _Row(
                      icon: me.hasPassword
                          ? Icons.lock_rounded
                          : Icons.password_rounded,
                      title: me.hasPassword
                          ? 'Change password'
                          : 'Add a password',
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
                      title: 'Confirm your email',
                      subtitle:
                          'So you can reset your password if you forget it',
                      onTap: () => showConfirmEmailSheet(context),
                    ),
                  _Row(
                    icon: Icons.logout_rounded,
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
                                style: TextButton.styleFrom(
                                  foregroundColor: brandDeep,
                                ),
                                child: const Text('Sign out anyway'),
                              ),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: protected ? brandDeep : brand,
                              ),
                              onPressed: () => Navigator.pop(
                                ctx,
                                protected ? 'out' : 'password',
                              ),
                              child: Text(
                                protected ? 'Sign out' : 'Keep it safe',
                              ),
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
                        if (context.mounted)
                          Navigator.of(context).popUntil((r) => r.isFirst);
                      }
                    },
                  ),
                  _Row(
                    icon: Icons.delete_forever_rounded,
                    danger: true,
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
                          style: display(
                            TextSize.title,
                            weight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _tapVersion,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 4,
                          horizontal: 24,
                        ),
                        child: Text(
                          _versionTaps >= 4 && !_developer
                              ? '${7 - _versionTaps} more ${7 - _versionTaps == 1 ? 'tap' : 'taps'} for developer options'
                              : 'Version $appVersionLabel',
                          style: TextStyle(
                            color: theme.hintColor,
                            fontSize: TextSize.small,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    Text(
                      'Map data $mapAttribution',
                      style: TextStyle(
                        color: theme.hintColor,
                        fontSize: TextSize.small,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A number on the passport. The places ones open the city picker, and the map goes there.
class _Stat extends StatelessWidget {
  final String value, label;
  final VoidCallback? onTap;
  const _Stat(this.value, this.label, {this.onTap});
  @override
  Widget build(BuildContext context) {
    // four side by side: with large text each shrinks to its quarter rather than running into the next
    final stat = FittedBox(fit: BoxFit.scaleDown, child: _column());
    return Expanded(
      child: onTap == null
          ? stat
          : Semantics(
              button: true,
              label: '$value $label, show on the map',
              excludeSemantics: true,
              child: Pressable(onTap: onTap, child: stat),
            ),
    );
  }

  Widget _column() {
    return Column(
      children: [
        Text(
          value,
          style: display(
            TextSize.heading,
            color: Colors.white,
            weight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 2),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.85),
                fontSize: TextSize.small,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (onTap != null)
              Icon(
                Icons.chevron_right_rounded,
                size: 15,
                color: Colors.white.withValues(alpha: 0.85),
              ),
          ],
        ),
      ],
    );
  }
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

/// A Settings row. Its icon sits on a quiet neutral tile: colour in this app means an action, a like, a visit
/// or a kind of place, and a setting is none of those. Only deleting the account is marked, in red.
class _Row extends StatelessWidget {
  static const _red = Color(0xFFD64545);
  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;
  final bool danger;
  const _Row({
    required this.icon,
    required this.title,
    this.subtitle,
    this.onTap,
    this.trailing,
    this.danger = false,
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
              color: danger
                  ? _red.withValues(alpha: 0.12)
                  : Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(
              icon,
              size: 19,
              color: danger
                  ? _red
                  : Theme.of(
                      context,
                    ).colorScheme.onSurface.withValues(alpha: 0.72),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: TextSize.body,
                    color: danger ? _red : null,
                  ),
                ),
                if (subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      subtitle!,
                      style: TextStyle(
                        color: Theme.of(context).hintColor,
                        fontSize: TextSize.small,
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

/// No way back into this account from another phone yet: the one thing worth doing here, so it comes first.
class _KeepSafeCard extends StatelessWidget {
  final int saves;
  const _KeepSafeCard({required this.saves});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final googleReady = context.select<AppState, bool>((s) => s.googleReady);
    return Pressable(
      onTap: () => showSecureSheet(context, saves: saves),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: attention.withValues(alpha: 0.5),
            width: 1.5,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: attention.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(13),
              ),
              child: const Icon(
                Icons.lock_open_rounded,
                color: attention,
                size: 22,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    saves > 1
                        ? 'Keep your $saves saves safe'
                        : 'Keep your account safe',
                    style: display(TextSize.title),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    googleReady
                        ? "Add Google or an email so a new phone doesn't mean starting over."
                        : "Add an email and password so a new phone doesn't mean starting over.",
                    style: TextStyle(
                      color: theme.hintColor,
                      fontWeight: FontWeight.w600,
                      fontSize: TextSize.small,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(Icons.arrow_forward_rounded, size: 20, color: theme.hintColor),
          ],
        ),
      ),
    );
  }
}
