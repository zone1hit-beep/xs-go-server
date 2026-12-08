import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/management_api.dart';
import 'package:xs_go_server/operational_telemetry.dart';

void main() {
  late Db db;
  late Handler api;
  late OperationalTelemetry telemetry;
  const token = 'test-management-token-with-32-bytes';

  setUp(() {
    db = Db.open(':memory:');
    final owner = db.createUser('owner@example.com', 'x', 'vi', 'N5');
    final videoId = db.createVideo(
      title: 'Private imported video',
      channel: 'Owner channel',
      level: 'N4',
      youtubeId: 'private00001',
      ownerUserId: owner,
    );
    db.updateVideoStatus(videoId,
        status: 'completed', transViStatus: 'completed');
    telemetry = OperationalTelemetry(
      workerId: 'backend-subtitle-worker',
      workerType: 'IN_PROCESS',
      now: () => DateTime.utc(2026, 8, 23, 12),
    );
    api = buildManagementRouter(
      db,
      ManagementRuntime(
        token: token,
        scopes: const {
          'xsgo:observe',
          'xsgo:videos:read',
          'xsgo:queue:read',
          'xsgo:worker:read',
          'xsgo:ai:read',
        },
        environment: 'test',
        version: 'v1',
        commit: 'abc123',
        now: () => DateTime.utc(2026, 8, 23, 12),
      ),
      telemetry: telemetry,
    ).call;
  });

  Future<Response> get(String path, String scope) => Future.sync(
      () => api(Request('GET', Uri.parse('http://localhost$path'), headers: {
            'authorization': 'Bearer $token',
            'x-xsgo-scope': scope,
          })));

  test(
      'snapshot exposes truthful per-capability provenance without fake services',
      () async {
    final response = await get('/snapshot', 'xsgo:observe');
    expect(response.statusCode, 200);
    final body =
        jsonDecode(await response.readAsString()) as Map<String, dynamic>;
    expect(body['connection']['status'], 'LIVE');
    final services = body['services'] as List<dynamic>;
    expect((services.first as Map<String, dynamic>)['key'], 'backend');
    expect(
        services
            .cast<Map<String, dynamic>>()
            .firstWhere((service) => service['key'] == 'backup')['status'],
        'NOT_CONNECTED');
    expect(body['video']['localeCoverage'],
        {'vi': 'MISSING', 'my': 'MISSING', 'ne': 'MISSING', 'id': 'MISSING'});
    expect(body['revenue']['source'], 'UNKNOWN');
  });

  test('video list uses a bounded cursor and deterministic visibility filters',
      () async {
    final first =
        await get('/videos?pageSize=1&visibility=PRIVATE', 'xsgo:videos:read');
    expect(first.statusCode, 200);
    final firstBody =
        jsonDecode(await first.readAsString()) as Map<String, dynamic>;
    final videos = firstBody['items'] as List<dynamic>;
    expect(videos, hasLength(1));
    expect((videos.single as Map<String, dynamic>)['visibility'], 'PRIVATE');
    expect(firstBody['pageSize'], 1);

    final oversized = await get('/videos?pageSize=500', 'xsgo:videos:read');
    expect(oversized.statusCode, 400);
    final malformed =
        await get('/videos?cursor=not-a-number', 'xsgo:videos:read');
    expect(malformed.statusCode, 400);
  });

  test(
      'video list filters canonical status and locale at the database boundary',
      () async {
    final matching = await get(
        '/videos?status=READY_FOR_REVIEW&locale=vi', 'xsgo:videos:read');
    expect(matching.statusCode, 200);
    final body =
        jsonDecode(await matching.readAsString()) as Map<String, dynamic>;
    expect(body['items'], hasLength(1));

    final absent =
        await get('/videos?status=PUBLISHED&locale=my', 'xsgo:videos:read');
    final absentBody =
        jsonDecode(await absent.readAsString()) as Map<String, dynamic>;
    expect(absentBody['items'], isEmpty);

    final invalid = await get('/videos?locale=en', 'xsgo:videos:read');
    expect(invalid.statusCode, 400);
  });

  test('video detail returns four-locale evidence and never payment secrets',
      () async {
    final list =
        await get('/videos?pageSize=1&visibility=PRIVATE', 'xsgo:videos:read');
    final listBody =
        jsonDecode(await list.readAsString()) as Map<String, dynamic>;
    final id =
        ((listBody['items'] as List).single as Map<String, dynamic>)['id'];
    final detail = await get('/videos/$id', 'xsgo:videos:read');
    expect(detail.statusCode, 200);
    final body =
        jsonDecode(await detail.readAsString()) as Map<String, dynamic>;
    expect(body['source'], 'XS GO Backend management API');
    expect(body['connectionStatus'], 'LIVE');
    expect(body['observedAt'], isNotEmpty);
    expect(body['localeCoverage'].keys, containsAll(['vi', 'my', 'ne', 'id']));
    expect(body.toString(), isNot(contains('receipt')));
    expect(body.toString(), isNot(contains('purchaseToken')));
  });

  test('snapshot locale aggregate is derived from canonical video evidence',
      () async {
    final videos = db.managementVideos(limit: 50);
    for (final video in videos) {
      db.updateVideoStatus(video['id'] as int, transViStatus: 'completed');
    }
    db.updateVideoStatus(videos.first['id'] as int, transMyStatus: 'failed');
    final response = await get('/snapshot', 'xsgo:observe');
    final body =
        jsonDecode(await response.readAsString()) as Map<String, dynamic>;
    expect(body['video']['localeCoverage']['vi'], 'COMPLETE');
    expect(body['video']['localeCoverage']['my'], 'QA_FAILED');
    expect(body['video']['localeCoverage']['ne'], 'MISSING');
  });

  test('queue endpoints expose bounded real telemetry with exact scope',
      () async {
    telemetry.enqueue(videoId: 101);
    telemetry.enqueue(videoId: 102);
    telemetry.claim(videoId: 101, stage: 'TRANSCRIPTION');

    final summary = await get('/queue/summary', 'xsgo:queue:read');
    expect(summary.statusCode, 200);
    final summaryBody = jsonDecode(await summary.readAsString());
    expect(summaryBody['queue']['queued'], 1);
    expect(summaryBody['queue']['processing'], 1);
    expect(summaryBody['source'], 'XS GO Backend management API');

    final jobs =
        await get('/queue/jobs?limit=1&status=PROCESSING', 'xsgo:queue:read');
    final jobsBody = jsonDecode(await jobs.readAsString());
    expect(jobsBody['items'], hasLength(1));
    expect(jobsBody['items'][0]['videoId'], '101');
    expect(
        (await get('/queue/jobs?limit=51', 'xsgo:queue:read')).statusCode, 400);
    expect((await get('/queue/jobs?cursor=bad', 'xsgo:queue:read')).statusCode,
        400);
    expect((await get('/queue/summary', 'xsgo:observe')).statusCode, 403);
  });

  test(
      'worker and AI endpoints are truthful and never invent external worker data',
      () async {
    telemetry.claim(videoId: 101, stage: 'FETCH');
    telemetry.recordAiEvent(AiTaskEvent(
      taskId: 'task-1',
      traceId: 'trace-1',
      contentId: '101',
      taskType: 'TRANSLATION',
      locale: 'vi',
      engine: 'CLOUD',
      provider: 'Anthropic',
      model: 'haiku',
      status: 'SUCCEEDED',
      outcome: 'SUPPLIED',
      startedAt: DateTime.utc(2026, 8, 23, 12),
      completedAt: DateTime.utc(2026, 8, 23, 12),
      cacheHit: false,
      cloudFallback: false,
      costEvidence: 'UNKNOWN',
      amount: null,
      currency: null,
    ));

    final workers = jsonDecode(
        await (await get('/workers', 'xsgo:worker:read')).readAsString());
    expect(workers['items'], hasLength(1));
    expect(workers['items'][0]['status'], 'BUSY');
    expect(workers['externalWorker']['status'], 'NOT_CONNECTED');

    final ai = jsonDecode(
        await (await get('/ai/summary', 'xsgo:ai:read')).readAsString());
    expect(ai['cloud']['calls'], 1);
    expect(ai['cloud']['cost'], isNull);
    expect(ai['local']['status'], 'NOT_CONNECTED');
    expect(ai.toString(), isNot(contains('token')));
  });
}
