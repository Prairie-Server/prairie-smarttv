import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../routing/route.dart';
import '../routing/route_notifier.dart';
import '../state/watch_party_opener.dart';
import '../state/watch_party_provider.dart';
import '../watch_party/watch_party_controller.dart';

/// Follows the party from wherever the viewer is: opens the player when it
/// starts, returns to the lobby when it stops, and shows its messages.
class WatchPartyNavigator extends ConsumerStatefulWidget {
  const WatchPartyNavigator({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<WatchPartyNavigator> createState() => _WatchPartyNavigatorState();
}

class _WatchPartyNavigatorState extends ConsumerState<WatchPartyNavigator> {
  WatchPartyController? _controller;
  StreamSubscription<String>? _notices;

  @override
  void dispose() {
    _notices?.cancel();
    super.dispose();
  }

  void _show(String message) {
    if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _follow(WatchPartyHolder holder) async {
    if (!identical(holder.controller, _controller)) {
      unawaited(_notices?.cancel());
      _controller = holder.controller;
      _notices = _controller?.notices.listen(_show);
    }
    final failure = await ref.read(watchPartyOpenerProvider).follow();
    if (failure != null) _show(failure);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(watchPartyProvider, (_, holder) => _follow(holder));
    ref.listen(routeProvider, (previous, next) {
      // The party changed the page under an open dialog or sheet.
      bool inParty(Object? route) => route is PlayerRoute && route.launch.roomRevision != null;
      if (previous != next && (inParty(previous) || inParty(next))) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    });
    return widget.child;
  }
}
