/// Watch Party wire models (`/api/v2/watch-together` and the
/// `prairie.room.v2` room socket). Mirrors the Android client's models:
/// unknown enum values fall back to `unknown` so a newer server never breaks
/// decoding, while a frame that cannot be trusted throws [FormatException] and
/// makes the controller re-read the room.
library;

enum PartyPhase { lobby, playing, ended, unknown }

enum PartyPlaybackState { idle, waiting, paused, playing, unknown }

enum PartySelectionMode { hostPick, vote, unknown }

enum PartyControlPolicy { hostOnly, guestPlayPause, unknown }

enum PartyRole { host, guest, unknown }

enum PartyAction { play, pause, seek }

extension PartySelectionModeWire on PartySelectionMode {
  String get wire => this == PartySelectionMode.vote ? 'vote' : 'host_pick';
}

extension PartyControlPolicyWire on PartyControlPolicy {
  String get wire => this == PartyControlPolicy.guestPlayPause ? 'guest_play_pause' : 'host_only';
}

PartyPhase _phase(Object? v) => switch (v) {
  'lobby' => PartyPhase.lobby,
  'playing' => PartyPhase.playing,
  'ended' => PartyPhase.ended,
  _ => PartyPhase.unknown,
};

PartyPlaybackState _playbackState(Object? v) => switch (v) {
  'idle' => PartyPlaybackState.idle,
  'waiting' => PartyPlaybackState.waiting,
  'paused' => PartyPlaybackState.paused,
  'playing' => PartyPlaybackState.playing,
  _ => PartyPlaybackState.unknown,
};

int? _int(Object? v) => v is num ? v.toInt() : (v is String ? int.tryParse(v) : null);

double? _double(Object? v) {
  final value = v is num ? v.toDouble() : null;
  return value != null && value.isFinite ? value : null;
}

String? _text(Object? v) {
  // Account ids are strings over HTTP and numbers on the socket.
  final text = v is String ? v.trim() : (v is num ? '${v.toInt()}' : '');
  return text.isEmpty ? null : text;
}

List<Map<String, dynamic>> _maps(Object? v) => v is List ? v.whereType<Map<String, dynamic>>().toList() : const [];

class PartyMember {
  const PartyMember({
    required this.userId,
    required this.profileId,
    required this.displayName,
    this.isHost = false,
    this.isSelf = false,
    this.connected = false,
    this.lobbyReady = false,
    this.isReady = false,
    this.isBuffering = false,
    this.isSyncing = false,
  });

  final String userId;
  final String profileId;
  final String displayName;
  final bool isHost;
  final bool isSelf;
  final bool connected;
  final bool lobbyReady;
  final bool isReady;
  final bool isBuffering;
  final bool isSyncing;

  factory PartyMember.fromJson(Map<String, dynamic> json) => PartyMember(
    userId: _text(json['user_id']) ?? '',
    profileId: _text(json['profile_id']) ?? '',
    displayName: _text(json['display_name']) ?? 'Guest',
    isHost: json['is_host'] == true,
    isSelf: json['is_self'] == true,
    connected: json['connected'] == true,
    lobbyReady: json['lobby_ready'] == true,
    isReady: json['is_ready'] == true,
    isBuffering: json['is_buffering'] == true,
    isSyncing: json['is_syncing'] == true,
  );
}

/// The room as this member sees it.
class PartyRoom {
  const PartyRoom({
    required this.roomId,
    this.phase = PartyPhase.unknown,
    this.playbackState = PartyPlaybackState.unknown,
    this.selectionMode = PartySelectionMode.unknown,
    this.selectionRevision = 0,
    this.contentId,
    this.fileId,
    this.libraryId,
    this.code = '',
    this.policy = PartyControlPolicy.unknown,
    this.isPaused = true,
    this.anchorSeconds = 0,
    this.generation = 0,
    this.memberCount = 0,
    this.hostConnected = false,
    this.role = PartyRole.unknown,
    this.canControlTransport = false,
    this.canManage = false,
    this.canSeek,
    this.ignoreWait = false,
    this.attachedSessionId,
    this.invitePath,
    this.members = const [],
    this.hasUpNext = false,
    this.preparationPending = false,
  });

  final String roomId;
  final PartyPhase phase;
  final PartyPlaybackState playbackState;
  final PartySelectionMode selectionMode;

  /// The playback epoch: changes when the room moves to another title.
  final int selectionRevision;
  final String? contentId;
  final int? fileId;
  final int? libraryId;
  final String code;
  final PartyControlPolicy policy;
  final bool isPaused;

  /// The shared position, already projected to the moment the server sent it.
  final double anchorSeconds;

  /// Orders snapshots.
  final int generation;
  final int memberCount;
  final bool hostConnected;
  final PartyRole role;
  final bool canControlTransport;
  final bool canManage;
  final bool? canSeek;
  final bool ignoreWait;
  final String? attachedSessionId;

  /// Only sent to the host.
  final String? invitePath;
  final List<PartyMember> members;
  final bool hasUpNext;
  final bool preparationPending;

  factory PartyRoom.fromJson(Map<String, dynamic> json) {
    final id = _text(json['room_id']);
    if (id == null) throw const FormatException('room without room_id');
    return PartyRoom(
      roomId: id,
      phase: _phase(json['phase']),
      playbackState: _playbackState(json['playback_state']),
      selectionMode: switch (json['selection_mode']) {
        'host_pick' => PartySelectionMode.hostPick,
        'vote' => PartySelectionMode.vote,
        _ => PartySelectionMode.unknown,
      },
      selectionRevision: _int(json['selection_revision']) ?? 0,
      contentId: _text(json['selected_content_id']),
      fileId: _int(json['selected_file_id']),
      libraryId: _int(json['selected_library_id']),
      code: _text(json['code']) ?? '',
      policy: switch (json['guest_control_policy']) {
        'host_only' => PartyControlPolicy.hostOnly,
        'guest_play_pause' => PartyControlPolicy.guestPlayPause,
        _ => PartyControlPolicy.unknown,
      },
      isPaused: json['is_paused'] != false,
      anchorSeconds: _double(json['anchor_position_seconds']) ?? 0,
      generation: _int(json['generation']) ?? 0,
      memberCount: _int(json['member_count']) ?? 0,
      hostConnected: json['host_connected'] == true,
      role: switch (json['self_role']) {
        'host' => PartyRole.host,
        'guest' => PartyRole.guest,
        _ => PartyRole.unknown,
      },
      canControlTransport: json['self_can_control_transport'] == true,
      canManage: json['self_can_manage_room'] == true,
      canSeek: json['self_can_seek'] is bool ? json['self_can_seek'] as bool : null,
      ignoreWait: json['self_ignore_wait'] == true,
      attachedSessionId: _text(json['attached_session_id']),
      invitePath: _text(json['invite_path']),
      members: [for (final m in _maps(json['members'])) PartyMember.fromJson(m)],
      hasUpNext: json['up_next'] is Map,
      preparationPending: json['preparation_pending'] == true,
    );
  }

  PartyMember? get self => members.where((m) => m.isSelf).firstOrNull;

  bool get isHost => role == PartyRole.host && canManage;
  bool get isPlaying => phase == PartyPhase.playing;
  bool get inLobby => phase == PartyPhase.lobby;
  bool get confirmedLobby => inLobby && !preparationPending;

  /// Play and pause go to the whole room, so they need the room's permission.
  bool get mayPlayPause => isPlaying && !hasUpNext && canControlTransport;
  bool get maySeek => isPlaying && !hasUpNext && (canSeek ?? (role == PartyRole.host && canControlTransport));

  /// The room went on without this member (it joined late or stalled): it must
  /// say `ready` again once it can play.
  bool get selfCatchingUp =>
      isPlaying &&
      (playbackState == PartyPlaybackState.playing || playbackState == PartyPlaybackState.paused) &&
      (ignoreWait || (self?.isBuffering ?? false));
}

class PartySuggestion {
  const PartySuggestion({
    required this.id,
    required this.contentId,
    required this.title,
    this.roomId = '',
    this.suggesterUserId = '',
    this.suggesterProfileId = '',
    this.subtitle,
    this.voteCount = 0,
    this.votedByMe = false,
    this.createdAt = '',
  });

  final String id;
  final String roomId;
  final String contentId;
  final String title;
  final String suggesterUserId;
  final String suggesterProfileId;
  final String? subtitle;
  final int voteCount;

  /// Personal only over HTTP; socket broadcasts always say false.
  final bool votedByMe;
  final String createdAt;

  factory PartySuggestion.fromJson(Map<String, dynamic> json) => PartySuggestion(
    id: _text(json['id']) ?? '',
    roomId: _text(json['room_id']) ?? '',
    contentId: _text(json['content_id']) ?? '',
    title: _text(json['title']) ?? 'Untitled',
    suggesterUserId: _text(json['suggester_user_id']) ?? '',
    suggesterProfileId: _text(json['suggester_profile_id']) ?? '',
    subtitle: _text(json['subtitle']),
    voteCount: _int(json['vote_count']) ?? 0,
    votedByMe: json['voted_by_me'] == true,
    createdAt: _text(json['created_at']) ?? '',
  );
}

/// Most votes first, then oldest.
List<PartySuggestion> rankSuggestions(Iterable<PartySuggestion> items) => items.toList()
  ..sort((a, b) {
    final votes = b.voteCount.compareTo(a.voteCount);
    if (votes != 0) return votes;
    final created = a.createdAt.compareTo(b.createdAt);
    return created != 0 ? created : a.id.compareTo(b.id);
  });

/// A play, pause or seek every member applies at [executeAtMs] (server time).
class PartyCommand {
  const PartyCommand({
    required this.id,
    required this.selectionRevision,
    required this.action,
    required this.positionSeconds,
    required this.executeAtMs,
    required this.state,
    this.sessionId,
  });

  final String id;
  final String? sessionId;
  final int selectionRevision;
  final PartyAction action;

  /// The room's position at [executeAtMs].
  final double positionSeconds;
  final int executeAtMs;
  final PartyPlaybackState state;

  factory PartyCommand.fromJson(Map<String, dynamic> json) {
    final action = switch (json['action']) {
      'play' => PartyAction.play,
      'pause' => PartyAction.pause,
      'seek' => PartyAction.seek,
      _ => throw const FormatException('unknown transport action'),
    };
    final state = _playbackState(json['playback_state']);
    final position = _double(json['position_seconds']);
    final executeAt = DateTime.tryParse('${json['execute_at'] ?? ''}');
    if (state == PartyPlaybackState.unknown || position == null || position < 0 || executeAt == null) {
      throw const FormatException('unusable transport command');
    }
    return PartyCommand(
      id: _text(json['command_id']) ?? '',
      sessionId: _text(json['session_id']),
      selectionRevision: _int(json['selection_revision']) ?? 0,
      action: action,
      positionSeconds: position,
      executeAtMs: executeAt.millisecondsSinceEpoch,
      state: state,
    );
  }
}

/// `GET /watch-together/capabilities`.
class PartyCapabilities {
  const PartyCapabilities({
    this.state = '',
    this.allowed,
    this.stagedSelection = false,
    this.lobbyReady = false,
    this.connectionReplaced = false,
    this.selectionModeSwitch = false,
    this.voteHostOverride = false,
    this.stopPlayback = false,
    this.socketProtocol = '',
  });

  final String state;
  final bool? allowed;
  final bool stagedSelection;
  final bool lobbyReady;
  final bool connectionReplaced;
  final bool selectionModeSwitch;
  final bool voteHostOverride;
  final bool stopPlayback;
  final String socketProtocol;

  static const roomProtocol = 'prairie.room.v2';

  factory PartyCapabilities.fromJson(Map<String, dynamic> json) => PartyCapabilities(
    state: _text(json['state']) ?? '',
    allowed: json['allowed'] is bool ? json['allowed'] as bool : null,
    stagedSelection: json['staged_selection'] == true,
    lobbyReady: json['lobby_ready'] == true,
    connectionReplaced: json['connection_replaced'] == true,
    selectionModeSwitch: json['selection_mode_switch'] == true,
    voteHostOverride: json['vote_host_override'] == true,
    stopPlayback: json['stop_playback'] == true,
    socketProtocol: _text(json['socket_protocol']) ?? '',
  );

  bool get supported => state == 'available' && socketProtocol == roomProtocol && connectionReplaced;
}

/// Letters and digits a party code can hold; I, O, 0 and 1 look too alike.
const partyCodeAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const partyCodeLength = 8;

/// A typed invite code without its spacing, or null when it can't be one.
/// Leaves out I, O, 0 and 1, which codes never use.
String? normalizePartyCode(String input) {
  final code = input.replaceAll(RegExp(r'[\s-]'), '').toUpperCase();
  if (code.length != partyCodeLength) return null;
  return code.split('').every(partyCodeAlphabet.contains) ? code : null;
}

/// `ABCD 2345`, the way the other apps show it.
String formatPartyCode(String code) =>
    code.length == partyCodeLength ? '${code.substring(0, 4)} ${code.substring(4)}' : code;

/// The link the host's QR code opens, or null when the server gave none.
String? partyInviteUrl(String serverUrl, String? invitePath) {
  if (invitePath == null || !invitePath.startsWith('/rooms/join?')) return null;
  return '${serverUrl.replaceFirst(RegExp(r'/+$'), '')}$invitePath';
}
