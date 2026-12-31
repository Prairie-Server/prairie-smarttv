import 'package:flutter_test/flutter_test.dart';
import 'package:prairie_core/src/watch_party/reload_budget.dart';
import 'package:prairie_core/src/watch_party/room_clock.dart';
import 'package:prairie_core/src/watch_party/room_link.dart';
import 'package:prairie_core/src/watch_party/room_playback_binding.dart';
import 'package:prairie_core/src/watch_party/watch_party_controller.dart' show ReceivedCommand;
import 'package:prairie_core/src/watch_party/watch_party_models.dart';

import 'party_fixtures.dart';

const _serverOffset = 1000000;

class _Link implements RoomLink {
  _Link(this.world) {
    clock = RoomClock(now: () => world.now);
  }

  final _World world;
  final frames = <Map<String, Object?>>[];

  @override
  late final RoomClock clock;
  @override
  PartyRoom? room = partyRoom();
  @override
  bool connected = true;
  @override
  int connection = 1;
  @override
  String? echoedSessionId;

  /// Whether the server confirms an attached session.
  bool echoes = true;

  @override
  bool send(Map<String, Object?> frame) {
    if (!connected) return false;
    frames.add(frame);
    if (echoes && frame['type'] == 'attach_session') echoedSessionId = frame['session_id'] as String;
    return true;
  }

  void sync() => clock.addSample(
    sentAtMs: world.now,
    receivedAtMs: world.now,
    serverReceivedAtMs: world.now + _serverOffset + 0.0,
    serverSentAtMs: world.now + _serverOffset + 0.0,
  );

  Iterable<Map<String, Object?>> of(String type) => frames.where((f) => f['type'] == type);
}

class _Player implements RoomPlayerPort {
  bool loaded = true;
  String session = 's1';
  int revision = 1;
  double position = 0;
  double duration = 6000;
  bool playing = false;
  RoomPlayerState state = RoomPlayerState.ready;
  bool seekPending = false;
  double bufferedTo = 10000;

  /// How far short of its target a seek lands.
  double seekLoss = 0;
  final seeks = <double>[];

  @override
  RoomPlayerSample? sample() => !loaded
      ? null
      : RoomPlayerSample(
          sessionId: session,
          selectionRevision: revision,
          positionSeconds: position,
          durationSeconds: duration,
          playWhenReady: playing,
          isPlaying: playing && state == RoomPlayerState.ready,
          state: state,
          seekPending: seekPending,
        );

  @override
  void seekTo(double seconds) {
    seeks.add(seconds);
    position = seconds - seekLoss;
  }

  @override
  void setPlaying(bool playing) => this.playing = playing;

  @override
  bool isBuffered(double seconds) => seconds <= bufferedTo;
}

/// A hand-cranked clock with a player that really advances.
class _World {
  _World({bool sync = true}) {
    link = _Link(this);
    if (sync) link.sync();
    binding = RoomPlaybackBinding(link: link, player: player, onNotice: notices.add);
  }

  int now = 5000;
  late final _Link link;
  final player = _Player();
  final notices = <RoomNotice>[];
  late final RoomPlaybackBinding binding;
  var _id = 0;

  int get serverNow => now + _serverOffset;

  void run(int ms) {
    for (var passed = 0; passed < ms; passed += 50) {
      now += 50;
      if (player.playing && player.state == RoomPlayerState.ready && !player.seekPending) player.position += 0.05;
      if (now % 250 == 0) binding.tick();
    }
  }

  void command(
    PartyAction action,
    double position, {
    PartyPlaybackState state = PartyPlaybackState.playing,
    int inMs = 0,
    int revision = 1,
    int? connection,
    String? id,
    String? session,
  }) => binding.accept(
    ReceivedCommand(
      PartyCommand(
        id: id ?? 'c${++_id}',
        sessionId: session,
        selectionRevision: revision,
        action: action,
        positionSeconds: position,
        executeAtMs: serverNow + inMs,
        state: state,
      ),
      connection ?? link.connection,
    ),
  );

  void attach() {
    binding.tick();
    run(250);
  }
}

void main() {
  test('attaches the session and stays quiet until the server confirms it', () {
    final w = _World();
    w.link.echoes = false;
    w.run(1500);
    expect(w.link.of('attach_session').single['session_id'], 's1');
    expect(w.link.of('state_report'), isEmpty);
    w.run(1000);
    expect(w.link.of('attach_session'), hasLength(2));
    w.link.echoedSessionId = 's1';
    w.run(250);
    expect(w.link.of('state_report'), isNotEmpty);
  });

  test('attaches again after a reconnect', () {
    final w = _World()..attach();
    w.link
      ..connection = 2
      ..echoedSessionId = null;
    w.run(250);
    expect(w.link.of('attach_session'), hasLength(2));
  });

  test('waits for the time the command names, then plays', () {
    final w = _World()..attach();
    w.command(PartyAction.play, 0, inMs: 1000);
    w.run(750);
    expect(w.player.playing, isFalse);
    w.run(500);
    expect(w.player.playing, isTrue);
    expect(w.player.seeks, isEmpty);
  });

  test('a late member seeks to where the room is now', () {
    final w = _World()..attach();
    w.command(PartyAction.play, 100, inMs: -20000);
    w.binding.tick();
    expect(w.player.playing, isTrue);
    expect(w.player.seeks.single, closeTo(120, 0.3));
  });

  test('ignores repeats, old connections and other titles', () {
    final w = _World()..attach();
    w.command(PartyAction.play, 0, id: 'a');
    w.run(250);
    w.command(PartyAction.pause, 0, id: 'a', state: PartyPlaybackState.paused);
    w.command(PartyAction.pause, 0, connection: 0, state: PartyPlaybackState.paused);
    w.command(PartyAction.pause, 0, revision: 9, state: PartyPlaybackState.paused);
    w.command(PartyAction.pause, 0, session: 'other', state: PartyPlaybackState.paused);
    w.run(500);
    expect(w.player.playing, isTrue);
  });

  test('a waiting seek pauses, lands and reports ready until the room confirms', () {
    final w = _World()..attach();
    w.player.playing = true;
    w.command(PartyAction.seek, 300, state: PartyPlaybackState.waiting, id: 'seek');
    w.binding.tick();
    expect(w.player.playing, isFalse);
    expect(w.player.position, 300);
    w.run(1000);
    final ready = w.link.of('ready').toList();
    expect(ready.length, greaterThanOrEqualTo(2));
    expect(ready.first, containsPair('command_id', 'seek'));
    expect(w.link.of('state_report').last, containsPair('is_ready', true));

    w.link.room = partyRoom(playbackState: 'waiting', selfReady: true);
    w.run(250);
    final sent = w.link.of('ready').length;
    w.run(2000);
    expect(w.link.of('ready'), hasLength(sent));
  });

  test('does not report ready while the seek is still landing', () {
    final w = _World()..attach();
    w.command(PartyAction.seek, 300, state: PartyPlaybackState.waiting);
    w.binding.tick();
    w.player.seekPending = true;
    w.link.frames.clear();
    w.run(2000);
    expect(w.link.of('ready'), isEmpty);
    w.player.seekPending = false;
    w.run(250);
    expect(w.link.of('ready'), isNotEmpty);
  });

  test('a command waits for the player of its title', () {
    final w = _World()..attach();
    w.link.room = partyRoom(revision: 2);
    w.command(PartyAction.play, 0, revision: 2);
    w.run(6000);
    expect(w.player.playing, isFalse);
    w.player.loaded = false;
    w.run(500);
    w.player
      ..loaded = true
      ..session = 's2'
      ..revision = 2;
    // The retry runs on a real timer, so the room's next copy stands in for it.
    w.command(PartyAction.play, 0, revision: 2, inMs: 0);
    w.run(250);
    expect(w.player.playing, isTrue);
  });

  test('corrects drift by seeking, but leaves small drift alone', () {
    final w = _World()..attach();
    w.command(PartyAction.play, 0);
    w.run(2000);
    w.player.position -= 0.5;
    w.run(3000);
    expect(w.player.seeks, isEmpty);
    w.player.position -= 2;
    w.run(2000);
    expect(w.player.seeks, hasLength(1));
    const expected = 7.0;
    expect(w.player.position, closeTo(expected, 0.5));
  });

  test('learns how far seeks fall short', () {
    final w = _World()..attach();
    w.player.seekLoss = 1.5;
    w.command(PartyAction.play, 0);
    w.run(2000);
    w.player.position -= 3;
    w.run(10000);
    expect(w.player.seeks.length, 2);
    expect(w.player.position, closeTo(12, 0.6));
  });

  test('restarts an unreachable stream only within its budget', () {
    final w = _World()..attach();
    w.command(PartyAction.play, 0);
    w.run(2000);
    w.player.bufferedTo = 50;
    w.command(PartyAction.play, 500);
    w.run(250);
    expect(w.player.seeks, hasLength(1));
    w.run(500);
    w.player.position = 400;
    w.run(4000);
    expect(w.player.seeks, hasLength(1));
    w.run(8000);
    expect(w.player.seeks, hasLength(2));
  });

  test('viewer input is a request; the player does not move by itself', () {
    final w = _World()..attach();
    expect(w.binding.requestSeek(90), RoomRequestResult.sent);
    expect(w.player.seeks, isEmpty);
    expect(w.binding.pendingSeekSeconds, 90);
    expect(w.link.of('transport_request').single, {
      'type': 'transport_request',
      'action': 'seek',
      'position_seconds': 90.0,
      'is_paused': false,
    });
    w.command(PartyAction.seek, 90, state: PartyPlaybackState.waiting);
    w.binding.tick();
    expect(w.binding.pendingSeekSeconds, isNull);
    expect(w.player.position, 90);
  });

  test('an unanswered seek is forgotten', () {
    final w = _World()..attach();
    w.binding.requestSeek(90);
    w.run(5250);
    expect(w.binding.pendingSeekSeconds, isNull);
  });

  test('guests without control are refused, and offline requests say so', () {
    final w = _World()..attach();
    w.link.room = partyRoom(role: 'guest', control: false);
    expect(w.binding.requestPlaying(false), RoomRequestResult.denied);
    expect(w.binding.requestSeek(10), RoomRequestResult.denied);
    w.link.room = partyRoom();
    w.link.connected = false;
    expect(w.binding.requestPlaying(false), RoomRequestResult.reconnecting);
    w.link.room = partyRoom(phase: 'lobby');
    expect(w.binding.requestPlaying(false), RoomRequestResult.notInRoom);
    expect(w.notices, [RoomNotice.denied, RoomNotice.denied, RoomNotice.reconnecting]);
  });

  test('stays paused without a server clock, and says so once', () {
    final w = _World(sync: false)..attach();
    w.player.playing = true;
    w.command(PartyAction.play, 0);
    expect(w.player.playing, isFalse);
    w.link.sync();
    w.command(PartyAction.play, 0);
    w.run(250);
    expect(w.player.playing, isTrue);
  });

  test('says when it is buffering, once per stall', () {
    final w = _World()..attach();
    w.command(PartyAction.play, 0);
    w.run(1000);
    w.player.state = RoomPlayerState.buffering;
    w.run(1500);
    expect(w.link.of('buffering'), isEmpty);
    w.run(3000);
    expect(w.link.of('buffering'), hasLength(1));
  });

  test('reports carry the last command the player has carried out', () {
    final w = _World()..attach();
    w.command(PartyAction.play, 0, id: 'go');
    w.run(4000);
    final report = w.link.of('state_report').last;
    expect(report, containsPair('command_id', 'go'));
    expect(report, containsPair('is_paused', false));
    expect(report.containsKey('is_ready'), isFalse);
  });

  test('a member catching up says when it is ready', () {
    final w = _World();
    w.link.room = partyRoom(selfBuffering: true);
    w.run(1500);
    expect(w.link.room!.selfCatchingUp, isTrue);
    expect(w.link.of('ready'), isNotEmpty);
  });

  test('leaves the player alone in the lobby', () {
    final w = _World();
    w.link.room = partyRoom(phase: 'lobby', playbackState: 'idle');
    w.run(3000);
    expect(w.link.frames, isEmpty);
  });

  test('the restart budget backs off, aims ahead and settles', () {
    final budget = ReloadBudget();
    expect(budget.begin(100, 0), 100);
    expect(budget.allows(5000), isFalse);
    budget.land(4000);
    expect(budget.allows(13000), isFalse);
    expect(budget.allows(14000), isTrue);
    expect(budget.begin(200, 14000), 204);
    budget.expire(20000);
    expect(budget.inFlight, isTrue);
    budget.expire(44000);
    expect(budget.allows(63000), isFalse);
    expect(budget.allows(64000), isTrue);
    budget.settle();
    expect(budget.begin(300, 44001, durationSeconds: 303), 303);
  });
}
