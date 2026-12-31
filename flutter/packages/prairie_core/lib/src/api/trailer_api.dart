import 'package:prairie_core/src/api/api_client.dart';
import 'package:prairie_core/src/api/api_error.dart';
import 'package:prairie_core/src/models/auth.dart';

/// Asks for a trailer the server downloaded
/// (`POST /api/v2/catalog/items/{id}/videos/{site_key}/playback`) and answers
/// its absolute URL. That URL is a short-lived credential: never log or keep
/// it. Only for videos with `ItemVideo.downloaded`; others answer 404.
Future<String> requestTrailerPlayback(
  ApiClient client,
  PrairieSession session, {
  required String contentId,
  required String siteKey,
}) async {
  final json = await client.request<Map<String, dynamic>>(
    ApiClientOptions(
      serverUrl: session.serverUrl,
      accessToken: session.accessToken,
      refreshToken: session.refreshToken,
      profileId: session.profileId,
      profileToken: session.profileToken,
    ),
    '/api/v2/catalog/items/${Uri.encodeComponent(contentId)}/videos/${Uri.encodeComponent(siteKey)}/playback',
    method: 'POST',
  );
  final url = json['url'] as String? ?? '';
  if (url.isEmpty) throw ApiError('The server sent no trailer', 0);
  return Uri.parse(session.serverUrl).resolve(url).toString();
}
