// ============================================================
//  XÁC MINH SONG MÔI TRƯỜNG (Sandbox + Production)
// ============================================================
//
// Trước đây APPLE_ENVIRONMENT chỉ nhận MỘT giá trị nên server chỉ phục vụ được
// một trong hai: Apple App Review (Sandbox) HOẶC khách trả tiền thật
// (Production). Đặt sai bên nào là bên đó mua xong không được cấp quyền.
// APPLE_ENVIRONMENT=AUTO dựng cả hai và thử lần lượt.

import assert from 'node:assert/strict';
import test from 'node:test';

import {createDualEnvironmentAppleService} from '../src/apple_service.js';
import {AppleApiUnavailableError, EvidenceError} from '../src/evidence.js';
import {appleVerifierRequiredKeys, loadConfig} from '../src/config.js';

const sandboxResult = {environment: 'Sandbox', productId: 'com.xsgo.xsGo.bjt.lifetime'};
const productionResult = {
  environment: 'Production',
  productId: 'com.xsgo.xsGo.bjt.lifetime',
};

const stub = (impl) => ({
  calls: 0,
  async verifyTransaction(jws) {
    this.calls++;
    return impl(jws);
  },
  async verifyNotification(payload) {
    this.calls++;
    return impl(payload);
  },
  async getTransactionInfo(id) {
    this.calls++;
    return impl(id);
  },
});

const rejectsWith = (reason) => () => {
  throw new EvidenceError(reason);
};

test('AUTO là giá trị hợp lệ của APPLE_ENVIRONMENT', () => {
  const env = {
    APPLE_IAP_KEY_PATH: '/tmp/key.p8',
    APPLE_IAP_KEY_ID: 'KEY1234567',
    APPLE_IAP_ISSUER_ID: '11111111-2222-3333-4444-555555555555',
    APPLE_BUNDLE_ID: 'com.xsgo.xsGo',
    APPLE_APP_ID: '6800309856',
    APPLE_ENVIRONMENT: 'AUTO',
    XSGO_APPLE_VERIFIER_TOKEN: 'x'.repeat(48),
  };
  assert.equal(appleVerifierRequiredKeys.length, 7);
  assert.equal(loadConfig(env).environment, 'AUTO');

  assert.throws(
    () => loadConfig({...env, APPLE_ENVIRONMENT: 'BOTH'}),
    /SANDBOX, PRODUCTION or AUTO/,
  );
});

test('giao dịch Production được xác minh ngay, không hỏi Sandbox', async () => {
  const production = stub(() => productionResult);
  const sandbox = stub(rejectsWith('environment_mismatch'));
  const service = createDualEnvironmentAppleService({production, sandbox});

  assert.deepEqual(await service.verifyTransaction('jws'), productionResult);
  assert.equal(production.calls, 1);
  assert.equal(sandbox.calls, 0, 'không được gọi Sandbox khi Production đã trả lời');
});

test('giao dịch Sandbox (Apple App Review) được nhận qua fallback', async () => {
  const production = stub(rejectsWith('environment_mismatch'));
  const sandbox = stub(() => sandboxResult);
  const logs = [];
  const service = createDualEnvironmentAppleService({
    production,
    sandbox,
    logger: (m) => logs.push(m),
  });

  assert.deepEqual(await service.verifyTransaction('jws'), sandboxResult);
  assert.equal(production.calls, 1);
  assert.equal(sandbox.calls, 1);
  assert.match(logs.join('\n'), /SANDBOX/);
});

test('transaction_not_found ở Production cũng thử tiếp Sandbox', async () => {
  const production = stub(rejectsWith('transaction_not_found'));
  const sandbox = stub(() => sandboxResult);
  const service = createDualEnvironmentAppleService({production, sandbox});

  assert.deepEqual(await service.getTransactionInfo('2000000123456789'), sandboxResult);
  assert.equal(sandbox.calls, 1);
});

test('notification Sandbox được nhận qua fallback', async () => {
  const production = stub(rejectsWith('notification_environment_mismatch'));
  const sandbox = stub(() => sandboxResult);
  const service = createDualEnvironmentAppleService({production, sandbox});

  assert.deepEqual(await service.verifyNotification('payload'), sandboxResult);
});

test('bằng chứng giả bị từ chối ở CẢ HAI môi trường — không lọt qua', async () => {
  const production = stub(rejectsWith('bundle_mismatch'));
  const sandbox = stub(rejectsWith('bundle_mismatch'));
  const service = createDualEnvironmentAppleService({production, sandbox});

  await assert.rejects(service.verifyTransaction('forged'), (error) => {
    assert.ok(error instanceof EvidenceError);
    assert.equal(error.reason, 'bundle_mismatch');
    assert.equal(error.statusCode, 422);
    return true;
  });
  // bundle_mismatch KHÔNG phải lỗi môi trường ⇒ dừng ngay, không thử Sandbox.
  assert.equal(sandbox.calls, 0);
});

test('lỗi không liên quan môi trường không kích hoạt fallback', async () => {
  const production = stub(rejectsWith('unsupported_product_type'));
  const sandbox = stub(() => sandboxResult);
  const service = createDualEnvironmentAppleService({production, sandbox});

  await assert.rejects(service.verifyTransaction('jws'), /Apple evidence rejected/);
  assert.equal(sandbox.calls, 0);
});

test('Production API chết vẫn thử Sandbox; cả hai chết thì báo unavailable', async () => {
  const downProduction = stub(() => {
    throw new AppleApiUnavailableError();
  });
  const okSandbox = stub(() => sandboxResult);
  assert.deepEqual(
    await createDualEnvironmentAppleService({
      production: downProduction,
      sandbox: okSandbox,
    }).getTransactionInfo('2000000123456789'),
    sandboxResult,
  );

  const bothDown = createDualEnvironmentAppleService({
    production: stub(() => {
      throw new AppleApiUnavailableError();
    }),
    sandbox: stub(() => {
      throw new AppleApiUnavailableError();
    }),
  });
  await assert.rejects(
    bothDown.getTransactionInfo('2000000123456789'),
    (error) => error.code === 'apple_api_unavailable' && error.statusCode === 503,
  );
});
