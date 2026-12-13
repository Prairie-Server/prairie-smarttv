// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:flutter/services.dart';
import 'package:prairie_core/prairie_core.dart';

/// Mirrors ShellNav.tsx: brand mark, the top-bar tabs, and a profile avatar
/// that opens the profile menu (Switch Profile, History, Requests when the
/// server has them on, Settings, Switch Server, Sign Out — Android TV / tvOS
/// order, minus the Watch Party row this client has no pages for).
class ShellNav extends StatelessWidget implements PreferredSizeWidget {
  const ShellNav({
    super.key,
    required this.tabs,
    required this.active,
    this.profileName,
    this.profileAvatarUrl,
    required this.onNavigate,
    required this.onProfiles,
    required this.onHistory,
    this.onRequests,
    required this.onSettings,
    required this.onSwitchServer,
    required this.onSignOut,
    this.escapeDownFocus,
    this.unreadCount = 0,
    this.onNotifications,
  });

  /// Unread notifications (plus a pending app update) shown on the bell.
  final int unreadCount;

  /// Opens the notification inbox; null hides the bell.
  final VoidCallback? onNotifications;

  /// The tabs to show, already in top-bar order (see [visibleShellTabs]).
  final List<ShellTab> tabs;

  /// The highlighted tab; null on pages opened from a tab's content.
  final ShellTab? active;
  final String? profileName;
  final String? profileAvatarUrl;
  final ValueChanged<ShellTab> onNavigate;
  final VoidCallback onProfiles;
  final VoidCallback onHistory;

  /// Opens Requests; null (requests off) hides the row.
  final VoidCallback? onRequests;
  final VoidCallback onSettings;
  final VoidCallback onSwitchServer;
  final VoidCallback onSignOut;

  /// Resolves the body's topmost focusable node, called fresh on every
  /// D-pad Down press from the nav row. On real hardware, Flutter's default
  /// directional focus search (`focusInDirection`) can rank a farther-below
  /// row as a better candidate than the nearer one directly under the
  /// header and jump straight to it — same class of unreliability
  /// `MediaRow.escapeUpFocusNode` already works around for exiting a row
  /// upward. A resolver (not a fixed `FocusNode`) because which widget is
  /// "the first thing below the header" changes across builds (hero vs.
  /// no hero, restoring a specific item, etc).
  final FocusNode? Function()? escapeDownFocus;

  static (String, IconData) _labelAndIcon(ShellTab tab) => switch (tab) {
    ShellTab.search => ('Search', Icons.search),
    ShellTab.home => ('Home', Icons.home_outlined),
    ShellTab.movies => ('Movies', Icons.movie_outlined),
    ShellTab.series => ('Series', Icons.tv_outlined),
    ShellTab.music => ('Music', Icons.music_note_outlined),
    ShellTab.audiobooks => ('Audiobooks', Icons.headphones_outlined),
    ShellTab.forYou => ('For You', Icons.auto_awesome_outlined),
    ShellTab.calendar => ('Calendar', Icons.calendar_month_outlined),
    ShellTab.livetv => ('Live TV', Icons.live_tv_outlined),
  };

  @override
  Size get preferredSize => const Size.fromHeight(72);

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xFF0C1016).withValues(alpha: 0.72),
          border: Border(bottom: BorderSide(color: PrairieColors.ink.withValues(alpha: 0.08))),
        ),
        child: SafeArea(
          bottom: false,
          child: Focus(
            canRequestFocus: false,
            onKeyEvent: (node, event) {
              if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
              if (event.logicalKey != LogicalKeyboardKey.arrowDown) return KeyEventResult.ignored;
              final target = escapeDownFocus?.call();
              if (target == null) return KeyEventResult.ignored;
              target.requestFocus();
              return KeyEventResult.handled;
            },
            child: SizedBox(
            height: preferredSize.height,
            child: Row(
              children: [
                const SizedBox(width: 24),
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.asset('packages/prairie_core/assets/images/prairie-mark.png', width: 40, height: 40, fit: BoxFit.cover),
                ),
                const SizedBox(width: 12),
                const Text('PRAIRIE', style: TextStyle(color: PrairieColors.amber, fontWeight: FontWeight.w600, letterSpacing: 2)),
                const SizedBox(width: 32),
                Expanded(
                  // Up to nine tabs: shrink rather than overflow on a
                  // narrow logical width.
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final tab in tabs)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: _NavTab(
                              label: _labelAndIcon(tab).$1,
                              icon: _labelAndIcon(tab).$2,
                              active: tab == active,
                              onPressed: () => onNavigate(tab),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (onNotifications != null) ...[
                  IconButton(
                    tooltip: unreadCount > 0 ? 'Notifications ($unreadCount unread)' : 'Notifications',
                    onPressed: onNotifications,
                    focusColor: PrairieColors.focusFill,
                    icon: Badge(
                      isLabelVisible: unreadCount > 0,
                      label: Text(unreadCount > 99 ? '99+' : '$unreadCount'),
                      backgroundColor: PrairieColors.amber,
                      textColor: PrairieColors.bg,
                      child: const Icon(Icons.notifications_outlined, color: PrairieColors.ink),
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
                // Themed locally so the captured ambient Theme (PopupMenuButton
                // reapplies it around the overlay route) gives each item's
                // InkWell the same solid dark-orange TV focus fill as
                // Settings' rows/sidebar, instead of the app-wide light-amber
                // focusColor/highlightColor washing out on D-pad focus.
                Theme(
                  data: Theme.of(context).copyWith(
                    focusColor: PrairieColors.focusFill,
                    highlightColor: PrairieColors.focusFill,
                  ),
                  child: PopupMenuButton<_ProfileAction>(
                  tooltip: profileName != null ? 'Profile menu for $profileName' : 'Profile menu',
                  offset: const Offset(0, 12),
                  color: const Color(0xFA10151C),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: PrairieColors.amber.withValues(alpha: 0.35)),
                  ),
                  onSelected: (action) {
                    switch (action) {
                      case _ProfileAction.profiles:
                        onProfiles();
                      case _ProfileAction.history:
                        onHistory();
                      case _ProfileAction.requests:
                        onRequests?.call();
                      case _ProfileAction.settings:
                        onSettings();
                      case _ProfileAction.switchServer:
                        onSwitchServer();
                      case _ProfileAction.signOut:
                        onSignOut();
                    }
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      enabled: false,
                      height: 36,
                      child: Text(profileName ?? 'Profile', style: const TextStyle(color: PrairieColors.muted, fontSize: 13)),
                    ),
                    const PopupMenuDivider(),
                    for (final action in _ProfileAction.values)
                      if (action != _ProfileAction.requests || onRequests != null)
                        PopupMenuItem(
                          value: action,
                          child: _MenuRow(icon: action.icon, label: action.label),
                        ),
                  ],
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: PrairieColors.amber.withValues(alpha: 0.35), width: 2),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: profileAvatarUrl != null
                          ? CircleAvatar(radius: 16, backgroundImage: NetworkImage(profileAvatarUrl!))
                          : const CircleAvatar(
                              radius: 16,
                              backgroundColor: PrairieColors.bgSoft,
                              child: Icon(Icons.person, size: 18, color: PrairieColors.muted),
                            ),
                    ),
                  ),
                  ),
                ),
                const SizedBox(width: 16),
              ],
            ),
          ),
          ),
        ),
      ),
    );
  }
}

/// Profile menu rows, in menu order. Watchlist and Favorites live under
/// For You, not here; Watch Party has no pages in this client.
enum _ProfileAction {
  profiles('Switch Profile', Icons.people_outline),
  history('History', Icons.history),
  requests('Requests', Icons.playlist_add),
  settings('Settings', Icons.settings_outlined),
  switchServer('Switch Server', Icons.dns_outlined),
  signOut('Sign Out', Icons.logout);

  const _ProfileAction(this.label, this.icon);

  final String label;
  final IconData icon;
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 18, color: PrairieColors.muted),
        const SizedBox(width: 10),
        Text(label, style: const TextStyle(color: PrairieColors.ink)),
      ],
    );
  }
}

class _NavTab extends StatefulWidget {
  const _NavTab({required this.label, required this.icon, required this.active, required this.onPressed});

  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onPressed;

  @override
  State<_NavTab> createState() => _NavTabState();
}

class _NavTabState extends State<_NavTab> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      onFocusChange: (value) => setState(() => _focused = value),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: _focused ? Border.all(color: PrairieColors.ring, width: 3) : null,
          boxShadow: _focused ? prairieFocusRing(width: 2) : null,
        ),
        child: TextButton.icon(
          onPressed: widget.onPressed,
          style: TextButton.styleFrom(
            foregroundColor: widget.active
                ? PrairieColors.bg
                : _focused
                    ? PrairieColors.bg
                    : PrairieColors.ink,
            backgroundColor: widget.active
                ? PrairieColors.amber
                : _focused
                    ? PrairieColors.ink
                    : Colors.transparent,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          icon: Icon(widget.icon, size: 18),
          label: Text(widget.label),
        ),
      ),
    );
  }
}
