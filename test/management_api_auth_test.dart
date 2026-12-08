import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:xs_go_server/ai.dart';
import 'package:xs_go_server/api.dart';
import 'package:xs_go_server/asr.dart';
import 'package:xs_go_server/db.dart';
import 'package:xs_go_server/management_api.dart';
import 'package:xs_go_server/operational_telemetry.dart';

void main() {
  late Db db;
  late Handler api;

  setUp(() {
    db = Db.open(':memory:');
    api = buildManagementRouter(
      db,
      ManagementRuntime(
        token: 'test-management-token-with-32-bytes',
        scopes: const {'xsgo:observe', 'xsgo:videos:read'},
        environment: 'test',
        version: 'test-version',
        commit: 'test-commit',
        maxRequestsPerMinute: 2,
        maxAuthFailuresPerMinute: 2,
        now: () => DateTime.utc(2026, 8, 23, 12),
      ),
    ).call;
  });

  Future<Response> get(String path, {String? token, String? scope}) =>
      Future.sync(() =>
          api(Request('GET', Uri.parse('http://localhost$path'), headers: {
            if (token != null) 'authorization': 'Bearer $token',
            if (scope != null) 'x-xsgo-scope': scope,
          })));

  test('invalid authentication attempts are rate limited without secret output',
      () async {
    expect((await get('/snapshot', token: 'invalid-one')).statusCode, 401);
    expect((await get('/snapshot', token: 'invalid-two')).statusCode, 401);
    final limited = await get('/snapshot', token: 'invalid-three');
    expect(limited.statusCode, 429);
    expect(limited.headers['retry-after'], '60');
    expect(await limited.readAsString(), isNot(contains('invalid-three')));
  });

  test('management API fails closed for missing and invalid credentials',
      () async {
    expect((await get('/snapshot')).statusCode, 401);
    final invalid = await get('/snapshot', token: 'wrong-management-token');
    expect(invalid.statusCode, 401);
    final body =
        jsonDecode(await invalid.readAsString()) as Map<String, dynamic>;
    expect(body.keys, containsAll(const ['error', 'requestId']));
    expect(body.toString(), isNot(contains('test-management-token')));
    expect(body.toString(), isNot(contains('/Users/')));
  });

  test('management API requires an exact scope and accepts authorized observe',
      () async {
    final wrongScope = await get('/snapshot',
        token: 'test-management-token-with-32-bytes',
        scope: 'xsgo:videos:read');
    expect(wrongScope.statusCode, 403);

    final allowed = await get('/snapshot',
        token: 'test-management-token-with-32-bytes', scope: 'xsgo:observe');
    expect(allowed.statusCode, 200);
    final body =
        jsonDecode(await allowed.readAsString()) as Map<String, dynamic>;
    expect(body['version'], 'test-version');
    expect(body['requestId'], matches(RegExp(r'^mgmt-[a-f0-9]{16}$')));
  });

  test('management rate limit is bounded and returns Retry-After', () async {
    Future<Response> call() => get('/snapshot',
        token: 'test-management-token-with-32-bytes', scope: 'xsgo:observe');
    expect((await call()).statusCode, 200);
    expect((await call()).statusCode, 200);
    final limited = await call();
    expect(limited.statusCode, 429);
    expect(limited.headers['retry-after'], '60');
  });

  test('canonical XS GO router mounts the versioned management namespace',
      () async {
    final mounted = buildRouter(db, Ai(), Asr(),
        managementRuntime: ManagementRuntime(
          token: 'test-management-token-with-32-bytes',
          scopes: const {'xsgo:observe'},
          environment: 'test',
          version: 'test-version',
          commit: 'test-commit',
        )).call;
    final response = await mounted(Request(
        'GET', Uri.parse('http://localhost/management/xsgo/v1/snapshot'),
        headers: {
          'authorization': 'Bearer test-management-token-with-32-bytes',
          'x-xsgo-scope': 'xsgo:observe',
        }));
    expect(response.statusCode, 200);
  });

  test('canonical router exposes the same telemetry instance used by runtime',
      () async {
    final telemetry = OperationalTelemetry(
      workerId: 'backend-subtitle-worker',
      workerType: 'IN_PROCESS',
      now: () => DateTime.utc(2026, 8, 23, 12),
    )..enqueue(videoId: 77);
    final mounted = buildRouter(
      db,
      Ai(),
      Asr(),
      operationalTelemetry: telemetry,
      managementRuntime: ManagementRuntime(
        token: 'test-management-token-with-32-bytes',
        scopes: const {'xsgo:queue:read'},
        environment: 'test',
        version: 'test-version',
        commit: 'test-commit',
      ),
    ).call;
    final response = await mounted(Request(
      'GET',
      Uri.parse('http://localhost/management/xsgo/v1/queue/summary'),
      headers: const {
        'authorization': 'Bearer test-management-token-with-32-bytes',
        'x-xsgo-scope': 'xsgo:queue:read',
      },
    ));
    expect(response.statusCode, 200);
    final body = jsonDecode(await response.readAsString());
    expect(body['queue']['queued'], 1);
  });
}
