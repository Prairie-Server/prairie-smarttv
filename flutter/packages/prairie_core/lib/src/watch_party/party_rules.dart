import 'watch_party_models.dart';

/// Who may do what in a room. The server decides; these only keep the TV
/// from offering a button that the server would refuse.
class PartyRules {
  const PartyRules(this.room, this.features);

  final PartyRoom room;
  final PartyCapabilities features;

  bool get _lobby => room.phase == PartyPhase.lobby;
  bool get _playing => room.phase == PartyPhase.playing;
  bool get _open => _lobby || _playing;
  bool get _voting => room.selectionMode == PartySelectionMode.vote;

  bool get isHost => room.role == PartyRole.host && room.canManage;

  bool get canStage =>
      isHost && room.confirmedLobby && room.selectionMode == PartySelectionMode.hostPick && features.stagedSelection;
  bool get canStart => isHost && _lobby && room.contentId != null && features.stagedSelection;
  bool get canStop => isHost && _playing && features.stopPlayback;
  bool get canSwitchMode => isHost && _lobby && features.selectionModeSwitch;
  bool get canSetPolicy => isHost && _open;
  bool get canReady => room.role == PartyRole.guest && _lobby && features.lobbyReady;
  bool get canSuggest => room.role != PartyRole.unknown && _open;
  bool get canPromote => isHost && _lobby && _voting && features.voteHostOverride;

  bool canVote({required bool votesKnown}) => _voting && _open && votesKnown;

  bool canRemove(PartySuggestion suggestion) {
    if (isHost) return true;
    final self = room.self;
    return self != null &&
        self.userId.isNotEmpty &&
        self.userId == suggestion.suggesterUserId &&
        self.profileId == suggestion.suggesterProfileId;
  }
}

/// What the detail page's Watch Party button does.
enum PartyTitleAction {
  host('Watch Party'),
  stage('Add to party'),
  suggest('Suggest to party');

  const PartyTitleAction(this.label);

  final String label;
}

/// Null hides the button. Without [room] the title can open a new party.
PartyTitleAction? partyTitleAction(PartyRoom? room, PartyCapabilities features) {
  if (room == null) return features.stagedSelection ? PartyTitleAction.host : null;
  final rules = PartyRules(room, features);
  if (rules.canStage) return PartyTitleAction.stage;
  return rules.canSuggest ? PartyTitleAction.suggest : null;
}

/// "Ana", "Ana and Ben", "Ana, Ben, and Cy", "Ana, Ben, and 3 others".
String partyNames(List<PartyMember> members) {
  final names = [for (final member in members) member.displayName];
  return switch (names.length) {
    0 => '',
    1 => names[0],
    2 => '${names[0]} and ${names[1]}',
    3 => '${names[0]}, ${names[1]}, and ${names[2]}',
    _ => '${names[0]}, ${names[1]}, and ${names.length - 2} others',
  };
}

/// Shown over the video while the room holds for people still loading.
String? partyWaitingLine(PartyRoom room) {
  if (room.phase != PartyPhase.playing || room.playbackState != PartyPlaybackState.waiting) return null;
  final late = room.members.where((m) => !m.isSelf && m.connected && m.isSyncing).toList();
  return late.isEmpty ? 'Waiting for the party…' : 'Waiting for ${partyNames(late)}…';
}
