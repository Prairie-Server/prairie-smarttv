import 'package:flutter_test/flutter_test.dart';
import 'package:prairie_core/src/watch_party/party_rules.dart';
import 'package:prairie_core/src/watch_party/watch_party_models.dart';

import 'party_fixtures.dart';

const _all = PartyCapabilities(
  allowed: true,
  stagedSelection: true,
  lobbyReady: true,
  selectionModeSwitch: true,
  voteHostOverride: true,
  stopPlayback: true,
);

PartyRoom _room(Map<String, dynamic> json) => PartyRoom.fromJson(json);

PartySuggestion _suggestion(String user, String profile) => PartySuggestion.fromJson({
  'id': 's1',
  'room_id': 'room-1',
  'content_id': 'movie:ran',
  'title': 'Ran',
  'suggester_user_id': user,
  'suggester_profile_id': profile,
});

PartyMember _member(String name, {bool syncing = false, bool self = false, bool connected = true}) =>
    PartyMember.fromJson({
      'user_id': name,
      'display_name': name,
      'is_self': self,
      'connected': connected,
      'is_syncing': syncing,
    });

void main() {
  test('a host in the lobby may stage, start and change the room, not stop', () {
    final rules = PartyRules(_room(roomJson(phase: 'lobby', playbackState: 'idle')), _all);
    expect(rules.canStage, isTrue);
    expect(rules.canStart, isTrue);
    expect(rules.canSwitchMode, isTrue);
    expect(rules.canSetPolicy, isTrue);
    expect(rules.canStop, isFalse);
    expect(rules.canReady, isFalse);
  });

  test('nothing can start before a title is picked', () {
    final room = _room(roomJson(phase: 'lobby', playbackState: 'idle', contentId: null));
    expect(PartyRules(room, _all).canStart, isFalse);
  });

  test('a playing host may only stop', () {
    final rules = PartyRules(_room(roomJson()), _all);
    expect(rules.canStop, isTrue);
    expect(rules.canStage, isFalse);
    expect(rules.canStart, isFalse);
    expect(rules.canSwitchMode, isFalse);
  });

  test('a guest may get ready and suggest, not manage', () {
    final rules = PartyRules(_room(roomJson(phase: 'lobby', playbackState: 'idle', role: 'guest')), _all);
    expect(rules.canReady, isTrue);
    expect(rules.canSuggest, isTrue);
    expect(rules.canStart, isFalse);
    expect(rules.canSetPolicy, isFalse);
  });

  test('features the server lacks are not offered', () {
    final rules = PartyRules(_room(roomJson(phase: 'lobby', playbackState: 'idle')), const PartyCapabilities());
    expect(rules.canStage, isFalse);
    expect(rules.canStart, isFalse);
    expect(rules.canSwitchMode, isFalse);
  });

  test('votes need vote mode and known personal votes', () {
    final vote = PartyRules(_room(roomJson(phase: 'lobby', playbackState: 'idle', mode: 'vote')), _all);
    expect(vote.canVote(votesKnown: true), isTrue);
    expect(vote.canVote(votesKnown: false), isFalse);
    expect(vote.canPromote, isTrue);
    expect(vote.canStage, isFalse);
    expect(PartyRules(_room(roomJson(phase: 'lobby')), _all).canVote(votesKnown: true), isFalse);
  });

  test('a suggestion is removed by the host or by the same profile', () {
    final guest = PartyRules(_room(roomJson(role: 'guest')), _all);
    expect(guest.canRemove(_suggestion('1', 'p1')), isTrue);
    expect(guest.canRemove(_suggestion('1', 'p2')), isFalse);
    expect(guest.canRemove(_suggestion('2', 'p2')), isFalse);
    expect(PartyRules(_room(roomJson()), _all).canRemove(_suggestion('2', 'p2')), isTrue);
  });

  test('the title button follows the room', () {
    expect(partyTitleAction(null, _all), PartyTitleAction.host);
    expect(partyTitleAction(null, const PartyCapabilities()), isNull);
    expect(partyTitleAction(_room(roomJson(phase: 'lobby', playbackState: 'idle')), _all), PartyTitleAction.stage);
    expect(partyTitleAction(_room(roomJson(role: 'guest')), _all), PartyTitleAction.suggest);
    expect(partyTitleAction(_room(roomJson(phase: 'ended')), _all), isNull);
  });

  test('names read as a sentence', () {
    expect(partyNames([]), '');
    expect(partyNames([_member('Ana')]), 'Ana');
    expect(partyNames([_member('Ana'), _member(' ')]), 'Ana and Guest');
    expect(partyNames([_member('Ana'), _member('Ben'), _member('Cy')]), 'Ana, Ben, and Cy');
    expect(partyNames([for (final n in 'ABCDE'.split('')) _member(n)]), 'A, B, and 3 others');
  });

  test('the waiting line names who is still loading', () {
    PartyRoom waiting(List<Map<String, dynamic>> members) =>
        _room({...roomJson(playbackState: 'waiting'), 'members': members});
    expect(partyWaitingLine(partyRoom()), isNull);
    expect(partyWaitingLine(waiting([])), 'Waiting for the party…');
    expect(
      partyWaitingLine(
        waiting([
          {'user_id': '1', 'display_name': 'Me', 'is_self': true, 'connected': true, 'is_syncing': true},
          {'user_id': '2', 'display_name': 'Sam', 'connected': true, 'is_syncing': true},
          {'user_id': '3', 'display_name': 'Gone', 'connected': false, 'is_syncing': true},
        ]),
      ),
      'Waiting for Sam…',
    );
  });
}
