import { createHash } from 'crypto';
import { readFileSync } from 'fs';
import { join } from 'path';
import { Environment, SignedDataVerifier, VerificationException, VerificationStatus } from '@apple/app-store-server-library';
import { PurchaseVerificationResult } from './receiptValidator.js';
import { RiteLedger } from './riteLedger.js';
import { ritePackByProduct } from './ritePacks.js';

/** What the rite needs from a signed App Store transaction. */
export interface AppleTransaction {
  transactionId: string;
  productId: string;
  bundleId: string;
  /** "Consumable" for a rite package. */
  type: string;
  /** "Sandbox" or "Production". */
  environment: string;
  /** Set when Apple refunded or revoked the purchase. */
  revocationDate?: number;
}

/** A decoded App Store Server Notification (V2). */
export interface AppleNotification {
  notificationType: string;
  /** The transaction it is about, when there is one. */
  transaction?: AppleTransaction;
}

/**
 * Checks Apple's signatures; a fake stands in for it in tests. Both methods
 * throw when the signed data is not genuinely Apple's, for this app.
 */
export interface AppleVerifier {
  transaction(jws: string): Promise<AppleTransaction>;
  notification(signedPayload: string): Promise<AppleNotification>;
}

/** Ledger key of an App Store transaction: its rites are spent against it. */
export const iosPurchaseId = (transactionId: string) => `ios:${transactionId}`;

/** Signed transactions are compact JWS: three base64url parts. */
export const APPLE_JWS = /^[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}$/;

/** SHA-256 of Apple Root CA - G3 (DER), as Apple publishes it. */
export const APPLE_ROOT_G3_SHA256 = '63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179';

/** Apple Root CA - G3, read from the repository and checked against its fingerprint. */
export function appleRootCertificate(): Buffer {
  const der = readFileSync(join(__dirname, '..', '..', 'certs', 'AppleRootCA-G3.cer'));
  const sha = createHash('sha256').update(der).digest('hex');
  if (sha !== APPLE_ROOT_G3_SHA256) throw new Error('certs/AppleRootCA-G3.cer is not Apple Root CA - G3');
  return der;
}

const toTransaction = (t: any): AppleTransaction => ({
  transactionId: String(t.transactionId ?? ''),
  productId: String(t.productId ?? ''),
  bundleId: String(t.bundleId ?? ''),
  type: String(t.type ?? ''),
  environment: String(t.environment ?? ''),
  revocationDate: t.revocationDate === undefined ? undefined : Number(t.revocationDate),
});

/** Apple could not be asked (e.g. a certificate revocation lookup failed): try again later. */
export class AppleUnavailable extends Error {}

/**
 * Apple's own library: the x5c chain must lead to Apple Root CA - G3, the
 * leaf and intermediate must carry Apple's marker extensions, and the bundle
 * ID and environment must be this app's.
 *
 * In production the sandbox is accepted too: App Review and TestFlight buy
 * with sandbox accounts against the production server, and Apple's guidance
 * is to try production first, then the sandbox. The transaction's own
 * environment field says which it was.
 */
export class AppStoreVerifier implements AppleVerifier {
  private readonly verifiers: SignedDataVerifier[];

  constructor(options: { bundleId: string; sandbox: boolean; appAppleId?: number }) {
    if (!options.sandbox && !options.appAppleId) throw new Error('APPLE_APP_ID is required in production');
    const roots = [appleRootCertificate()];
    // Online checks look up certificate revocation (OCSP) on every new chain.
    const sandbox = new SignedDataVerifier(roots, true, Environment.SANDBOX, options.bundleId);
    this.verifiers = options.sandbox
      ? [sandbox]
      : [new SignedDataVerifier(roots, true, Environment.PRODUCTION, options.bundleId, options.appAppleId), sandbox];
  }

  /** Each environment in turn; an outage is [AppleUnavailable], a forgery the last refusal. */
  private async first<T>(check: (v: SignedDataVerifier) => Promise<T>): Promise<T> {
    let last: unknown;
    for (const v of this.verifiers) {
      try {
        return await check(v);
      } catch (e) {
        if (e instanceof VerificationException && e.status === VerificationStatus.RETRYABLE_VERIFICATION_FAILURE) {
          throw new AppleUnavailable('Apple could not be reached to check the signature');
        }
        last = e;
        if (!(e instanceof VerificationException && e.status === VerificationStatus.INVALID_ENVIRONMENT)) break;
      }
    }
    throw last;
  }

  async transaction(jws: string): Promise<AppleTransaction> {
    return toTransaction(await this.first((v) => v.verifyAndDecodeTransaction(jws)));
  }

  async notification(signedPayload: string): Promise<AppleNotification> {
    return this.first(async (v) => {
      const n = await v.verifyAndDecodeNotification(signedPayload);
      const signed = n.data?.signedTransactionInfo;
      return {
        notificationType: String(n.notificationType ?? ''),
        transaction: signed ? toTransaction(await v.verifyAndDecodeTransaction(signed)) : undefined,
      };
    });
  }
}

export interface AppleVerifierOptions {
  bundleId: string;
  /**
   * True off mainnet: only sandbox purchases (TestFlight, sandbox testers), so
   * real money never buys a devnet burn. On mainnet both are accepted: App
   * Review and TestFlight testers can only buy in the sandbox, and are invited
   * by the developer, so their burns are the price of review.
   */
  sandboxOnly: boolean;
}

/**
 * Verifies an iOS rite: [jws] is the StoreKit 2 transaction as the device
 * received it. Apple's signature decides that it is a completed purchase of a
 * rite package; the ledger decides whether a refund has revoked it. The app
 * finishes the transaction only once its package's rites are all burnt.
 */
export class AppleCreditVerifier {
  constructor(
    private readonly apple: AppleVerifier,
    private readonly ledger: RiteLedger,
    private readonly options: AppleVerifierOptions
  ) {}

  async verify(jws: string): Promise<PurchaseVerificationResult> {
    const environment = this.options.sandboxOnly ? 'sandbox' : 'production';
    const invalid = (errorMessage: string, revoked = false): PurchaseVerificationResult => ({
      isValid: false,
      productId: '',
      transactionId: '',
      purchaseTime: Date.now(),
      environment,
      errorMessage,
      revoked,
    });
    if (!APPLE_JWS.test(jws)) return invalid('Not a signed App Store transaction');

    let t: AppleTransaction;
    try {
      t = await this.apple.transaction(jws);
    } catch (e: any) {
      // An outage is not a refusal: thrown on, so the route answers "try again".
      if (e instanceof AppleUnavailable) throw e;
      console.error(`[apple] Transaction refused: ${e?.message ?? e}`);
      return invalid('Not a genuine App Store transaction');
    }
    const pack = ritePackByProduct(t.productId);
    if (!pack || t.type !== 'Consumable') return invalid('Not a rite package');
    if (t.bundleId !== this.options.bundleId || !t.transactionId) return invalid('Not this app');
    if (this.options.sandboxOnly && t.environment !== 'Sandbox') return invalid('Real purchases are refused here');
    this.ledger.recordCredit({
      sessionId: iosPurchaseId(t.transactionId),
      paymentIntent: iosPurchaseId(t.transactionId),
      amountTotal: 0,
      currency: '',
      rites: pack.rites,
    });
    if (t.revocationDate !== undefined) this.ledger.revokeCredits(iosPurchaseId(t.transactionId));
    if (this.ledger.getCredit(iosPurchaseId(t.transactionId))?.state !== 'paid') {
      // Said so, so the app finishes the transaction instead of holding a
      // dead credit that blocks buying the same package again.
      return invalid('Payment was refunded or revoked', true);
    }
    return {
      isValid: true,
      productId: t.productId,
      transactionId: t.transactionId,
      purchaseTime: Date.now(),
      environment: t.environment === 'Sandbox' ? 'sandbox' : 'production',
    };
  }

  /**
   * An App Store Server Notification. A refund or revocation revokes the
   * transaction's unused rites; a burn already made stays. Returns whether the
   * payload was genuine (Apple retries a notification answered with an error).
   */
  async notify(signedPayload: string): Promise<boolean> {
    let n: AppleNotification;
    try {
      n = await this.apple.notification(signedPayload);
    } catch (e: any) {
      // Apple retries a notification answered with an error, so an outage throws on.
      if (e instanceof AppleUnavailable) throw e;
      console.error(`[apple] Notification refused: ${e?.message ?? e}`);
      return false;
    }
    if ((n.notificationType === 'REFUND' || n.notificationType === 'REVOKE') && n.transaction?.transactionId) {
      const id = iosPurchaseId(n.transaction.transactionId);
      // Recorded even if the app never asked yet, so a later request is refused.
      const pack = ritePackByProduct(n.transaction.productId);
      if (pack) this.ledger.recordCredit({ sessionId: id, paymentIntent: id, amountTotal: 0, currency: '', rites: pack.rites });
      const revoked = this.ledger.revokeCredits(id);
      if (revoked) console.log(`[apple] revoked ${revoked} refunded credit(s)`);
    }
    if (n.notificationType === 'REFUND_REVERSED' && n.transaction?.transactionId) {
      // Apple took the refund back: the unused rites can be spent again.
      const restored = this.ledger.restoreCredits(iosPurchaseId(n.transaction.transactionId));
      if (restored) console.log(`[apple] restored ${restored} credit(s) after a reversed refund`);
    }
    return true;
  }
}
