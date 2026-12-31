import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_error.dart';
import '../api/watch_api.dart';
import '../models/watch_detail.dart';
import '../watch_party/watch_party_api.dart';
import '../watch_party/watch_party_controller.dart';
import '../watch_party/watch_party_models.dart';
import 'session_provider.dart';

/// The signed-in profile a room belongs to; a new one means a new membership.
/// Null until a profile is picked, since the server answers per profile.
final _partyOwnerProvider = Provider<(String, String)?>((ref) {
  return ref.watch(
    sessionProvider.select((s) => s == null || s.profileId.isEmpty ? null : (s.serverUrl, s.profileId)),
  );
});

final watchPartyApiProvider = Provider<WatchPartyApi>(
  (ref) => WatchPartyApi(
    ref.watch(apiClientProvider),
    () => ref.read(sessionProvider) ?? (throw ApiError('You are signed out.', 401)),
  ),
);

/// Whether this server and profile can use Watch Party. Null while no
/// profile is signed in; an error means the question could not be answered.
final watchPartyAvailabilityProvider = FutureProvider<PartyAvailability?>((ref) async {
  if (ref.watch(_partyOwnerProvider) == null) return null;
  return ref.watch(watchPartyApiProvider).availability();
});

/// Whether to show the ways in. A failed check still shows them, since the
/// Watch Party screen offers to try again.
final watchPartyVisibleProvider = Provider<bool>((ref) {
  if (ref.watch(_partyOwnerProvider) == null) return false;
  final availability = ref.watch(watchPartyAvailabilityProvider);
  if (availability.hasError) return true;
  return availability.valueOrNull?.state == PartyAvailabilityState.available;
});

final watchPartyFeaturesProvider = Provider<PartyCapabilities>(
  (ref) => ref.watch(watchPartyAvailabilityProvider).valueOrNull?.features ?? const PartyCapabilities(),
);

/// The one party this TV can be in. Null while no profile is signed
/// in; switching profile or server leaves the party.
final watchPartyProvider = ChangeNotifierProvider<WatchPartyHolder>((ref) {
  if (ref.watch(_partyOwnerProvider) == null) return WatchPartyHolder(null);
  return WatchPartyHolder(
    WatchPartyController(api: ref.watch(watchPartyApiProvider), userAgent: ref.read(clientIdentityProvider).userAgent),
  );
});

/// Holds the controller so that having no party is a normal value.
class WatchPartyHolder extends ChangeNotifier {
  WatchPartyHolder(this.controller) {
    controller?.addListener(notifyListeners);
  }

  final WatchPartyController? controller;

  PartyRoom? get room => controller?.room;

  @override
  void dispose() {
    controller?.removeListener(notifyListeners);
    controller?.dispose();
    super.dispose();
  }
}

/// Title and artwork of what the room has picked.
final partyTitleProvider = FutureProvider.autoDispose.family<WatchDetail, String>((ref, contentId) {
  final session = ref.read(sessionProvider);
  if (session == null) throw ApiError('You are signed out.', 401);
  return fetchWatchDetail(ref.read(apiClientProvider), session, contentId);
});
