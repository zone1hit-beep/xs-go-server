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

import {VerificationException, VerificationStatus} from '@apple/app-store-server-library';

import {
  createAppleService,
  createDualEnvironmentAppleService,
} from '../src/apple_service.js';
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

// ============================================================
//  Dịch lỗi của thư viện Apple thành tín hiệu "sai môi trường"
// ============================================================
//
// Thư viện @apple/app-store-server-library chặn bằng chứng của môi trường KHÁC
// ngay trong verifyAndDecode*, TRƯỚC khi evidence.js kịp so environment. Nếu
// không dịch lại status của nó thì fallback Sandbox không bao giờ chạy và giao
// dịch Sandbox của Apple App Review sẽ bị từ chối.

const baseConfig = {
  bundleId: 'com.xsgo.xsGo',
  environment: 'PRODUCTION',
  appAppleId: 6800309856,
};

const serviceThatThrows = (error) =>
  createAppleService({
    config: baseConfig,
    verifier: {
      async verifyAndDecodeTransaction() {
        throw error;
      },
      async verifyAndDecodeNotification() {
        throw error;
      },
      async verifyAndDecodeRenewalInfo() {
        throw error;
      },
    },
    apiClient: {
      async getTransactionInfo() {
        throw error;
      },
    },
  });

const reasonOf = async (promise) => {
  try {
    await promise;
    throw new Error('đáng ra phải ném lỗi');
  } catch (error) {
    return error.reason;
  }
};

test('INVALID_ENVIRONMENT của Apple được dịch thành environment_mismatch', async () => {
  const service = serviceThatThrows(
    new VerificationException(VerificationStatus.INVALID_ENVIRONMENT),
  );
  assert.equal(await reasonOf(service.verifyTransaction('ey.jws')), 'environment_mismatch');
  assert.equal(await reasonOf(service.verifyNotification('ey.jws')), 'environment_mismatch');
});

test('INVALID_APP_IDENTIFIER cũng là sai môi trường (notification Sandbox không có appAppleId)', async () => {
  const service = serviceThatThrows(
    new VerificationException(VerificationStatus.INVALID_APP_IDENTIFIER),
  );
  assert.equal(await reasonOf(service.verifyNotification('ey.jws')), 'environment_mismatch');
});

test('lỗi chứng chỉ / verify thất bại KHÔNG được coi là sai môi trường', async () => {
  for (const status of [
    VerificationStatus.INVALID_CERTIFICATE,
    VerificationStatus.INVALID_CHAIN_LENGTH,
    VerificationStatus.VERIFICATION_FAILURE,
    VerificationStatus.FAILURE,
  ]) {
    const service = serviceThatThrows(new VerificationException(status));
    const reason = await reasonOf(service.verifyTransaction('ey.jws'));
    assert.equal(reason, 'invalid_evidence', `status ${status} bị phân loại sai`);
  }
});

test('giao dịch Sandbox đi qua ĐỦ chuỗi: Apple chặn ở Production → nhận ở Sandbox', async () => {
  const production = serviceThatThrows(
    new VerificationException(VerificationStatus.INVALID_ENVIRONMENT),
  );
  const sandboxResultTx = {environment: 'Sandbox', productId: 'com.xsgo.xsGo.bjt.lifetime'};
  const sandbox = {
    async verifyTransaction() {
      return sandboxResultTx;
    },
    async verifyNotification() {
      return sandboxResultTx;
    },
    async getTransactionInfo() {
      return sandboxResultTx;
    },
  };
  const dual = createDualEnvironmentAppleService({production, sandbox});

  const result = await dual.verifyTransaction('ey.sandbox.jws');
  assert.equal(result.environment, 'Sandbox');
});

test('environment trả về LUÔN lấy từ JWS, không lấy từ cấu hình', async () => {
  // Production trả lời được ⇒ không hỏi Sandbox ⇒ environment là 'Production'.
  const production = {
    async verifyTransaction() {
      return {environment: 'Production', productId: 'com.xsgo.xsGo.bjt.lifetime'};
    },
    async verifyNotification() {
      throw new Error('không được gọi');
    },
    async getTransactionInfo() {
      throw new Error('không được gọi');
    },
  };
  let sandboxCalls = 0;
  const sandbox = {
    async verifyTransaction() {
      sandboxCalls++;
      return {environment: 'Sandbox'};
    },
    async verifyNotification() {},
    async getTransactionInfo() {},
  };
  const dual = createDualEnvironmentAppleService({production, sandbox});

  const result = await dual.verifyTransaction('ey.production.jws');
  assert.equal(result.environment, 'Production');
  assert.equal(sandboxCalls, 0,
    'giao dịch Production KHÔNG được chạm tới đường Sandbox');
});
