import 'room_clock.dart';
import 'watch_party_models.dart';

/// What the player binding needs from the room connection.
abstract interface class RoomLink {
  PartyRoom? get room;

  bool get connected;

  /// Counts sockets, so a reconnect is never mistaken for the same connection.
  int get connection;

  /// The playback session the server says this member has attached.
  String? get echoedSessionId;

  RoomClock get clock;

  /// False when the frame could not be handed to an open connection.
  bool send(Map<String, Object?> frame);
}
