import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_error.dart';
import '../api/watch_api.dart';
import '../models/watch_detail.dart';
import '../watch_party/watch_party_api.dart';
import '../watch_party/watch_party_controller.dart';
import '../watch_party/watch_party_models.dart';
import 'session_provider.dart';

/// Saved per TV. Off until turned on, as on Android: Watch Party is
/// experimental on every Prairie client.
const watchPartyEnabledKey = 'prairie.watch_party.enabled';

class WatchPartyEnabled extends AsyncNotifier<bool> {
  @override
  Future<bool> build() async {
    try {
      return await ref.read(sharedPreferencesProvider).getBool(watchPartyEnabledKey) ?? false;
    } catch (e) {
      debugPrint('prairie.watch_party: could not read the setting: $e');
      return false;
    }
  }

  Future<void> set(bool value) async {
    await ref.read(sharedPreferencesProvider).setBool(watchPartyEnabledKey, value);
    state = AsyncData(value);
  }
}

final watchPartyEnabledProvider = AsyncNotifierProvider<WatchPartyEnabled, bool>(WatchPartyEnabled.new);

/// The signed-in profile a room belongs to; a new one means a new membership.
final _partyOwnerProvider = Provider<(String, String?)?>((ref) {
  if (ref.watch(watchPartyEnabledProvider).valueOrNull != true) return null;
  return ref.watch(sessionProvider.select((s) => s == null ? null : (s.serverUrl, s.profileId)));
});

final watchPartyApiProvider = Provider<WatchPartyApi>(
  (ref) => WatchPartyApi(
    ref.watch(apiClientProvider),
    () => ref.read(sessionProvider) ?? (throw ApiError('You are signed out.', 401)),
  ),
);

/// Whether this server and profile can use Watch Party. Null while the
/// setting is off; an error means the question could not be answered.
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

/// The one party this TV can be in. Null while the setting is off or nobody
/// is signed in; switching profile or server leaves the party.
final watchPartyProvider = ChangeNotifierProvider<WatchPartyHolder>((ref) {
  if (ref.watch(_partyOwnerProvider) == null) return WatchPartyHolder(null);
  return WatchPartyHolder(
    WatchPartyController(api: ref.watch(watchPartyApiProvider), userAgent: ref.read(clientIdentityProvider).userAgent),
  );
});

/// Holds the controller so that turning the feature off is a normal value.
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
