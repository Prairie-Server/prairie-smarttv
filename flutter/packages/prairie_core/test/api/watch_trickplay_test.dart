import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prairie_core/prairie_core.dart';

import 'fake_http_adapter.dart';

const _session = PrairieSession(
  serverUrl: 'https://prairie.example',
  accessToken: 'tok',
  username: 'u',
  profileId: 'p1',
);

void main() {
  test('fetchWatchTrickplay reads the previews of one file', () async {
    final adapter = FakeHttpAdapter(
      (_) => jsonResponse(
        '{"file_id":"42","interval_ms":10000,"thumbnail_width":320,"thumbnail_height":180,'
        '"tile_columns":10,"tile_rows":10,"thumbnail_count":225,'
        '"sheets":[{"index":0,"url":"/s0.jpg"}],"expires_at":"2026-01-02T03:04:05.000Z"}',
        200,
      ),
    );
    final client = ApiClient(dio: Dio()..httpClientAdapter = adapter);

    final info = await fetchWatchTrickplay(client, _session, 'episode:a', 42);

    final uri = adapter.requests.single.uri;
    expect(Uri.decodeComponent(uri.path), '/api/v2/watch/episode:a/trickplay');
    expect(uri.queryParameters, {'file_id': '42'});
    expect(info.intervalSeconds, 10);
    expect(info.thumbnailCount, 225);
    expect(info.sheets.single.url, '/s0.jpg');
  });

  test('FileVersion reads trickplay_available, defaulting to false', () {
    expect(FileVersion.fromJson({'file_id': '42', 'trickplay_available': true}).trickplayAvailable, isTrue);
    expect(FileVersion.fromJson({'file_id': '42'}).trickplayAvailable, isFalse);
  });

  test('trickplayForFile never borrows previews for a listed file', () {
    const sheets = TrickplayInfo(
      intervalSeconds: 10,
      width: 320,
      height: 180,
      tileColumns: 10,
      tileRows: 10,
      thumbnailCount: 225,
    );
    const watch = WatchDetail(
      contentId: 'movie:a',
      type: 'movie',
      title: 'A',
      versions: [FileVersion(fileId: 1, trickplay: sheets), FileVersion(fileId: 2)],
    );
    expect(trickplayForFile(watch, 1), same(sheets));
    expect(trickplayForFile(watch, 2), isNull);
    expect(trickplayForFile(watch, 9), same(sheets));
    expect(trickplayForFile(const WatchDetail(contentId: 'x', type: 'movie', title: 'X'), 1), isNull);
  });
}
