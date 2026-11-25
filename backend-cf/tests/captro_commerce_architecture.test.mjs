import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import {
  captroCommerceTestSupport,
  receiptTimestamp,
  publicCommercePayload,
  validateCommerceInput,
} from '../src/commerce.ts';

const source = path => readFileSync(new URL(path, import.meta.url), 'utf8');
const worker = source('../src/index.ts');
const migration = source('../../supabase/migrations/20260904193517_captro_commerce_entitlements.sql');
const composer = source('../../ios_native/MIRA/Sources/MIRANative/Screens/NotificationLibrarySearchCreateViews.swift');
const editor = source('../../ios_native/MIRA/Sources/MIRANative/Screens/CaptroCommerceEditor.swift');
const details = source('../../ios_native/MIRA/Sources/MIRANative/Screens/CaptroCommerceDetailViews.swift');
const dashboard = source('../../ios_native/MIRA/Sources/MIRANative/Screens/CaptroCommerceDashboardViews.swift');

const baseOptions = {
  postType: 'event',
  title: 'Rooftop Party',
  description: 'One shared checkout and entitlement path.',
  visibility: 'public',
  location: 'Westlight Rooftop',
  city: 'Brooklyn',
};

test('all supported commerce post types resolve to one of the shared entitlement kinds', () => {
  assert.deepEqual(
    Object.fromEntries(Object.entries(captroCommerceTestSupport.FULFILLMENT_BY_TYPE)),
    {
      offer: 'order',
      deal: 'redemption',
      club: 'membership',
      group: 'group_access',
      meetup: 'attendance',
      event: 'ticket',
      party: 'ticket',
      ticket: 'ticket',
      access_pass: 'ticket',
      booking: 'reservation',
      reservation: 'reservation',
    },
  );
  assert.deepEqual(
    [...captroCommerceTestSupport.CONTENT_TYPES].sort(),
    Object.keys(captroCommerceTestSupport.FULFILLMENT_BY_TYPE).sort(),
  );
});

test('creator input preserves type-specific public fields but never accepts private access state', () => {
  const config = validateCommerceInput({
    enabled: true,
    contentType: 'club',
    paymentModel: 'paid',
    commerceClass: 'outside_app',
    title: 'NYC Photo Club',
    capacity: 127,
    approvalRequired: true,
    prices: [{ label: 'One-time membership', unitAmount: 800, capacity: 127 }],
    publicData: { benefits: ['Monthly walk'], rules: ['Be kind'] },
    privateConfig: { groupChatId: 'attacker-controlled' },
    entitlement: { status: 'active' },
  }, baseOptions);
  assert.equal(config.purchasable.fulfillment_type, 'membership');
  assert.equal(config.purchasable.payment_model, 'paid');
  assert.equal(config.prices[0].unit_amount, 800);
  assert.deepEqual(config.purchasable.public_data, { benefits: ['Monthly walk'], rules: ['Be kind'], moneyContractVersion: 1 });
  assert.deepEqual(config.purchasable.private_config, {});
  assert.doesNotMatch(JSON.stringify(config), /attacker-controlled|groupChatId/);
});

test('only seller-confirmed paid physical activities carry collection instructions', () => {
  for (const contentType of ['club', 'deal', 'event', 'meetup']) {
    const input = {contentType, title:'Activity', paymentModel:'paid', commerceClass:'outside_app',
      prices:[{label:'Admission',unitAmount:1500}], publicData:{organizerCollectionTime:'  at entry  '}};
    const config = value => validateCommerceInput(value, {...baseOptions,postType:contentType});
    assert.equal(config(input).purchasable.public_data.organizerCollectionTime,'at entry');
    assert.equal(config(input).prices[0].unit_amount,1500);
    for (const change of [{paymentModel:'free'}, {commerceClass:'digital'}, {publicData:{}},
      {publicData:{organizerCollectionTime:'  '}}]) {
      assert.equal(config({...input,...change}).purchasable.public_data.organizerCollectionTime,undefined);
    }
  }
});

test('free access is truly zero and paid prices cannot be less than fifty cents', () => {
  const free = validateCommerceInput({
    enabled: true,
    contentType: 'meetup',
    paymentModel: 'free',
    prices: [{ label: 'Join', unitAmount: 9999 }],
  }, baseOptions);
  assert.equal(free.prices[0].unit_amount, 0);
  assert.throws(() => validateCommerceInput({
    enabled: true,
    contentType: 'deal',
    paymentModel: 'paid',
    commerceClass: 'outside_app',
    prices: [{ label: 'Deal', unitAmount: 49 }],
  }, baseOptions), /CAPTRO_CURRENCY_AMOUNT_INVALID/);
});

test('paid checkout requires an explicit outside-app or digital classification', () => {
  assert.throws(() => validateCommerceInput({
    enabled: true,
    contentType: 'club',
    paymentModel: 'paid',
    prices: [{ label: 'Membership', unitAmount: 800 }],
  }, baseOptions), /inside or outside the app/);
  const digital = validateCommerceInput({
    enabled: true,
    contentType: 'club',
    paymentModel: 'paid',
    commerceClass: 'digital',
    prices: [{ label: 'Membership', unitAmount: 800 }],
  }, baseOptions);
  assert.equal(digital.purchasable.commerce_class, 'digital');
});

test('the Home payload exposes compact commerce facts without private configuration', () => {
  const payload = publicCommercePayload({
    id: 'purchase-config',
    post_id: 'post-id',
    content_type: 'party',
    fulfillment_type: 'ticket',
    payment_model: 'paid',
    commerce_class: 'outside_app',
    title: 'Rooftop Party',
    description: 'Saturday night',
    capacity: 150,
    quantity_committed: 72,
    confirmed_quantity: 70,
    status: 'active',
    public_data: { ageRequirement: '21+' },
    private_config: { group_chat_id: 'private-chat' },
  }, [{
    id: 'price-id', purchasable_id: 'purchase-config', label: 'General', unit_amount: 2000,
    currency: 'USD', billing_period: 'one_time', capacity: 150, quantity_committed: 72, active: true,
  }]);
  assert.equal(payload.remaining, 78);
  assert.equal(payload.joinedCount, 70);
  assert.equal(payload.lowestPrice.unitAmount, 2000);
  assert.equal(payload.viewerDestinationId, null);
  assert.doesNotMatch(JSON.stringify(payload), /private-chat|private_config/);
});

test('money, inventory, purchases and access stay out of app_posts and behind service-role RLS', () => {
  for (const table of [
    'app_purchasables', 'app_prices', 'app_booking_slots', 'app_purchases', 'app_payments',
    'app_entitlements', 'app_commerce_tickets', 'app_commerce_memberships', 'app_commerce_orders',
    'app_commerce_bookings', 'app_commerce_redemptions', 'app_commerce_attendance',
  ]) {
    assert.match(migration, new RegExp(`create table public\\.${table} \\(`));
  }
  assert.match(migration, /alter table public\.%I enable row level security/);
  assert.match(migration, /revoke all on table public\.%I from public, anon, authenticated/);
  assert.match(migration, /grant all on table public\.%I to service_role/);
  assert.match(migration, /Commerce configuration linked one-to-one with a Captro post; app_posts never stores payment state/);
});

test('purchase snapshots are immutable inputs and payment confirmation alone issues access', () => {
  assert.match(migration, /item_title, price_label, quantity, unit_amount/);
  assert.match(migration, /price_row\.unit_amount \* p_quantity/);
  assert.match(migration, /if purchase_row\.status <> 'payment_pending' then raise exception 'CAPTRO_PURCHASE_NOT_PAYABLE'/);
  assert.match(migration, /if p_amount <> purchase_row\.total_amount or upper\(p_currency\) <> purchase_row\.currency/);
  assert.match(migration, /perform public\.captro_create_entitlement_for_purchase\(purchase_row\.id\)/);
  assert.match(worker, /verifyStripeWebhookSignature\(rawBody, signature, secret\)/);
  assert.match(worker, /source === 'captro_commerce'[\s\S]*?completeCommercePurchaseFromSession/);
  assert.doesNotMatch(worker, /success_url[\s\S]{0,300}captro_create_entitlement_for_purchase/);
});

test('paid activities stop before a hold and pending purchases cannot reopen checkout', () => {
  const start = worker.split('const beginCommercePurchaseHandler')[1].split("api.post('/commerce/purchases'")[0];
  assert.ok(start.includes("purchasable.payment_model !== 'free'"));
  assert.ok(start.indexOf('return onlinePaymentUnavailable(c)') < start.indexOf('captro_begin_marketplace_purchase_v2'));
  assert.doesNotMatch(start, /await createCommerce(?:PaymentIntent|CheckoutSession)/);
  const resume = worker.split("api.post('/commerce/purchases/:purchaseId/checkout'")[1].split("api.post(")[0];
  assert.match(resume, /return onlinePaymentUnavailable/);
  assert.doesNotMatch(resume, /await createCommerce(?:PaymentIntent|CheckoutSession)/);
  assert.match(worker, /buyerStripeCustomerForUser\(c, purchase\.buyer_id, purchase\.buyer_app_user_id\)/);
  assert.match(worker, /customer: buyerCustomerId/);
  assert.match(editor, /In person \/ service/);
  assert.match(editor, /Digital access/);
});

test('booking inventory and QR passes are serialized and cannot be consumed twice', () => {
  assert.match(migration, /unique \(purchasable_id, starts_at\)/);
  assert.match(migration, /where purchasable_id = p_purchasable_id and starts_at = p_starts_at for update/);
  assert.match(migration, /CAPTRO_BOOKING_SLOT_UNAVAILABLE/);
  assert.match(migration, /select \* into ticket_row from public\.app_commerce_tickets where id = p_ticket_id for update/);
  assert.match(migration, /if ticket_row\.status <> 'active' then[\s\S]*?CAPTRO_PASS_ALREADY_USED/);
  assert.match(migration, /select \* into pass_row from public\.app_commerce_redemptions where id = p_redemption_id for update/);
  assert.match(worker, /constantTimeEqualHex\(signature, expected\)/);
});

test('creator, Details and Me surfaces use the shared commerce API without changing Home paging', () => {
  assert.match(composer, /Picker\("Access", selection: \$draft\.commerceDraft\.isPaid\)/);
  assert.match(composer, /commerceDraft\.validationError/);
  assert.match(composer, /commerce: commerceInput/);
  assert.match(details, /model\.performCommerceAction/);
  assert.match(details, /ConversationNativeView\([\s\S]*?groupId: destinationId/);
  assert.match(dashboard, /dashboardHeading\("My Stuff"\)/);
  assert.match(dashboard, /dashboardHeading\("Created"\)/);
  assert.match(dashboard, /CaptroPassScannerSheet/);
});

test('receipt dates accept real Stripe/Postgres fractions without losing the day or timezone',()=>{
 assert.equal(receiptTimestamp('2026-09-26T18:00:12.123456-04:00'),'2026-09-26T22:00:12Z');
 assert.equal(receiptTimestamp(null),null);assert.equal(receiptTimestamp('invalid'),null);
});
