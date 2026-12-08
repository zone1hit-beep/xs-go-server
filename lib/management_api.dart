import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'db.dart';
import 'operational_telemetry.dart';

class ManagementRuntime {
  ManagementRuntime({
    required this.token,
    required this.scopes,
    required this.environment,
    required this.version,
    required this.commit,
    this.maxRequestsPerMinute = 120,
    this.maxAuthFailuresPerMinute = 30,
    DateTime Function()? now,
  }) : now = now ?? DateTime.now;

  factory ManagementRuntime.fromEnvironment(Map<String, String> environment) {
    return ManagementRuntime(
      token: (environment['XSGO_MANAGEMENT_TOKEN'] ?? '').trim(),
      scopes: (environment['XSGO_MANAGEMENT_SCOPES'] ?? '')
          .split(',')
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty)
          .toSet(),
      environment: (environment['XSGO_ENVIRONMENT'] ?? 'unknown').trim(),
      version: (environment['XSGO_VERSION'] ?? 'unknown').trim(),
      commit: (environment['XSGO_COMMIT'] ?? 'unknown').trim(),
    );
  }

  final String token;
  final Set<String> scopes;
  final String environment;
  final String version;
  final String commit;
  final int maxRequestsPerMinute;
  final int maxAuthFailuresPerMinute;
  final DateTime Function() now;
  final List<int> _requestTimes = [];
  final List<int> _authFailureTimes = [];
  int _requestSequence = 0;

  String nextRequestId() {
    _requestSequence++;
    final material = '${now().toUtc().toIso8601String()}:$_requestSequence';
    return 'mgmt-${sha256.convert(utf8.encode(material)).toString().substring(0, 16)}';
  }

  bool takeRateLimitSlot() {
    final current = now().millisecondsSinceEpoch;
    _requestTimes.removeWhere((value) => current - value >= 60000);
    if (_requestTimes.length >= maxRequestsPerMinute) return false;
    _requestTimes.add(current);
    return true;
  }

  bool takeAuthFailureSlot() {
    final current = now().millisecondsSinceEpoch;
    _authFailureTimes.removeWhere((value) => current - value >= 60000);
    if (_authFailureTimes.length >= maxAuthFailuresPerMinute) return false;
    _authFailureTimes.add(current);
    return true;
  }
}

Router buildManagementRouter(Db db, ManagementRuntime runtime,
    {OperationalTelemetry? telemetry}) {
  final router = Router();
  final operations = telemetry ??
      OperationalTelemetry(
        workerId: 'backend-subtitle-worker',
        workerType: 'IN_PROCESS',
        now: runtime.now,
      );

  router.get('/snapshot', (Request request) {
    final requestId = runtime.nextRequestId();
    final denied = _authorize(request, runtime, 'xsgo:observe', requestId);
    if (denied != null) return denied;
    if (!runtime.takeRateLimitSlot()) {
      return _error(429, 'RATE_LIMITED', requestId, retryAfterSeconds: 60);
    }
    return _json(200, _snapshot(db, runtime, requestId));
  });

  router.get('/videos', (Request request) {
    final requestId = runtime.nextRequestId();
    final denied = _authorize(request, runtime, 'xsgo:videos:read', requestId);
    if (denied != null) return denied;
    if (!runtime.takeRateLimitSlot()) {
      return _error(429, 'RATE_LIMITED', requestId, retryAfterSeconds: 60);
    }
    final query = request.url.queryParameters;
    final pageSize = int.tryParse(query['pageSize'] ?? '20');
    final cursor =
        query['cursor'] == null ? null : int.tryParse(query['cursor']!);
    if (pageSize == null ||
        pageSize < 1 ||
        pageSize > 50 ||
        (query['cursor'] != null && cursor == null)) {
      return _error(400, 'INVALID_QUERY', requestId);
    }
    final search = query['search']?.trim();
    if ((search?.length ?? 0) > 100) {
      return _error(400, 'INVALID_QUERY', requestId);
    }
    const visibilities = {'PUBLIC', 'PRIVATE', 'HIDDEN'};
    final visibility = query['visibility'];
    if (visibility != null && !visibilities.contains(visibility)) {
      return _error(400, 'INVALID_QUERY', requestId);
    }
    const statuses = {
      'ADDED',
      'QUEUED',
      'PROCESSING',
      'QA',
      'READY_FOR_REVIEW',
      'PUBLISHED',
      'FAILED',
      'REVIEW_REQUIRED',
      'HIDDEN',
      'UNKNOWN'
    };
    final status = query['status'];
    if (status != null && !statuses.contains(status)) {
      return _error(400, 'INVALID_QUERY', requestId);
    }
    const locales = {'vi', 'my', 'ne', 'id'};
    final locale = query['locale'];
    if (locale != null && !locales.contains(locale)) {
      return _error(400, 'INVALID_QUERY', requestId);
    }
    final rows = db.managementVideos(
      beforeId: cursor,
      limit: pageSize + 1,
      search: search,
      status: status,
      visibility: visibility,
      locale: locale,
    );
    final hasNext = rows.length > pageSize;
    final page = rows.take(pageSize).map(_videoSummary).toList();
    return _json(200, {
      'source': 'XS GO Backend management API',
      'status': 'LIVE',
      'observedAt': runtime.now().toUtc().toIso8601String(),
      'requestId': requestId,
      'items': page,
      'pageSize': pageSize,
      'nextCursor': hasNext && page.isNotEmpty ? '${page.last['id']}' : null,
    });
  });

  router.get('/videos/<id|[0-9]+>', (Request request, String id) {
    final requestId = runtime.nextRequestId();
    final denied = _authorize(request, runtime, 'xsgo:videos:read', requestId);
    if (denied != null) return denied;
    if (!runtime.takeRateLimitSlot()) {
      return _error(429, 'RATE_LIMITED', requestId, retryAfterSeconds: 60);
    }
    final row = db.video(int.parse(id));
    if (row == null) return _error(404, 'NOT_FOUND', requestId);
    return _json(200, {
      'source': 'XS GO Backend management API',
      'connectionStatus': 'LIVE',
      'observedAt': runtime.now().toUtc().toIso8601String(),
      'version': runtime.version,
      ..._videoSummary(row),
      'localeCoverage': _localeCoverage(row),
      'qa': {
        'sentenceCount': row['sc'] ?? 0,
        'wordTiming': row['word_timing_status'] ?? 'UNKNOWN',
        // Nhãn giữ lại cho tương thích, nhưng con số mới là thứ nói thật:
        // 197 video từng mang nhãn READY trong khi 72 trong số đó còn thiếu.
        'furigana': row['furigana_status'] ?? 'UNKNOWN',
        'furiganaCoverage': {
          'can': row['furigana_can'],
          'thieu': row['furigana_thieu'],
          'loai': row['furigana_loai'] ?? 'UNKNOWN',
        },
        'source': row['subs_source'] ?? 'UNKNOWN',
      },
      'requestId': requestId,
    });
  });

  router.get('/queue/summary', (Request request) {
    final requestId = runtime.nextRequestId();
    final denied = _authorize(request, runtime, 'xsgo:queue:read', requestId);
    if (denied != null) return denied;
    if (!runtime.takeRateLimitSlot()) {
      return _error(429, 'RATE_LIMITED', requestId, retryAfterSeconds: 60);
    }
    return _json(
        200,
        _envelope(runtime, requestId, {
          'queue': operations.queueSummary(),
          'staleAfter': operations.staleAfter.inSeconds,
        }));
  });

  router.get('/queue/jobs', (Request request) {
    final requestId = runtime.nextRequestId();
    final denied = _authorize(request, runtime, 'xsgo:queue:read', requestId);
    if (denied != null) return denied;
    if (!runtime.takeRateLimitSlot()) {
      return _error(429, 'RATE_LIMITED', requestId, retryAfterSeconds: 60);
    }
    final query = request.url.queryParameters;
    final limit = int.tryParse(query['limit'] ?? '20');
    final cursor = query['cursor'];
    const statuses = {
      'QUEUED',
      'CLAIMED',
      'PROCESSING',
      'WAITING',
      'READY_FOR_REVIEW',
      'SUCCEEDED',
      'FAILED',
      'RETRYABLE',
      'CANCELLED',
      'UNKNOWN'
    };
    final status = query['status'];
    if (limit == null ||
        limit < 1 ||
        limit > 50 ||
        (cursor != null && int.tryParse(cursor) == null) ||
        (status != null && !statuses.contains(status))) {
      return _error(400, 'INVALID_QUERY', requestId);
    }
    final page = operations.jobs(limit: limit, cursor: cursor, status: status);
    return _json(
        200,
        _envelope(runtime, requestId, {
          'items':
              page.items.map((job) => job.toJson()).toList(growable: false),
          'pageSize': limit,
          'nextCursor': page.nextCursor,
        }));
  });

  router.get('/workers', (Request request) {
    final requestId = runtime.nextRequestId();
    final denied = _authorize(request, runtime, 'xsgo:worker:read', requestId);
    if (denied != null) return denied;
    if (!runtime.takeRateLimitSlot()) {
      return _error(429, 'RATE_LIMITED', requestId, retryAfterSeconds: 60);
    }
    return _json(
        200,
        _envelope(runtime, requestId, {
          'items': [operations.workerSnapshot().toJson()],
          'externalWorker': const {
            'status': 'NOT_CONNECTED',
            'lastHeartbeatAt': null,
            'currentJobId': null,
            'currentVideoId': null,
            'currentStage': null,
          },
          'staleAfter': operations.staleAfter.inSeconds,
        }));
  });

  router.get('/workers/<id|[A-Za-z0-9:_-]{1,80}>',
      (Request request, String id) {
    final requestId = runtime.nextRequestId();
    final denied = _authorize(request, runtime, 'xsgo:worker:read', requestId);
    if (denied != null) return denied;
    if (id != operations.workerId) return _error(404, 'NOT_FOUND', requestId);
    return _json(
        200,
        _envelope(runtime, requestId,
            {'worker': operations.workerSnapshot().toJson()}));
  });

  router.get('/ai/summary', (Request request) {
    final requestId = runtime.nextRequestId();
    final denied = _authorize(request, runtime, 'xsgo:ai:read', requestId);
    if (denied != null) return denied;
    if (!runtime.takeRateLimitSlot()) {
      return _error(429, 'RATE_LIMITED', requestId, retryAfterSeconds: 60);
    }
    return _json(200, _envelope(runtime, requestId, operations.aiSummary()));
  });

  return router;
}

Map<String, dynamic> _envelope(ManagementRuntime runtime, String requestId,
        Map<String, dynamic> payload) =>
    {
      'source': 'XS GO Backend management API',
      'status': 'LIVE',
      'observedAt': runtime.now().toUtc().toIso8601String(),
      'requestId': requestId,
      ...payload,
    };

Map<String, dynamic> _snapshot(
    Db db, ManagementRuntime runtime, String requestId) {
  final observedAt = runtime.now().toUtc().toIso8601String();
  Map<String, dynamic> provenance(String status, String message) => {
        'status': status,
        'source': 'XS GO Backend management API',
        'lastUpdatedAt': status == 'LIVE' ? observedAt : null,
        'message': message,
      };
  final backend = provenance('LIVE', 'XS GO Backend phản hồi đã xác thực.');
  final unavailable = provenance(
      'NOT_CONNECTED', 'Capability chưa có nguồn quản trị đã xác thực.');
  return {
    'connection': backend,
    'services': [
      {...backend, 'key': 'backend', 'label': 'XS GO Backend'},
      {...unavailable, 'key': 'worker', 'label': 'XS GO Worker'},
      {...unavailable, 'key': 'video_pipeline', 'label': 'Video Pipeline'},
      {...unavailable, 'key': 'backup', 'label': 'Backup'},
      {...unavailable, 'key': 'security', 'label': 'Security'},
      {...unavailable, 'key': 'deployment', 'label': 'Deployment / Release'},
    ],
    'video': {
      'total': db.adminStats()['videos'],
      'pageSizeLimit': 50,
      'localeCoverage': db.managementLocaleCoverage(),
      'nextCursor': null,
      'supportedFilters': const ['search', 'visibility', 'locale', 'status'],
      'selectionModes': const ['EXPLICIT_IDS', 'QUERY_SNAPSHOT'],
    },
    'ads': const {
      'premiumPolicy': 'NEVER_ADS',
      'freePreVideo': null,
      'freeNearEnd': null,
      'preferredTriggerPercent': null,
      'safeSentenceBoundary': null,
    },
    'revenue': const {'amount': null, 'currency': null, 'source': 'UNKNOWN'},
    'config': const {'draft': null, 'effective': null, 'lastKnownGood': null},
    'alerts': const [],
    'capabilities': const {
      'videoManagement': 'READ_ONLY',
      'workerControl': 'NOT_CONNECTED',
      'configActivation': 'NOT_CONNECTED',
    },
    'overview': db.adminStats(),
    'requestId': requestId,
    'observedAt': observedAt,
    'staleAfter': 300,
    'version': runtime.version,
    'environment': runtime.environment,
    'commit': runtime.commit,
  };
}

Map<String, dynamic> _videoSummary(Map<String, dynamic> row) => {
      'id': '${row['id']}',
      'title': '${row['title'] ?? ''}',
      'channel': '${row['channel'] ?? ''}',
      'level': '${row['level'] ?? ''}',
      'youtubeId': row['youtube_id'],
      'durationMs': row['duration_ms'] ?? 0,
      'visibility': row['hidden'] == 1
          ? 'HIDDEN'
          : row['is_official'] == 1
              ? 'PUBLIC'
              : 'PRIVATE',
      'ownerType': row['owner_user_id'] == null ? 'PLATFORM' : 'USER',
      'status': _managementVideoStatus('${row['status'] ?? ''}'),
      'localeCoverage': _localeCoverage(row),
    };

Map<String, String> _localeCoverage(Map<String, dynamic> row) => {
      'vi': _localeState(row['trans_vi_status']),
      'my': _localeState(row['trans_my_status']),
      'ne': _localeState(row['trans_ne_status']),
      'id': _localeState(row['trans_id_status']),
    };

String _localeState(Object? value) {
  switch ('$value'.toLowerCase()) {
    case 'completed':
    case 'verified':
      return 'COMPLETE';
    case 'failed':
      return 'QA_FAILED';
    case 'stale':
      return 'STALE';
    default:
      return 'MISSING';
  }
}

String _managementVideoStatus(String value) {
  switch (value.toLowerCase()) {
    case 'pending':
      return 'QUEUED';
    case 'processing':
      return 'PROCESSING';
    case 'completed':
      return 'READY_FOR_REVIEW';
    case 'published':
      return 'PUBLISHED';
    case 'failed':
      return 'FAILED';
    case 'hidden':
      return 'HIDDEN';
    default:
      return 'UNKNOWN';
  }
}

Response? _authorize(Request request, ManagementRuntime runtime,
    String requiredScope, String requestId) {
  if (runtime.token.length < 16) {
    return _error(503, 'NOT_CONFIGURED', requestId);
  }
  final header = request.headers['authorization'] ?? '';
  final supplied = header.startsWith('Bearer ') ? header.substring(7) : '';
  if (!_constantTimeEquals(supplied, runtime.token)) {
    if (!runtime.takeAuthFailureSlot()) {
      return _error(429, 'RATE_LIMITED', requestId, retryAfterSeconds: 60);
    }
    return _error(401, 'AUTHENTICATION_REQUIRED', requestId);
  }
  final requestedScope = request.headers['x-xsgo-scope'];
  if (!runtime.scopes.contains(requiredScope) ||
      requestedScope != requiredScope) {
    return _error(403, 'INSUFFICIENT_SCOPE', requestId);
  }
  return null;
}

bool _constantTimeEquals(String left, String right) {
  if (left.length != right.length) return false;
  var difference = 0;
  for (var index = 0; index < left.length; index++) {
    difference |= left.codeUnitAt(index) ^ right.codeUnitAt(index);
  }
  return difference == 0;
}

Response _error(int status, String code, String requestId,
    {int? retryAfterSeconds}) {
  return _json(status, {
    'error': code,
    'requestId': requestId
  }, headers: {
    if (retryAfterSeconds != null) 'retry-after': '$retryAfterSeconds',
  });
}

Response _json(int status, Object body, {Map<String, String>? headers}) {
  return Response(status, body: jsonEncode(body), headers: {
    'content-type': 'application/json; charset=utf-8',
    ...?headers,
  });
}
