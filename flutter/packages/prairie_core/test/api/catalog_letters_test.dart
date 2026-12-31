import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prairie_core/prairie_core.dart';

import 'fake_http_adapter.dart';

const _session = PrairieSession(serverUrl: 'https://prairie.example', accessToken: 'tok', username: 'u', profileId: 'p1');
const _query = CatalogQuery(libraryId: 4, type: 'movie', sort: 'title', order: 'asc');

(ApiClient, FakeHttpAdapter) _client(String body, [int status = 200]) {
  final adapter = FakeHttpAdapter((_) => jsonResponse(body, status));
  return (ApiClient(dio: Dio()..httpClientAdapter = adapter), adapter);
}

void main() {
  test('reads where each letter starts', () async {
    final (client, adapter) = _client(
      '{"total":9,"letters":[{"letter":"A","count":5,"position":0},{"letter":"B","count":4,"position":3}],'
      '"runs":[{"letter":"A","position":0},{"letter":"B","position":3},{"letter":"A","position":7}]}',
    );
    final index = (await fetchCatalogLetters(client, _session, _query))!;
    final request = adapter.requests.single;
    expect(request.method, 'POST');
    expect(request.uri.path, '/api/v2/catalog/letters');
    expect(request.data, {'library_id': '4', 'type': 'movie', 'order': 'asc'});
    expect(index.total, 9);
    expect([for (final l in index.letters) '${l.letter}${l.position}'], ['A0', 'B3']);
    expect([for (final p in [0, 2, 3, 6, 7, 8]) index.letterAt(p)], ['A', 'A', 'B', 'B', 'A', 'A']);
  });

  test('has no letters on an older server, an empty library or an odd answer', () async {
    for (final (body, status) in [
      ('{"title":"Not found"}', 404),
      ('{"total":0,"letters":[],"runs":[]}', 200),
      ('{"total":3}', 200),
      ('{"total":"x","letters":[{"letter":"A","position":0}]}', 200),
    ]) {
      final (client, _) = _client(body, status);
      expect(await fetchCatalogLetters(client, _session, _query), isNull, reason: body);
    }
  });

  test('a window keeps the place of the titles this app hides', () async {
    final (client, adapter) = _client(
      '{"items":[{"content_id":"a","type":"movie","title":"A"},{"content_id":"b","type":"ebook","title":"B"},'
      '{"content_id":"c","type":"movie","title":"C"}],"total":40,"window_cursor":"w1"}',
    );
    final slots = await fetchCatalogSlots(
      client,
      _session,
      const CatalogQuery(libraryId: 4, offset: 20, limit: 3, snapshot: 'w0', sort: 'title', order: 'asc'),
    );
    expect([for (final item in slots.slots) item?.contentId], ['a', null, 'c']);
    expect(slots.total, 40);
    expect(slots.snapshot, 'w1');
    expect(adapter.requests.single.data, {
      'library_id': '4',
      'seek': 20,
      'limit': 3,
      'cursor': 'w0',
      'sort': 'title',
      'order': 'asc',
    });
  });
}
