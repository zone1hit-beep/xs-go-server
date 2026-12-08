import {readFile} from 'node:fs/promises';

import {
  APIException,
  AppStoreServerAPIClient,
  Environment,
  SignedDataVerifier,
  VerificationException,
  VerificationStatus,
} from '@apple/app-store-server-library';

import {
  AppleApiUnavailableError,
  EvidenceError,
  normalizeNotification,
  normalizeTransaction,
} from './evidence.js';

const validJws = (value) => typeof value === 'string' && value.length > 0 && value.length <= 262144;
const validTransactionId = (value) =>
  typeof value === 'string' && /^[A-Za-z0-9.-]{1,256}$/.test(value);

/**
 * Bằng chứng của môi trường KHÁC bị thư viện Apple chặn TRƯỚC khi code mình
 * kịp nhìn thấy payload, nên phải dịch lại status của nó để tầng song môi
 * trường biết đây là "sai môi trường" chứ không phải "bằng chứng giả".
 *
 * Vì sao cần cả INVALID_APP_IDENTIFIER: notification của Sandbox KHÔNG có
 * `appAppleId`, còn verifier Production thì bắt buộc khớp `appAppleId`
 * (`verifyNotification` trong jws_verification.js kiểm app identifier TRƯỚC
 * environment). Nếu chỉ nhận INVALID_ENVIRONMENT thì notification Sandbox của
 * Apple App Review sẽ bị loại thẳng, không bao giờ chạm tới verifier Sandbox.
 *
 * An toàn: verifier Sandbox vẫn tự kiểm `bundleId` và vẫn phải verify chuỗi
 * chứng chỉ Apple. Bằng chứng giả bị loại ở CẢ HAI môi trường.
 */
const ENVIRONMENT_STATUSES = new Set([
  VerificationStatus.INVALID_ENVIRONMENT,
  VerificationStatus.INVALID_APP_IDENTIFIER,
]);

const evidenceCall = async (operation) => {
  try {
    return await operation();
  } catch (error) {
    if (error instanceof EvidenceError) throw error;
    if (error instanceof VerificationException &&
        ENVIRONMENT_STATUSES.has(error.status)) {
      throw new EvidenceError('environment_mismatch');
    }
    throw new EvidenceError();
  }
};

export function createAppleService({config, verifier, apiClient, now = Date.now}) {
  return Object.freeze({
    async verifyTransaction(signedTransaction) {
      if (!validJws(signedTransaction)) throw new EvidenceError('invalid_jws_shape');
      const decoded = await evidenceCall(() =>
        verifier.verifyAndDecodeTransaction(signedTransaction));
      return normalizeTransaction(decoded, config, {now: now()});
    },

    async verifyNotification(signedPayload) {
      if (!validJws(signedPayload)) throw new EvidenceError('invalid_jws_shape');
      const outer = await evidenceCall(() =>
        verifier.verifyAndDecodeNotification(signedPayload));
      const transactionJws = outer?.data?.signedTransactionInfo;
      if (!validJws(transactionJws)) throw new EvidenceError('missing_nested_transaction');
      const transaction = await evidenceCall(() =>
        verifier.verifyAndDecodeTransaction(transactionJws));
      let renewalVerified = false;
      const renewalJws = outer?.data?.signedRenewalInfo;
      if (validJws(renewalJws)) {
        await evidenceCall(() => verifier.verifyAndDecodeRenewalInfo(renewalJws));
        renewalVerified = true;
      }
      if (transaction.type === 'Auto-Renewable Subscription' && !renewalVerified) {
        throw new EvidenceError('missing_nested_renewal');
      }
      return normalizeNotification(outer, transaction, renewalVerified, config, now());
    },

    async getTransactionInfo(transactionId) {
      if (!validTransactionId(transactionId)) {
        throw new EvidenceError('invalid_transaction_id');
      }
      let response;
      try {
        response = await apiClient.getTransactionInfo(transactionId);
      } catch (error) {
        if (error instanceof APIException && error.httpStatusCode === 404) {
          throw new EvidenceError('transaction_not_found');
        }
        throw new AppleApiUnavailableError();
      }
      if (!validJws(response?.signedTransactionInfo)) {
        throw new EvidenceError('missing_authoritative_jws');
      }
      const decoded = await evidenceCall(() =>
        verifier.verifyAndDecodeTransaction(response.signedTransactionInfo));
      return normalizeTransaction(decoded, config, {
        now: now(),
        serverApiReconciled: true,
      });
    },
  });
}

async function createSingleEnvironmentService(config, environmentName) {
  const [signingKey, ...rootCertificates] = await Promise.all([
    readFile(config.keyPath, 'utf8'),
    ...config.rootCertificatePaths.map((rootPath) => readFile(rootPath)),
  ]);
  const environment = environmentName === 'PRODUCTION'
    ? Environment.PRODUCTION
    : Environment.SANDBOX;
  const verifier = new SignedDataVerifier(
    rootCertificates,
    true,
    environment,
    config.bundleId,
    environment === Environment.PRODUCTION ? config.appAppleId : undefined,
  );
  const apiClient = new AppStoreServerAPIClient(
    signingKey,
    config.keyId,
    config.issuerId,
    config.bundleId,
    environment,
  );
  // Mỗi môi trường có config riêng để evidence.js vẫn kiểm tra NGHIÊM NGẶT
  // rằng environment trong JWS khớp môi trường đang xác minh.
  const scoped = Object.freeze({...config, environment: environmentName});
  return createAppleService({config: scoped, verifier, apiClient});
}

/**
 * Xác minh được CẢ HAI môi trường Apple trong cùng một tiến trình.
 *
 * Vì sao cần: `APPLE_ENVIRONMENT` trước đây chỉ nhận đúng MỘT giá trị, nên
 * server chỉ xác minh được Sandbox HOẶC Production.
 *   * đặt PRODUCTION ⇒ giao dịch Sandbox của Apple App Review bị từ chối
 *     ('environment_mismatch') ⇒ mua xong không được cấp quyền ⇒ reject;
 *   * đặt SANDBOX  ⇒ khách trả tiền thật sau khi lên store bị từ chối.
 * Không có cách nào phục vụ đồng thời reviewer và khách thật.
 *
 * Cách xử lý (đúng khuyến nghị của Apple): thử Production trước, thất bại vì
 * lý do liên quan tới môi trường thì thử Sandbox. Giá trị `environment` trả về
 * luôn lấy từ JWS đã xác minh, nên phía Dart ghi ledger vẫn tách đúng 2 môi
 * trường và không thể lẫn quyền giữa chúng.
 */
export function createDualEnvironmentAppleService({
  production,
  sandbox,
  logger = () => {},
}) {
  const environmentIssue = (error) =>
    error instanceof EvidenceError
      ? error.reason === 'environment_mismatch' ||
        error.reason === 'notification_environment_mismatch' ||
        error.reason === 'transaction_not_found'
      : error instanceof AppleApiUnavailableError;

  const both = async (method, arg) => {
    let primaryError;
    try {
      return await production[method](arg);
    } catch (error) {
      if (!environmentIssue(error)) throw error;
      primaryError = error;
    }
    try {
      const result = await sandbox[method](arg);
      logger(`apple verifier: ${method} resolved in SANDBOX`);
      return result;
    } catch (fallbackError) {
      // Lỗi của Sandbox thường sát thực tế hơn khi Production chỉ báo
      // "không thuộc môi trường này".
      throw fallbackError instanceof EvidenceError ? fallbackError : primaryError;
    }
  };

  return Object.freeze({
    verifyTransaction: (jws) => both('verifyTransaction', jws),
    verifyNotification: (payload) => both('verifyNotification', payload),
    getTransactionInfo: (id) => both('getTransactionInfo', id),
  });
}

export async function createProductionAppleService(config, {logger} = {}) {
  if (config.environment !== 'AUTO') {
    return createSingleEnvironmentService(config, config.environment);
  }
  const [production, sandbox] = await Promise.all([
    createSingleEnvironmentService(config, 'PRODUCTION'),
    createSingleEnvironmentService(config, 'SANDBOX'),
  ]);
  return createDualEnvironmentAppleService({production, sandbox, logger});
}
