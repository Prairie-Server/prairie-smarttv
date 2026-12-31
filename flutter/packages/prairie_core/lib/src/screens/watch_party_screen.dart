// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/watch_detail.dart';
import '../routing/route.dart';
import '../routing/route_notifier.dart';
import '../state/session_provider.dart';
import '../state/watch_party_opener.dart';
import '../state/watch_party_provider.dart';
import '../theme/prairie_theme.dart';
import '../watch_party/party_rules.dart';
import '../watch_party/watch_party_api.dart';
import '../watch_party/watch_party_controller.dart';
import '../watch_party/watch_party_models.dart';
import '../widgets/party_code_dialog.dart';
import '../widgets/prairie_loading_indicator.dart';

/// Watch Party: start or join one, then the lobby where the party gathers.
class WatchPartyScreen extends ConsumerStatefulWidget {
  const WatchPartyScreen({super.key, required this.back});

  final Route back;

  @override
  ConsumerState<WatchPartyScreen> createState() => _WatchPartyScreenState();
}

class _WatchPartyScreenState extends ConsumerState<WatchPartyScreen> {
  void _back() => ref.read(routeProvider.notifier).go(widget.back);

  void _say(String message) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(message)));

  /// Runs a room action and says why when it did not work.
  Future<void> _run(WatchPartyController party, Future<bool> Function() action) async {
    if (party.busy) return;
    party.clearError();
    final done = await action();
    final error = party.error;
    if (!done && error != null && mounted) _say(error);
  }

  Future<void> _joinWithCode(WatchPartyController party) => showPartyCodeDialog(
    context,
    onJoin: (code) async {
      party.clearError();
      return await party.join(code) ? null : party.error ?? "Couldn't join that party.";
    },
  );

  Future<void> _return() async {
    final failure = await ref.read(watchPartyOpenerProvider).open();
    if (failure != null && mounted) _say(failure);
  }

  Future<void> _end(WatchPartyController party) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: PrairieColors.bgElevated,
        title: const Text(
          'End this party?',
          style: TextStyle(fontFamily: 'Fraunces', color: PrairieColors.ink),
        ),
        content: const Text('Playback stops for everyone.', style: TextStyle(color: PrairieColors.muted)),
        actions: [
          TextButton.icon(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            icon: const Icon(Icons.close),
            label: const Text('Cancel'),
          ),
          TextButton.icon(
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(Icons.stop_circle_outlined),
            label: const Text('End party'),
          ),
        ],
      ),
    );
    if (sure == true && mounted) await _run(party, party.end);
  }

  @override
  Widget build(BuildContext context) {
    final party = ref.watch(watchPartyProvider).controller;
    final availability = ref.watch(watchPartyAvailabilityProvider);
    final features = ref.watch(watchPartyFeaturesProvider);
    final room = party?.room;
    final ended = party?.ended;

    final Widget body;
    if (party != null && room != null) {
      body = _Room(
        key: const ValueKey('room'),
        party: party,
        room: room,
        rules: PartyRules(room, features),
        run: (action) => _run(party, action),
        onReturn: _return,
        onEnd: () => _end(party),
        onBrowse: () => ref.read(routeProvider.notifier).go(const HomeRoute()),
      );
    } else if (party != null && ended != null) {
      body = _Message(
        key: const ValueKey('ended'),
        text: describePartyEnd(ended),
        actions: [
          if (ended.canRejoin)
            ElevatedButton.icon(
              autofocus: true,
              onPressed: () => _run(party, () => party.join(ended.code)),
              icon: const Icon(Icons.login),
              label: Text(party.busy ? 'Rejoining…' : 'Rejoin'),
            ),
          OutlinedButton.icon(
            autofocus: !ended.canRejoin,
            onPressed: party.dismissEnded,
            icon: const Icon(Icons.check),
            label: const Text('OK'),
          ),
        ],
      );
    } else if (availability.isLoading) {
      body = const Center(child: PrairieLoadingIndicator());
    } else if (availability.hasError) {
      body = _Message(
        key: const ValueKey('error'),
        text: "Couldn't check whether Watch Party is available on this server.",
        actions: [
          ElevatedButton.icon(
            autofocus: true,
            onPressed: () => ref.invalidate(watchPartyAvailabilityProvider),
            icon: const Icon(Icons.refresh),
            label: const Text('Try again'),
          ),
        ],
      );
    } else if (party == null || availability.value?.state != PartyAvailabilityState.available) {
      body = _Message(
        key: const ValueKey('unavailable'),
        text: switch (availability.value?.state) {
          PartyAvailabilityState.notAllowed => "This profile isn't allowed to use Watch Party.",
          PartyAvailabilityState.unsupported => "This server doesn't support Watch Party.",
          _ => 'Watch Party is not available right now.',
        },
        actions: [
          OutlinedButton.icon(
            autofocus: true,
            onPressed: _back,
            icon: const Icon(Icons.arrow_back),
            label: const Text('Back'),
          ),
        ],
      );
    } else {
      body = _Message(
        key: const ValueKey('hub'),
        text: 'Watch together, wherever everyone is. Playing, pausing and skipping stay in step on every screen.',
        actions: [
          if (features.stagedSelection)
            ElevatedButton.icon(
              autofocus: true,
              onPressed: () => _run(party, party.host),
              icon: const Icon(Icons.groups_outlined),
              label: Text(party.busy ? 'Starting…' : 'Host a party'),
            ),
          OutlinedButton.icon(
            autofocus: !features.stagedSelection,
            onPressed: party.busy ? null : () => _joinWithCode(party),
            icon: const Icon(Icons.dialpad),
            label: const Text('Join with a code'),
          ),
        ],
      );
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Watch Party', style: TextStyle(fontFamily: 'Fraunces')),
          leading: BackButton(onPressed: _back),
        ),
        body: body,
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({super.key, required this.text, required this.actions});

  final String text;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 640),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(color: PrairieColors.ink, fontSize: 20, height: 1.4),
          ),
          const SizedBox(height: 28),
          Wrap(spacing: 16, runSpacing: 12, alignment: WrapAlignment.center, children: actions),
        ],
      ),
    ),
  );
}

class _Room extends ConsumerWidget {
  const _Room({
    super.key,
    required this.party,
    required this.room,
    required this.rules,
    required this.run,
    required this.onReturn,
    required this.onEnd,
    required this.onBrowse,
  });

  final WatchPartyController party;
  final PartyRoom room;
  final PartyRules rules;
  final Future<void> Function(Future<bool> Function() action) run;
  final VoidCallback onReturn;
  final VoidCallback onEnd;
  final VoidCallback onBrowse;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: 340,
        child: ListView(padding: const EdgeInsets.fromLTRB(48, 24, 16, 24), children: _invite(ref)),
      ),
      Expanded(
        child: ListView(padding: const EdgeInsets.fromLTRB(24, 24, 48, 24), children: _stage(ref)),
      ),
    ],
  );

  List<Widget> _invite(WidgetRef ref) {
    final server = ref.watch(sessionProvider.select((s) => s?.serverUrl));
    final invite = server == null ? null : partyInviteUrl(server, room.invitePath);
    return [
      const Text('Party code', style: TextStyle(color: PrairieColors.muted)),
      const SizedBox(height: 4),
      Text(
        formatPartyCode(room.code),
        style: const TextStyle(color: PrairieColors.amberBright, fontSize: 32, letterSpacing: 3),
      ),
      if (invite != null) ...[
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerLeft,
          child: QrImageView(data: invite, size: 180, backgroundColor: Colors.white),
        ),
        const SizedBox(height: 8),
        const Text('Scan to join on a phone', style: TextStyle(color: PrairieColors.muted)),
      ],
      const SizedBox(height: 24),
      Text(
        room.members.length == 1 ? '1 person here' : '${room.members.length} people here',
        style: const TextStyle(color: PrairieColors.muted),
      ),
      const SizedBox(height: 8),
      for (final member in room.members) _MemberRow(member: member, lobby: room.inLobby),
    ];
  }

  List<Widget> _stage(WidgetRef ref) {
    final playing = room.phase == PartyPhase.playing;
    final contentId = room.contentId;
    final hostAway = !room.hostConnected;
    // One button takes focus on arrival; which one depends on what is offered.
    final primary = playing
        ? 'return'
        : rules.canStart
        ? 'start'
        : rules.canReady
        ? 'ready'
        : 'browse';
    final ready = room.self?.lobbyReady ?? false;
    return [
      if (!party.connected) const _Note('Reconnecting to the party…'),
      if (hostAway) const _Note('The host is away. The party ends in two minutes unless they return.'),
      if (contentId != null)
        _Title(contentId: contentId, playing: playing)
      else
        Text(
          rules.isHost
              ? 'Nothing picked yet. Browse to a title and choose "Add to party".'
              : room.selectionMode == PartySelectionMode.vote
              ? 'Nothing picked yet. Suggest a title, or vote for one below.'
              : 'Waiting for the host to pick something.',
          style: const TextStyle(color: PrairieColors.ink, fontSize: 20),
        ),
      const SizedBox(height: 20),
      Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          if (playing)
            ElevatedButton.icon(
              autofocus: primary == 'return',
              onPressed: onReturn,
              icon: const Icon(Icons.play_arrow),
              label: const Text('Return to the video'),
            ),
          if (rules.canStart)
            ElevatedButton.icon(
              autofocus: primary == 'start',
              onPressed: () => run(party.start),
              icon: const Icon(Icons.play_arrow),
              label: Text(party.busy ? 'Working…' : 'Start for everyone'),
            ),
          if (rules.canReady)
            ElevatedButton.icon(
              autofocus: primary == 'ready',
              onPressed: () => party.setLobbyReady(!ready),
              icon: Icon(ready ? Icons.check_circle : Icons.circle_outlined),
              label: Text(ready ? "You're ready" : "I'm ready"),
            ),
          if (rules.canStop)
            OutlinedButton.icon(
              onPressed: () => run(party.stop),
              icon: const Icon(Icons.stop),
              label: const Text('Stop for everyone'),
            ),
          OutlinedButton.icon(
            autofocus: primary == 'browse',
            onPressed: onBrowse,
            icon: const Icon(Icons.search),
            label: const Text('Browse for a title'),
          ),
          if (rules.canSwitchMode)
            OutlinedButton.icon(
              onPressed: () => run(
                () => party.setMode(
                  room.selectionMode == PartySelectionMode.vote ? PartySelectionMode.hostPick : PartySelectionMode.vote,
                ),
              ),
              icon: const Icon(Icons.how_to_vote_outlined),
              label: Text(room.selectionMode == PartySelectionMode.vote ? 'Picking: vote' : 'Picking: host'),
            ),
          if (rules.canSetPolicy)
            OutlinedButton.icon(
              onPressed: () => run(
                () => party.setPolicy(
                  room.policy == PartyControlPolicy.guestPlayPause
                      ? PartyControlPolicy.hostOnly
                      : PartyControlPolicy.guestPlayPause,
                ),
              ),
              icon: const Icon(Icons.pause_circle_outline),
              label: Text(
                room.policy == PartyControlPolicy.guestPlayPause ? 'Guests can pause: on' : 'Guests can pause: off',
              ),
            ),
          OutlinedButton.icon(onPressed: party.leave, icon: const Icon(Icons.logout), label: const Text('Leave')),
          if (rules.isHost)
            OutlinedButton.icon(onPressed: onEnd, icon: const Icon(Icons.close), label: const Text('End party')),
        ],
      ),
      if (rules.isHost)
        const _Note('If you leave without ending it, the party ends after two minutes unless you rejoin.'),
      if (party.suggestions.isNotEmpty) ...[
        const SizedBox(height: 28),
        const Text(
          'Suggestions',
          style: TextStyle(fontFamily: 'Fraunces', fontSize: 22, color: PrairieColors.ink),
        ),
        const SizedBox(height: 12),
        for (final suggestion in rankSuggestions(party.suggestions))
          _SuggestionRow(key: ValueKey(suggestion.id), party: party, rules: rules, suggestion: suggestion, run: run),
      ],
    ];
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Text(text, style: const TextStyle(color: PrairieColors.muted)),
  );
}

class _MemberRow extends StatelessWidget {
  const _MemberRow({required this.member, required this.lobby});

  final PartyMember member;
  final bool lobby;

  @override
  Widget build(BuildContext context) {
    final status = !member.connected
        ? 'Away'
        : member.isHost
        ? 'Host'
        : lobby
        ? (member.lobbyReady ? 'Ready' : null)
        : member.isSyncing
        ? 'Catching up'
        : null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              member.isSelf ? '${member.displayName} (you)' : member.displayName,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: member.connected ? PrairieColors.ink : PrairieColors.muted, fontSize: 18),
            ),
          ),
          if (status != null) Text(status, style: const TextStyle(color: PrairieColors.muted)),
        ],
      ),
    );
  }
}

class _Title extends ConsumerWidget {
  const _Title({required this.contentId, required this.playing});

  final String contentId;
  final bool playing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(partyTitleProvider(contentId));
    final watch = detail.valueOrNull;
    final poster = watch?.posterUrl;
    return Row(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Container(
            width: 96,
            height: 144,
            color: PrairieColors.bgSoft,
            child: poster == null
                ? const Icon(Icons.movie_outlined, color: PrairieColors.muted)
                : Image.network(
                    poster,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => const Icon(Icons.movie_outlined, color: PrairieColors.muted),
                  ),
          ),
        ),
        const SizedBox(width: 20),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(playing ? 'Now playing' : 'Up next', style: const TextStyle(color: PrairieColors.muted)),
              const SizedBox(height: 4),
              Text(
                watch?.title ?? (detail.hasError ? 'A title this profile cannot open' : 'Loading…'),
                style: const TextStyle(fontFamily: 'Fraunces', color: PrairieColors.ink, fontSize: 28),
              ),
              if (watch != null && _subtitle(watch).isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(_subtitle(watch), style: const TextStyle(color: PrairieColors.muted, fontSize: 16)),
              ],
            ],
          ),
        ),
      ],
    );
  }

  static String _subtitle(WatchDetail watch) => [
    ?watch.seriesTitle,
    if (watch.seasonNumber != null && watch.episodeNumber != null) 'S${watch.seasonNumber} E${watch.episodeNumber}',
    if (watch.seriesTitle == null && watch.year != null) '${watch.year}',
  ].join(' · ');
}

class _SuggestionRow extends StatelessWidget {
  const _SuggestionRow({
    super.key,
    required this.party,
    required this.rules,
    required this.suggestion,
    required this.run,
  });

  final WatchPartyController party;
  final PartyRules rules;
  final PartySuggestion suggestion;
  final Future<void> Function(Future<bool> Function() action) run;

  @override
  Widget build(BuildContext context) {
    final voted = party.votedFor(suggestion.id);
    final subtitle = suggestion.subtitle;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              subtitle == null || subtitle.isEmpty ? suggestion.title : '${suggestion.title} · $subtitle',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: PrairieColors.ink, fontSize: 18),
            ),
          ),
          if (rules.room.selectionMode == PartySelectionMode.vote) ...[
            Text(
              suggestion.voteCount == 1 ? '1 vote' : '${suggestion.voteCount} votes',
              style: const TextStyle(color: PrairieColors.muted),
            ),
            const SizedBox(width: 12),
          ],
          if (rules.canVote(votesKnown: party.suggestionsKnown))
            TextButton.icon(
              onPressed: () => run(() => party.vote(suggestion.id, voted: !voted)),
              icon: Icon(voted ? Icons.thumb_up : Icons.thumb_up_outlined),
              label: Text(voted ? 'Remove vote' : 'Vote'),
            ),
          if (rules.canPromote)
            TextButton.icon(
              onPressed: () => run(() => party.promote(suggestion.id)),
              icon: const Icon(Icons.playlist_add_check),
              label: const Text('Pick this'),
            ),
          if (rules.canStage)
            TextButton.icon(
              onPressed: () => run(() => party.stage(contentId: suggestion.contentId)),
              icon: const Icon(Icons.playlist_add_check),
              label: const Text('Pick this'),
            ),
          if (rules.canRemove(suggestion))
            TextButton.icon(
              onPressed: () => run(() => party.removeSuggestion(suggestion.id)),
              icon: const Icon(Icons.delete_outline),
              label: const Text('Remove'),
            ),
        ],
      ),
    );
  }
}
