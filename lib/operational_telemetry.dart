class QueueJobTelemetry {
  QueueJobTelemetry({
    required this.jobId,
    required this.videoId,
    required this.status,
    required this.stage,
    required this.createdAt,
    required this.updatedAt,
    required this.localeCoverage,
    this.startedAt,
    this.completedAt,
    this.failedAt,
    this.retryCount = 0,
    this.lastErrorCode,
    this.workerId,
    this.traceId,
  });

  final String jobId;
  final int videoId;
  String status;
  String stage;
  final DateTime createdAt;
  DateTime updatedAt;
  DateTime? startedAt;
  DateTime? completedAt;
  DateTime? failedAt;
  int retryCount;
  String? lastErrorCode;
  String? workerId;
  String? traceId;
  final Map<String, String> localeCoverage;

  Map<String, dynamic> toJson() => {
        'jobId': jobId,
        'videoId': '$videoId',
        'status': status,
        'stage': stage,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'queuedAt': createdAt.toUtc().toIso8601String(),
        'startedAt': startedAt?.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'completedAt': completedAt?.toUtc().toIso8601String(),
        'failedAt': failedAt?.toUtc().toIso8601String(),
        'retryCount': retryCount,
        'lastErrorCode': lastErrorCode,
        'workerId': workerId,
        'traceId': traceId,
        'localeCoverage': Map<String, String>.from(localeCoverage),
      };
}

class QueueJobPage {
  const QueueJobPage(this.items, this.nextCursor);
  final List<QueueJobTelemetry> items;
  final String? nextCursor;
}

class WorkerSnapshot {
  const WorkerSnapshot({
    required this.workerId,
    required this.workerType,
    required this.status,
    required this.startedAt,
    required this.lastHeartbeatAt,
    required this.currentJobId,
    required this.currentVideoId,
    required this.currentStage,
  });
  final String workerId;
  final String workerType;
  final String status;
  final DateTime startedAt;
  final DateTime lastHeartbeatAt;
  final String? currentJobId;
  final int? currentVideoId;
  final String? currentStage;

  Map<String, dynamic> toJson() => {
        'workerId': workerId,
        'workerType': workerType,
        'status': status,
        'startedAt': startedAt.toUtc().toIso8601String(),
        'lastHeartbeatAt': lastHeartbeatAt.toUtc().toIso8601String(),
        'currentJobId': currentJobId,
        'currentVideoId': currentVideoId == null ? null : '$currentVideoId',
        'currentStage': currentStage,
      };
}

class AiTaskEvent {
  const AiTaskEvent({
    required this.taskId,
    required this.traceId,
    required this.contentId,
    required this.taskType,
    required this.locale,
    required this.engine,
    required this.provider,
    required this.model,
    required this.status,
    required this.outcome,
    required this.startedAt,
    required this.completedAt,
    required this.cacheHit,
    required this.cloudFallback,
    required this.costEvidence,
    required this.amount,
    required this.currency,
    this.fallbackReason,
  });
  final String taskId;
  final String traceId;
  final String contentId;
  final String taskType;
  final String locale;
  final String engine;
  final String provider;
  final String model;
  final String status;
  final String outcome;
  final DateTime startedAt;
  final DateTime completedAt;
  final bool cacheHit;
  final bool cloudFallback;
  final String? fallbackReason;
  final String costEvidence;
  final double? amount;
  final String? currency;
}

class DuplicateChargeAnomaly {
  const DuplicateChargeAnomaly({
    required this.traceId,
    required this.contentId,
    required this.taskType,
    required this.locale,
    required this.amount,
    required this.currency,
  });
  final String traceId;
  final String contentId;
  final String taskType;
  final String locale;
  final double amount;
  final String currency;
}

class OperationalTelemetry {
  OperationalTelemetry({
    required this.workerId,
    required this.workerType,
    this.staleAfter = const Duration(seconds: 30),
    this.offlineAfter = const Duration(seconds: 90),
    this.maxJobs = 500,
    this.maxAiEvents = 1000,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    _startedAt = _now();
    _lastHeartbeatAt = _startedAt;
  }

  final String workerId;
  final String workerType;
  final Duration staleAfter;
  final Duration offlineAfter;
  final int maxJobs;
  final int maxAiEvents;
  final DateTime Function() _now;
  final List<QueueJobTelemetry> _jobs = [];
  final List<AiTaskEvent> _aiEvents = [];
  late final DateTime _startedAt;
  late DateTime _lastHeartbeatAt;
  int? _currentVideoId;

  void heartbeat() => _lastHeartbeatAt = _now();

  QueueJobTelemetry enqueue({required int videoId, String? traceId}) {
    final existing = _active(videoId);
    if (existing != null) return existing;
    final timestamp = _now();
    final job = QueueJobTelemetry(
      jobId: 'video-$videoId-${timestamp.microsecondsSinceEpoch}',
      videoId: videoId,
      status: 'QUEUED',
      stage: 'WAITING',
      createdAt: timestamp,
      updatedAt: timestamp,
      traceId: traceId,
      localeCoverage: const {
        'vi': 'UNKNOWN',
        'my': 'UNKNOWN',
        'ne': 'UNKNOWN',
        'id': 'UNKNOWN'
      },
    );
    _jobs.add(job);
    if (_jobs.length > maxJobs) _jobs.removeAt(0);
    heartbeat();
    return job;
  }

  void claim({required int videoId, required String stage}) {
    final job = _active(videoId) ?? enqueue(videoId: videoId);
    final timestamp = _now();
    job.status = 'PROCESSING';
    job.stage = _safeStage(stage);
    job.startedAt ??= timestamp;
    job.updatedAt = timestamp;
    job.workerId = workerId;
    _currentVideoId = videoId;
    heartbeat();
  }

  void updateStage({required int videoId, required String stage}) {
    final job = _active(videoId);
    if (job == null) return;
    job.stage = _safeStage(stage);
    job.updatedAt = _now();
    heartbeat();
  }

  void succeed({required int videoId}) => _finish(videoId, 'SUCCEEDED');

  void cancel({required int videoId}) => _finish(videoId, 'CANCELLED');

  void fail({required int videoId, String? errorCode}) {
    final job = _active(videoId);
    if (job == null) return;
    final timestamp = _now();
    job.status = 'FAILED';
    job.stage = 'FAILED';
    job.failedAt = timestamp;
    job.updatedAt = timestamp;
    job.lastErrorCode = _safeErrorCode(errorCode);
    if (_currentVideoId == videoId) _currentVideoId = null;
    heartbeat();
  }

  void _finish(int videoId, String status) {
    final job = _active(videoId);
    if (job == null) return;
    final timestamp = _now();
    job.status = status;
    job.stage = status;
    job.completedAt = timestamp;
    job.updatedAt = timestamp;
    if (_currentVideoId == videoId) _currentVideoId = null;
    heartbeat();
  }

  Map<String, dynamic> queueSummary() {
    int count(Iterable<String> states) =>
        _jobs.where((job) => states.contains(job.status)).length;
    return {
      'queued': count(const ['QUEUED']),
      'claimed': count(const ['CLAIMED']),
      'processing': count(const ['PROCESSING']),
      'readyForReview': count(const ['READY_FOR_REVIEW']),
      'succeeded': count(const ['SUCCEEDED']),
      'failed': count(const ['FAILED']),
      'retryable': count(const ['RETRYABLE']),
      'currentVideoId': _currentVideoId,
      'oldestQueuedAt': _oldestQueuedAt()?.toUtc().toIso8601String(),
    };
  }

  QueueJobPage jobs({int limit = 20, String? cursor, String? status}) {
    final safeLimit = limit.clamp(1, 50);
    final offset = int.tryParse(cursor ?? '') ?? 0;
    final ordered = List<QueueJobTelemetry>.from(_jobs)
      ..sort((left, right) => right.updatedAt.compareTo(left.updatedAt));
    final rows = ordered
        .where((job) => status == null || job.status == status)
        .skip(offset)
        .take(safeLimit + 1)
        .toList();
    final hasNext = rows.length > safeLimit;
    final items = rows.take(safeLimit).toList(growable: false);
    return QueueJobPage(items, hasNext ? '${offset + safeLimit}' : null);
  }

  WorkerSnapshot workerSnapshot() {
    final age = _now().difference(_lastHeartbeatAt);
    final status = age > offlineAfter
        ? 'OFFLINE'
        : age > staleAfter
            ? 'STALE'
            : _currentVideoId == null
                ? 'IDLE'
                : 'BUSY';
    final job = _currentVideoId == null ? null : _active(_currentVideoId!);
    return WorkerSnapshot(
      workerId: workerId,
      workerType: workerType,
      status: status,
      startedAt: _startedAt,
      lastHeartbeatAt: _lastHeartbeatAt,
      currentJobId: job?.jobId,
      currentVideoId: _currentVideoId,
      currentStage: job?.stage,
    );
  }

  void recordAiEvent(AiTaskEvent event) {
    _aiEvents.add(event);
    if (_aiEvents.length > maxAiEvents) _aiEvents.removeAt(0);
  }

  List<AiTaskEvent> get aiEvents => List.unmodifiable(_aiEvents);

  Map<String, dynamic> aiSummary() {
    final cloud = _aiEvents.where((event) => event.engine == 'CLOUD').toList();
    final cacheHits = _aiEvents.where((event) => event.cacheHit).length;
    final reported = cloud.where((event) =>
        event.amount != null &&
        event.currency != null &&
        const {'PROVIDER_REPORTED', 'RECONCILED'}.contains(event.costEvidence));
    final currencies = reported.map((event) => event.currency!).toSet();
    final amount = reported.isNotEmpty && currencies.length == 1
        ? reported.fold<double>(0, (sum, event) => sum + event.amount!)
        : null;
    return {
      'events': _aiEvents.length,
      'cache': {
        'hits': cacheHits,
        'misses': _aiEvents.length - cacheHits,
      },
      'cloud': {
        'calls': cloud.length,
        'fallbacks': cloud.where((event) => event.cloudFallback).length,
        'cost': amount,
        'currency': amount == null ? null : currencies.single,
        'evidence': amount == null ? 'UNKNOWN' : 'PROVIDER_REPORTED',
      },
      'local': const {
        'status': 'NOT_CONNECTED',
        'engine': null,
        'model': null,
      },
      'duplicateChargeAnomalies': duplicateCloudChargeAnomalies()
          .map((item) => {
                'traceId': item.traceId,
                'contentId': item.contentId,
                'taskType': item.taskType,
                'locale': item.locale,
                'amount': item.amount,
                'currency': item.currency,
              })
          .toList(growable: false),
    };
  }

  List<DuplicateChargeAnomaly> duplicateCloudChargeAnomalies() {
    final supplied = <String>{};
    for (final event in _aiEvents) {
      if (event.engine != 'CLOUD' && event.outcome == 'SUPPLIED') {
        supplied.add(_correlation(event));
      }
    }
    return _aiEvents
        .where((event) =>
            event.engine == 'CLOUD' &&
            event.outcome == 'CHARGED' &&
            event.amount != null &&
            event.currency != null &&
            supplied.contains(_correlation(event)))
        .map((event) => DuplicateChargeAnomaly(
              traceId: event.traceId,
              contentId: event.contentId,
              taskType: event.taskType,
              locale: event.locale,
              amount: event.amount!,
              currency: event.currency!,
            ))
        .toList(growable: false);
  }

  QueueJobTelemetry? _active(int videoId) {
    for (final job in _jobs.reversed) {
      if (job.videoId == videoId &&
          !const {'SUCCEEDED', 'FAILED', 'CANCELLED'}.contains(job.status)) {
        return job;
      }
    }
    return null;
  }

  DateTime? _oldestQueuedAt() {
    final queued = _jobs.where((job) => job.status == 'QUEUED');
    if (queued.isEmpty) return null;
    return queued
        .map((job) => job.createdAt)
        .reduce((left, right) => left.isBefore(right) ? left : right);
  }

  String _correlation(AiTaskEvent event) =>
      '${event.traceId}|${event.contentId}|${event.taskType}|${event.locale}';
}

String _safeStage(String value) {
  const allowed = {
    'WAITING',
    'FETCH',
    'AUDIO',
    'TRANSCRIPTION',
    'ALIGNMENT',
    'TRANSLATION',
    'FURIGANA',
    'TIMING',
    'QA',
    'FINALIZE'
  };
  return allowed.contains(value) ? value : 'UNKNOWN';
}

String? _safeErrorCode(String? value) {
  if (value == null || value.isEmpty) return null;
  if (RegExp(r'^[A-Z][A-Z0-9_]{0,63}$').hasMatch(value)) return value;
  return 'SANITIZED_ERROR';
}
