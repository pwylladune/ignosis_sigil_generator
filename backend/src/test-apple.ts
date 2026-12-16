process.env.NODE_ENV = 'test';
import assert from 'node:assert/strict';
import { createSign, generateKeyPairSync } from 'crypto';
import http from 'http';
import { config } from './config.js';
import { createApp, routingVerifier } from './server.js';
import { ReceiptValidatorService } from './services/receiptValidator.js';
import { RiteBurnService } from './services/riteBurn.js';
import { RiteLedger } from './services/riteLedger.js';
import {
  AppStoreVerifier,
  AppleNotification,
  AppleTransaction,
  AppleUnavailable,
  AppleVerifier,
  appleRootCertificate,
} from './services/appleRite.js';
import { FakeChain } from './test-support.js';

const J = config.riteJoules;
const RITE = 'net.ignosis.studio.rite.pack7';
const C1 = 'a'.repeat(64);
const C2 = 'b'.repeat(64);
const C3 = 'c'.repeat(64);
const C = (k: number) => k.toString(16).padStart(64, 'a');
/** A stand-in for the signed transaction the device holds for transaction [n]. */
const jws = (n: number) => `eyJhbGciOiJFUzI1NiJ9.eyJ0eCI6${'x'.repeat(20)}${n}.c2lnbmF0dXJl${'y'.repeat(20)}`;

/** The App Store as signed data reaches the server; tests change transactions in place. */
class FakeApple implements AppleVerifier {
  txs = new Map<string, AppleTransaction>();
  notifications = new Map<string, AppleNotification>();

  /** A completed sandbox purchase of seven rites. */
  buy(n: number, overrides: Partial<AppleTransaction> = {}) {
    this.txs.set(jws(n), {
      transactionId: `200000000000${n}`,
      productId: RITE,
      bundleId: 'net.ignosis.studio',
      type: 'Consumable',
      environment: 'Sandbox',
      ...overrides,
    });
  }
  /** Apple cannot be reached. */
  down = false;
  async transaction(s: string) {
    if (this.down) throw new AppleUnavailable('down');
    const t = this.txs.get(s);
    if (!t) throw new Error('bad signature');
    return t;
  }
  async notification(s: string) {
    const n = this.notifications.get(s);
    if (!n) throw new Error('bad signature');
    return n;
  }
}

async function routeTests() {
  const chain = new FakeChain();
  const ledger = new RiteLedger(':memory:');
  const burns = new RiteBurnService(chain, ledger, { joules: J, pollMs: 1, timeoutMs: 20 });
  const apple = new FakeApple();
  const rite = { burns, check: null, apple: { verifier: apple, ledger } };
  const server = http.createServer(createApp({ rite })).listen(0);
  const base = `http://localhost:${(server.address() as any).port}/api/v1`;
  const post = (path: string, body: object) =>
    fetch(`${base}${path}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    }).then(async (r) => ({ status: r.status, body: (await r.json()) as any }));
  const consecrate = (receiptData: string, commitment: string, productId = RITE) =>
    post('/rite/consecrate', { platform: 'ios', productId, receiptData, commitment });

  // 1. Unsigned or forged data, other products, other apps and non-consumables buy nothing.
  assert.equal((await consecrate(jws(1), C1)).status, 402, 'unknown to Apple');
  assert.equal((await consecrate('not-a-jws', C1)).status, 402);
  apple.buy(2, { productId: 'net.ignosis.studio.skin.cosmic' });
  apple.buy(3, { bundleId: 'com.example.other' });
  apple.buy(4, { type: 'Non-Consumable' });
  for (const n of [2, 3, 4]) assert.equal((await consecrate(jws(n), C1)).status, 402);
  assert.equal(chain.totalBurnt(), 0);

  // 2. Off mainnet, real money is refused: only sandbox purchases count.
  apple.buy(5, { environment: 'Production' });
  assert.equal((await consecrate(jws(5), C1)).status, 402);

  // 3. A sandbox purchase of seven rites burns seven times, once per intent;
  //    asking again for an intent finds its burn. The product is Apple's word,
  //    not the client's.
  apple.buy(6);
  const ok = await consecrate(jws(6), C1, 'net.ignosis.studio.rite.pack100');
  assert.equal(ok.status, 200);
  assert.equal(ok.body.joules, J);
  assert.equal(ok.body.remaining, 6);
  assert.equal((await consecrate(jws(6), C1)).body.signature, ok.body.signature);
  for (let k = 2; k <= 7; k++) assert.equal((await consecrate(jws(6), C(k))).body.remaining, 7 - k);
  const eighth = await consecrate(jws(6), C3);
  assert.equal(eighth.status, 409);
  assert.equal(eighth.body.exhausted, true);
  assert.equal(chain.totalBurnt(), 7 * J);

  // 4. A refund notification revokes a package's unused rites; burns made stay.
  apple.buy(7);
  assert.equal((await consecrate(jws(7), C1)).status, 200);
  apple.notifications.set('refund-7', {
    notificationType: 'REFUND',
    transaction: apple.txs.get(jws(7)),
  });
  assert.equal((await post('/apple/notifications', { signedPayload: 'refund-7' })).status, 200);
  const refunded = await consecrate(jws(7), C2);
  assert.equal(refunded.status, 402);
  assert.equal(refunded.body.revoked, true, 'the app is told, so it can finish the dead transaction');
  //    A reversed refund gives the unused rites back.
  apple.notifications.set('reversed-7', { notificationType: 'REFUND_REVERSED', transaction: apple.txs.get(jws(7)) });
  assert.equal((await post('/apple/notifications', { signedPayload: 'reversed-7' })).status, 200);
  assert.equal((await consecrate(jws(7), C2)).body.remaining, 5);
  apple.notifications.set('refund-7b', { notificationType: 'REFUND', transaction: apple.txs.get(jws(7)) });
  await post('/apple/notifications', { signedPayload: 'refund-7b' });
  //    A refund that arrives before the app ever asked is remembered too.
  apple.buy(8);
  apple.notifications.set('revoke-8', { notificationType: 'REVOKE', transaction: apple.txs.get(jws(8)) });
  assert.equal((await post('/apple/notifications', { signedPayload: 'revoke-8' })).status, 200);
  assert.equal((await consecrate(jws(8), C1)).status, 402);
  //    A transaction Apple itself marks revoked buys nothing.
  apple.buy(9, { revocationDate: Date.now() });
  assert.equal((await consecrate(jws(9), C1)).status, 402);
  //    Other notifications change nothing; forged ones are refused.
  apple.buy(10);
  apple.notifications.set('test-10', { notificationType: 'TEST', transaction: apple.txs.get(jws(10)) });
  assert.equal((await post('/apple/notifications', { signedPayload: 'test-10' })).status, 200);
  assert.equal((await consecrate(jws(10), C1)).status, 200);
  assert.equal((await post('/apple/notifications', { signedPayload: 'forged' })).status, 400);
  assert.equal((await post('/apple/notifications', {})).status, 400);
  //    An Apple outage is "try again" (502), not a refusal that would drop the credit.
  apple.down = true;
  const outage = await consecrate(jws(10), C2);
  assert.equal(outage.status, 502);
  assert.equal(outage.body.revoked, undefined);
  apple.down = false;
  assert.equal(chain.totalBurnt(), 10 * J);
  server.close();

  // 5. On mainnet both count: App Review and TestFlight can only buy in the sandbox.
  const saved = config.solanaCluster;
  Object.assign(config, { solanaCluster: 'mainnet-beta' });
  try {
    const mainnet = routingVerifier(rite, new ReceiptValidatorService());
    apple.buy(11);
    apple.buy(12, { environment: 'Production' });
    const sandbox = await mainnet.verifyReceipt({ platform: 'ios', receiptData: jws(11), productId: RITE });
    assert.deepEqual([sandbox.isValid, sandbox.environment], [true, 'sandbox']);
    const real = await mainnet.verifyReceipt({ platform: 'ios', receiptData: jws(12), productId: RITE });
    assert.deepEqual([real.isValid, real.environment], [true, 'production']);
  } finally {
    Object.assign(config, { solanaCluster: saved });
  }

  // 6. Without iOS configured, iOS rites are refused.
  const off = http.createServer(createApp({ rite: { burns, check: null } })).listen(0);
  const offBase = `http://localhost:${(off.address() as any).port}/api/v1`;
  const refused = await fetch(`${offBase}/rite/consecrate`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ platform: 'ios', productId: RITE, receiptData: jws(6), commitment: C1 }),
  });
  assert.equal(refused.status, 402);
  off.close();
}

/** Apple's own library, with the pinned root: a transaction not signed by Apple is refused. */
async function verifierTests() {
  const root = appleRootCertificate();
  assert.equal(root.length > 500, true);
  assert.throws(() => new AppStoreVerifier({ bundleId: 'net.ignosis.studio', sandbox: false }), /APPLE_APP_ID/);

  // A forgery: Apple's real root certificate in the chain, but signed with our own key.
  const { privateKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
  const b64 = (o: object) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const der = root.toString('base64');
  const unsigned = `${b64({ alg: 'ES256', x5c: [der, der, der] })}.${b64({
    transactionId: '2000000000000001',
    productId: RITE,
    bundleId: 'net.ignosis.studio',
    type: 'Consumable',
    environment: 'Sandbox',
    signedDate: Date.now(),
  })}`;
  const sig = createSign('SHA256').update(unsigned).sign({ key: privateKey, dsaEncoding: 'ieee-p1363' }).toString('base64url');
  const forged = `${unsigned}.${sig}`;
  // Offline: certificate revocation lookups would need the network.
  const verifier = new AppStoreVerifier({ bundleId: 'net.ignosis.studio', sandbox: true });
  for (const v of (verifier as any).verifiers) v.enableOnlineChecks = false;
  await assert.rejects(verifier.transaction(forged), (e: any) => {
    // VerificationStatus.VERIFICATION_FAILURE (1) or INVALID_CERTIFICATE (6), not a parse error.
    assert.ok([1, 6].includes(e?.status), `unexpected rejection: ${e?.status} ${e?.message}`);
    return true;
  });
  await assert.rejects(verifier.transaction('a.b.c'));
  // In production a forgery is tried against both environments and still refused.
  const production = new AppStoreVerifier({ bundleId: 'net.ignosis.studio', sandbox: false, appAppleId: 1234567890 });
  for (const v of (production as any).verifiers) v.enableOnlineChecks = false;
  await assert.rejects(production.transaction(forged));
}

routeTests()
  .then(verifierTests)
  .then(() =>
    console.log('✅ Apple: signed consumables only, sandbox only off mainnet (and accepted on it, for review), one burn per rite, refunds revoke unused rites and say so, outages retry, forgeries refused.')
  )
  .catch((e) => {
    console.error('❌ Apple test failed:', e);
    process.exit(1);
  });
