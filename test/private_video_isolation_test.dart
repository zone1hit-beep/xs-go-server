import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/security.dart';

void main() {
  test('private imported video never leaks across users or public catalogs',
      () async {
    final db = Db.open(':memory:');
    addTearDown(db.dispose);
    final userA = db.createUser('a@example.com', 'x', 'vi', 'N5');
    final userB = db.createUser('b@example.com', 'x', 'vi', 'N5');
    final privateId = db.createVideo(
      title: 'A private import',
      channel: 'A',
      level: 'N5',
      youtubeId: 'privateA001',
      ownerUserId: userA,
    );
    final api = buildRouter(db, Ai(), Asr()).call;
    final tokenA = signJwt({'sub': userA, 'email': 'a@example.com'});
    final tokenB = signJwt({'sub': userB, 'email': 'b@example.com'});

    Future<Response> get(String path, [String? token]) => Future.sync(() => api(
          Request('GET', Uri.parse('http://localhost$path'), headers: {
            if (token != null) 'authorization': 'Bearer $token',
          }),
        ));
    Future<List<dynamic>> items(String path, String key,
        [String? token]) async {
      final response = await get(path, token);
      expect(response.statusCode, 200);
      final body =
          jsonDecode(await response.readAsString()) as Map<String, dynamic>;
      return body[key] as List<dynamic>;
    }

    bool includesPrivate(List<dynamic> values) => values
        .cast<Map<String, dynamic>>()
        .any((video) => video['id'] == privateId);
    expect(includesPrivate(await items('/videos', 'videos')), isFalse);
    expect(includesPrivate(await items('/videos', 'videos', tokenB)), isFalse);
    expect(includesPrivate(await items('/videos', 'videos', tokenA)), isTrue);
    expect(await items('/discover?lang=vi', 'videos'), isEmpty);
    expect(await items('/discover?lang=vi', 'videos', tokenB), isEmpty);
    expect(await items('/discover?lang=vi', 'videos', tokenA), hasLength(1));
    expect(
        await items('/playlists', 'playlists'),
        everyElement(predicate<Map<String, dynamic>>(
          (playlist) => !(playlist['videos'] as List)
              .any((video) => video['id'] == privateId),
        )));
    expect((await get('/videos/$privateId', tokenB)).statusCode, isNot(200));
    expect((await get('/videos/$privateId', tokenA)).statusCode, 200);
  });
}
