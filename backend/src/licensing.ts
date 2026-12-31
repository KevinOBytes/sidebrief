// backend/src/licensing.ts
import crypto from 'crypto';
import Stripe from 'stripe';
import { query } from './db.js';
import { sendLicenseKeyEmail } from './email.js';
import { InvalidInput } from './input.js';

/** Payments need both Stripe settings. Without them nothing is sold and no licence is issued. */
export class PaymentsNotConfigured extends Error {}

function stripeSettings(): { stripe: Stripe; webhookSecret: string } {
  const secretKey = process.env.STRIPE_SECRET_KEY;
  const webhookSecret = process.env.STRIPE_WEBHOOK_SECRET;
  if (!secretKey || !webhookSecret) {
    throw new PaymentsNotConfigured('Buying a licence is not set up on this server.');
  }
  return { stripe: new Stripe(secretKey), webhookSecret };
}

/**
 * Generates a formatted cryptographic license key.
 * Format: SB-XXXX-XXXX-XXXX-XXXX
 */
export function generateLicenseKey(): string {
  const bytes = crypto.randomBytes(8).toString('hex').toUpperCase();
  const chunk1 = bytes.slice(0, 4);
  const chunk2 = bytes.slice(4, 8);
  const chunk3 = bytes.slice(8, 12);
  const chunk4 = bytes.slice(12, 16);
  return `SB-${chunk1}-${chunk2}-${chunk3}-${chunk4}`;
}

export interface LicenseRecord {
  id: string;
  license_key: string;
  email: string;
  stripe_session_id?: string;
  stripe_customer_id?: string;
  status: 'active' | 'revoked' | 'expired';
  hardware_uuid?: string;
  machine_name?: string;
  last_ip?: string;
  use_count?: number;
  activated_at?: string;
  last_used_at?: string;
  created_at: string;
}

/**
 * Starts a one-time purchase. Stripe sends people back to this server's own pages only.
 */
export async function createCheckoutSession(options: {
  email?: string;
  origin: string;
}): Promise<{ url: string; sessionId: string }> {
  const { stripe } = stripeSettings();
  const session = await stripe.checkout.sessions.create({
    payment_method_types: ['card'],
    mode: 'payment',
    customer_email: options.email,
    line_items: [
      {
        price_data: {
          currency: 'usd',
          unit_amount: 1999, // $19.99 USD
          product_data: {
            name: 'Sidebrief for macOS license',
            description: 'Meeting notes, transcription and live help for macOS.',
          },
        },
        quantity: 1,
      },
    ],
    success_url: `${options.origin}/success?session_id={CHECKOUT_SESSION_ID}`,
    cancel_url: `${options.origin}/#pricing`,
  });
  if (!session.url) throw new Error(`Stripe returned no address for checkout ${session.id}`);
  return { url: session.url, sessionId: session.id };
}

/**
 * Issues one licence for each paid checkout and emails it. Stripe repeats an event until it gets
 * a success, so the licence's id comes from the checkout, and a failed email is tried again.
 */
export async function handleStripeWebhook(rawBody: string, signature: string): Promise<void> {
  const { stripe, webhookSecret } = stripeSettings();
  let event: Stripe.Event;
  try {
    event = stripe.webhooks.constructEvent(rawBody, signature, webhookSecret);
  } catch {
    throw new InvalidInput('The webhook signature is not valid');
  }
  if (event.type !== 'checkout.session.completed' && event.type !== 'checkout.session.async_payment_succeeded') {
    return;
  }
  const session = event.data.object;
  if (session.payment_status === 'unpaid') return;

  const email = session.customer_details?.email ?? session.customer_email;
  if (!email) throw new Error(`Paid checkout ${session.id} has no email address`);
  const customerId = typeof session.customer === 'string' ? session.customer : (session.customer?.id ?? null);

  await query(
    `INSERT INTO users (id, email, name) VALUES ($1, $2, $3) ON CONFLICT (email) DO NOTHING`,
    [crypto.randomUUID(), email, session.customer_details?.name || email.split('@')[0]]
  );
  const licenseId = `stripe:${session.id}`;
  await query(
    `INSERT INTO licenses (id, license_key, email, stripe_session_id, stripe_customer_id, status)
     VALUES ($1, $2, $3, $4, $5, 'active')
     ON CONFLICT (id) DO NOTHING`,
    [licenseId, generateLicenseKey(), email, session.id, customerId]
  );
  const [waiting] = await query<{ license_key: string }>(
    `SELECT license_key FROM licenses WHERE id = $1 AND emailed_at IS NULL`,
    [licenseId]
  );
  if (!waiting) return;
  await sendLicenseKeyEmail(email, waiting.license_key);
  await query(`UPDATE licenses SET emailed_at = NOW() WHERE id = $1`, [licenseId]);
}

/**
 * Activates a license key for a given client machine hardware UUID,
 * recording IP address, machine name, and audit log.
 */
export async function activateLicense(options: {
  licenseKey: string;
  hardwareUuid?: string;
  machineName?: string;
  ipAddress?: string;
  userAgent?: string;
}): Promise<{ valid: boolean; email?: string; message: string; activatedAt?: string }> {
  const cleanKey = options.licenseKey.trim().toUpperCase();
  if (!cleanKey) {
    return { valid: false, message: 'License key is required' };
  }

  const rows = await query<LicenseRecord>(
    `SELECT * FROM licenses WHERE license_key = $1 LIMIT 1`,
    [cleanKey]
  );

  if (!rows || rows.length === 0) {
    return { valid: false, message: 'License key not found. Please verify and try again.' };
  }

  const license = rows[0];
  if (license.status !== 'active') {
    return { valid: false, message: `License is ${license.status}. Please contact support.` };
  }

  const now = new Date().toISOString();
  const logId = crypto.randomUUID();

  // 1. Record usage audit log
  await query(
    `INSERT INTO license_usage_logs (id, license_id, license_key, hardware_uuid, machine_name, ip_address, user_agent, action)
     VALUES ($1, $2, $3, $4, $5, $6, $7, 'activate')`,
    [
      logId,
      license.id,
      cleanKey,
      options.hardwareUuid || 'UNKNOWN_HWID',
      options.machineName || null,
      options.ipAddress || null,
      options.userAgent || null,
    ]
  );

  // 2. Update license record with device and IP metadata
  await query(
    `UPDATE licenses
     SET hardware_uuid = $1,
         machine_name = COALESCE($2, machine_name),
         last_ip = $3,
         last_used_at = NOW(),
         use_count = use_count + 1,
         activated_at = COALESCE(activated_at, NOW()),
         updated_at = NOW()
     WHERE id = $4`,
    [
      options.hardwareUuid || null,
      options.machineName || null,
      options.ipAddress || null,
      license.id,
    ]
  );

  return {
    valid: true,
    email: license.email,
    message: 'License successfully activated',
    activatedAt: license.activated_at || now,
  };
}

/**
 * Validates a license key and audits the request IP and machine identifier.
 */
export async function validateLicense(options: {
  licenseKey: string;
  hardwareUuid?: string;
  machineName?: string;
  ipAddress?: string;
  userAgent?: string;
}): Promise<{ valid: boolean; status: string; email?: string }> {
  const cleanKey = options.licenseKey.trim().toUpperCase();
  const rows = await query<LicenseRecord>(
    `SELECT * FROM licenses WHERE license_key = $1 LIMIT 1`,
    [cleanKey]
  );

  if (!rows || rows.length === 0) {
    return { valid: false, status: 'not_found' };
  }

  const lic = rows[0];
  const isValid = lic.status === 'active';

  // Audit validation ping
  if (options.hardwareUuid || options.ipAddress) {
    const logId = crypto.randomUUID();
    await query(
      `INSERT INTO license_usage_logs (id, license_id, license_key, hardware_uuid, machine_name, ip_address, user_agent, action)
       VALUES ($1, $2, $3, $4, $5, $6, $7, 'validate')`,
      [
        logId,
        lic.id,
        cleanKey,
        options.hardwareUuid || 'UNKNOWN_HWID',
        options.machineName || null,
        options.ipAddress || null,
        options.userAgent || null,
      ]
    );

    // Update last ping time
    await query(
      `UPDATE licenses
       SET last_ip = COALESCE($1, last_ip),
           last_used_at = NOW(),
           use_count = use_count + 1
       WHERE id = $2`,
      [options.ipAddress || null, lic.id]
    );
  }

  return {
    valid: isValid,
    status: lic.status,
    email: lic.email,
  };
}

/** When each licence was last emailed on request, so nobody can flood a buyer's inbox through this server. */
const keyEmailedAt = new Map<string, number>();
const KEY_EMAIL_INTERVAL = 5 * 60 * 1000;

/**
 * Emails a person their licence key, at most once every five minutes. The answer is the same whether or not they have one,
 * so nobody can use it to find out who bought Sidebrief.
 */
export async function requestMagicLink(address: string): Promise<{ success: boolean; message: string }> {
  const email = address.trim().toLowerCase();
  if (!email.includes('@')) throw new InvalidInput('email must be an email address');

  const [license] = await query<LicenseRecord>(
    `SELECT * FROM licenses WHERE LOWER(email) = $1 AND status = 'active' ORDER BY created_at DESC LIMIT 1`,
    [email]
  );
  if (license && Date.now() - (keyEmailedAt.get(license.id) ?? -Infinity) >= KEY_EMAIL_INTERVAL) {
    keyEmailedAt.set(license.id, Date.now());
    // Not awaited: a slower answer, or an error, would also reveal that the licence exists.
    sendLicenseKeyEmail(license.email, license.license_key).catch((error) => {
      keyEmailedAt.delete(license.id);
      console.error('A licence email could not be sent:', error);
    });
  }
  return { success: true, message: 'If this address has a licence, we are sending the key to it.' };
}
