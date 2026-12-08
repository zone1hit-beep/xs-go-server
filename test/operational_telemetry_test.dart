import 'package:test/test.dart';
import 'package:xs_go_server/operational_telemetry.dart';

void main() {
  late DateTime now;
  late OperationalTelemetry telemetry;

  setUp(() {
    now = DateTime.utc(2026, 8, 23, 12);
    telemetry = OperationalTelemetry(
      workerId: 'backend-subtitle-worker',
      workerType: 'IN_PROCESS',
      staleAfter: const Duration(seconds: 30),
      offlineAfter: const Duration(seconds: 90),
      now: () => now,
    );
  });

  test('queue snapshot maps the real sequential lifecycle and stays bounded',
      () {
    telemetry.enqueue(videoId: 11);
    telemetry.enqueue(videoId: 12);
    now = now.add(const Duration(seconds: 1));
    telemetry.claim(videoId: 11, stage: 'FETCH');
    telemetry.updateStage(videoId: 11, stage: 'TRANSCRIPTION');

    final summary = telemetry.queueSummary();
    expect(summary['queued'], 1);
    expect(summary['processing'], 1);
    expect(summary['failed'], 0);
    expect(summary['currentVideoId'], 11);

    final page = telemetry.jobs(limit: 1);
    expect(page.items, hasLength(1));
    expect(page.items.single.status, 'PROCESSING');
    expect(page.items.single.stage, 'TRANSCRIPTION');
    expect(page.nextCursor, isNotNull);
  });

  test(
      'worker state is derived from heartbeat freshness and never stored online',
      () {
    expect(telemetry.workerSnapshot().status, 'IDLE');
    telemetry.claim(videoId: 11, stage: 'FETCH');
    expect(telemetry.workerSnapshot().status, 'BUSY');

    now = now.add(const Duration(seconds: 31));
    expect(telemetry.workerSnapshot().status, 'STALE');
    now = now.add(const Duration(seconds: 60));
    expect(telemetry.workerSnapshot().status, 'OFFLINE');
  });

  test('job errors are sanitized and four locale evidence is never inferred',
      () {
    telemetry.enqueue(videoId: 11);
    telemetry.claim(videoId: 11, stage: 'TRANSLATION');
    telemetry.fail(
      videoId: 11,
      errorCode: 'Bearer secret-token /Users/owner/private',
    );
    final job = telemetry.jobs(limit: 10).items.single;
    expect(job.status, 'FAILED');
    expect(job.lastErrorCode, 'SANITIZED_ERROR');
    expect(job.localeCoverage, {
      'vi': 'UNKNOWN',
      'my': 'UNKNOWN',
      'ne': 'UNKNOWN',
      'id': 'UNKNOWN',
    });
  });

  test(
      'duplicate charge correlation requires supplied local result on exact trace',
      () {
    telemetry.recordAiEvent(AiTaskEvent(
      taskId: 'task-1',
      traceId: 'trace-1',
      contentId: '11',
      taskType: 'TRANSLATION',
      locale: 'vi',
      engine: 'OLLAMA',
      provider: 'Ollama',
      model: 'qwen',
      status: 'SUCCEEDED',
      outcome: 'SUPPLIED',
      startedAt: now,
      completedAt: now,
      cacheHit: false,
      cloudFallback: false,
      costEvidence: 'UNKNOWN',
      amount: null,
      currency: null,
    ));
    telemetry.recordAiEvent(AiTaskEvent(
      taskId: 'task-2',
      traceId: 'trace-1',
      contentId: '11',
      taskType: 'TRANSLATION',
      locale: 'vi',
      engine: 'CLOUD',
      provider: 'Anthropic',
      model: 'haiku',
      status: 'SUCCEEDED',
      outcome: 'CHARGED',
      startedAt: now,
      completedAt: now,
      cacheHit: false,
      cloudFallback: true,
      costEvidence: 'PROVIDER_REPORTED',
      amount: 0.01,
      currency: 'USD',
    ));
    telemetry.recordAiEvent(AiTaskEvent(
      taskId: 'task-3',
      traceId: 'trace-2',
      contentId: '11',
      taskType: 'TRANSLATION',
      locale: 'vi',
      engine: 'CLOUD',
      provider: 'Anthropic',
      model: 'haiku',
      status: 'SUCCEEDED',
      outcome: 'CHARGED',
      startedAt: now,
      completedAt: now,
      cacheHit: false,
      cloudFallback: true,
      costEvidence: 'PROVIDER_REPORTED',
      amount: 0.01,
      currency: 'USD',
    ));

    final anomalies = telemetry.duplicateCloudChargeAnomalies();
    expect(anomalies, hasLength(1));
    expect(anomalies.single.traceId, 'trace-1');
  });
}
