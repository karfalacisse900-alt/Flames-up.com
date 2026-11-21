// Real Captro Worker, local Supabase Auth/Postgres and real Stripe sandbox APIs.
// The native PaymentSheet UI remains a separate device acceptance check.
import assert from 'node:assert/strict';
import { randomBytes, randomUUID } from 'node:crypto';
import { spawn } from 'node:child_process';
import { readFile, writeFile, mkdir } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';

const processes = [];
const cleanupAccounts = new Set();
const cleanupExternalAccounts = new Map();
const cleanupPrices = new Set();
const cleanupProducts = new Set();
const STRIPE_ACCOUNTS_V2_VERSION = '2026-08-26.dahlia';

function start(command, args, options = {}) {
  const child = spawn(command, args, { stdio: ['ignore', 'pipe', 'pipe'], detached: true, ...options });
  child.output = '';
  for (const stream of [child.stdout, child.stderr]) stream.on('data', bytes => {
    child.output = (child.output + bytes.toString()).slice(-50_000);
  });
  child.on('error', error => { child.startError = error.code; });
  processes.push(child);
  return child;
}

async function json(url, init = {}, expected = 200) {
  const response = await fetch(url, { ...init, redirect: 'error', signal: AbortSignal.timeout(30_000) });
  const data = await response.json().catch(() => ({}));
  const expectedStatuses = Array.isArray(expected) ? expected : [expected];
  if (!expectedStatuses.includes(response.status)) {
    const code = String(data.code || data.error?.code || data.error?.type || 'unknown').replace(/[^a-zA-Z0-9_-]/g, '').slice(0, 100);
    const parsedUrl = new URL(url);
    const providerReason = parsedUrl.hostname === 'api.stripe.com'
      ? String(data.error?.message || '')
        .replace(/https?:\/\/\S+/gi, '[url]')
        .replace(/\b(?:sk|rk|pk|whsec)_(?:test|live)?_?[a-zA-Z0-9]+\b/g, '[credential]')
        .replace(/\b(?:acct|pi|ch|po|pm|card|cus|prod|price|req)_[a-zA-Z0-9]+\b/g, '[provider-id]')
        .replace(/\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b/gi, '[email]')
        .replace(/[^\x20-\x7E]/g, ' ')
        .trim()
        .slice(0, 300)
      : '';
    throw new Error(`${parsedUrl.pathname}: HTTP ${response.status}, ${code}${providerReason ? `, ${providerReason}` : ''}`);
  }
  return data;
}

async function stripe(path, { method = 'GET', params, connectedAccount, stripeVersion } = {}) {
  const headers = { Authorization: `Bearer ${process.env.STRIPE_SECRET_KEY}` };
  if (connectedAccount) headers['Stripe-Account'] = connectedAccount;
  if (stripeVersion) headers['Stripe-Version'] = stripeVersion;
  const init = { method, headers };
  if (params) {
    headers['Content-Type'] = 'application/x-www-form-urlencoded';
    init.body = new URLSearchParams(Object.entries(params)
      .filter(([, value]) => value !== undefined && value !== null)
      .map(([key, value]) => [key, String(value)])).toString();
  }
  return json(`https://api.stripe.com/v1${path}`, init);
}

// This intentionally mirrors the native iOS SDK's publishable-key token call.
// It only ever runs in the protected Stripe test environment with Stripe's
// public test debit-card number; PAN/CVC never reach Captro's Worker.
async function stripePublishable(path, { method = 'POST', params } = {}) {
  const headers = {
    Authorization: `Bearer ${process.env.STRIPE_PUBLISHABLE_KEY}`,
    'Content-Type': 'application/x-www-form-urlencoded',
  };
  const init = { method, headers };
  if (params) {
    init.body = new URLSearchParams(Object.entries(params)
      .filter(([, value]) => value !== undefined && value !== null)
      .map(([key, value]) => [key, String(value)])).toString();
  }
  return json(`https://api.stripe.com/v1${path}`, init);
}

async function stripeV2(path, payload, idempotencyKey) {
  const headers = {
    Authorization: `Bearer ${process.env.STRIPE_SECRET_KEY}`,
    'Content-Type': 'application/json',
    'Stripe-Version': STRIPE_ACCOUNTS_V2_VERSION,
  };
  if (idempotencyKey) headers['Idempotency-Key'] = idempotencyKey;
  return json(`https://api.stripe.com/v2${path}`, {
    method: 'POST', headers, body: JSON.stringify(payload),
  });
}

async function stripeV2Get(path, includes = []) {
  const url = new URL(`https://api.stripe.com/v2${path}`);
  includes.forEach((value, index) => url.searchParams.set(`include[${index}]`, value));
  return json(url, {
    headers: {
      Authorization: `Bearer ${process.env.STRIPE_SECRET_KEY}`,
      'Stripe-Version': STRIPE_ACCOUNTS_V2_VERSION,
    },
  });
}

function recipientAccountPayload({ email, displayName, dashboard, metadata }) {
  return {
    contact_email: email,
    display_name: displayName,
    dashboard,
    identity: { country: 'us' },
    configuration: {
      recipient: {
        capabilities: {
          stripe_balance: { stripe_transfers: { requested: true } },
        },
      },
    },
    defaults: {
      currency: 'usd',
      responsibilities: { fees_collector: 'application', losses_collector: 'application' },
      locales: ['en-US'],
      profile: { product_description: 'Sales and paid access through Captro' },
    },
    metadata,
    include: ['configuration.recipient', 'identity', 'requirements', 'defaults'],
  };
}

async function waitFor(label, callback, attempts = 60, delay = 1000) {
  for (let attempt = 0; attempt < attempts; attempt++) {
    const result = await callback();
    if (result) return result;
    await sleep(delay);
  }
  throw new Error(`${label.replace(/[^a-zA-Z0-9 _-]/g, '').slice(0, 100)} timed out`);
}

async function probePlatformPaymentIntent() {
  try {
    const intent = await stripe('/payment_intents', {
      method: 'POST',
      params: {
        amount: 2000,
        currency: 'usd',
        'automatic_payment_methods[enabled]': true,
        'metadata[captro_test_run_id]': process.env.GITHUB_RUN_ID,
        'metadata[captro_probe]': 'buyer_payment_intent',
      },
    });
    assert.ok(String(intent.id || '').startsWith('pi_'));
    await stripe(`/payment_intents/${intent.id}/cancel`, { method: 'POST' });
    console.log(JSON.stringify({
      event: 'stripe_platform_payment_probe',
      paymentIntentId: intent.id,
      amount: intent.amount,
      currency: intent.currency,
      created: true,
      canceled: true,
    }));
    return true;
  } catch (error) {
    console.log(JSON.stringify({
      event: 'stripe_platform_payment_probe',
      created: false,
      code: String(error?.message || 'STRIPE_PAYMENT_INTENT_CREATE_FAILED')
        .replace(/[^a-zA-Z0-9_ -]/g, '').slice(0, 120),
    }));
    return false;
  }
}

async function createLocalUser(local, admin, api, label) {
  const suffix = `${process.env.GITHUB_RUN_ID}-${label}-${randomBytes(4).toString('hex')}`;
  const email = `captro-sandbox-${suffix}@example.com`;
  const password = randomBytes(32).toString('hex');
  const authUser = await json(`${local.API_URL}/auth/v1/admin/users`, {
    method: 'POST', headers: admin,
    body: JSON.stringify({ email, password, email_confirm: true, user_metadata: { full_name: `Captro Sandbox ${label}` } }),
  });
  const session = await json(`${api}/auth/login`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email, password, termsVersion: "2026-07-03", termsAcceptedAt: new Date().toISOString() }),
  });
  const authorized = { Authorization: `Bearer ${session.access_token}`, 'Content-Type': 'application/json' };
  await json(`${api}/auth/me`, { headers: authorized });
  const rows = await json(`${local.API_URL}/rest/v1/app_users?supabase_user_id=eq.${authUser.id}&select=*`, { headers: admin });
  assert.equal(rows.length, 1, 'Captro auth must create exactly one app user');
  const username = `sandbox_${label}_${String(process.env.GITHUB_RUN_ID).slice(-8)}_${randomBytes(2).toString('hex')}`;
  const updated = await json(`${local.API_URL}/rest/v1/app_users?id=eq.${encodeURIComponent(rows[0].id)}`, {
    method: 'PATCH', headers: { ...admin, Prefer: 'return=representation' },
    body: JSON.stringify({ username, full_name: `Captro Sandbox ${label}`, phone_verified: true }),
  });
  return { authUser, appUser: updated[0] || rows[0], authorized, email };
}

async function createReadyTestConnectedAccount(creator) {
  const created = await stripeV2('/core/accounts', recipientAccountPayload({
    email: creator.email,
    displayName: 'Captro Sandbox Creator',
    dashboard: 'none',
    metadata: {
      captro_auth_user_id: creator.authUser.id,
      captro_app_user_id: creator.appUser.id,
      captro_test_run_id: process.env.GITHUB_RUN_ID,
    },
  }), `captro-ready-account-${process.env.GITHUB_RUN_ID}-${creator.authUser.id}`);
  assert.ok(created.id?.startsWith('acct_'), 'Stripe must create the disposable payment connected account');
  cleanupAccounts.add(created.id);
  await stripe(`/accounts/${created.id}`, {
    method: 'POST',
    params: {
      email: creator.email,
      business_type: 'individual',
      'business_profile[mcc]': '7299',
      'business_profile[name]': 'Captro Sandbox Creator',
      'business_profile[product_description]': 'Disposable Captro payment integration test',
      'business_profile[support_email]': creator.email,
      'business_profile[support_phone]': '8888675309',
      'business_profile[support_url]': 'https://captro.app',
      'business_profile[url]': 'https://captro.app',
      'individual[first_name]': 'Jenny',
      'individual[last_name]': 'Rosen',
      'individual[email]': creator.email,
      'individual[phone]': '8888675309',
      'individual[dob][day]': 1,
      'individual[dob][month]': 1,
      'individual[dob][year]': 1990,
      'individual[address][line1]': 'address_full_match',
      'individual[address][city]': 'Schenectady',
      'individual[address][state]': 'NY',
      'individual[address][postal_code]': '12345',
      'individual[ssn_last_4]': '0000',
      'individual[id_number]': '000000000',
      'individual[political_exposure]': 'none',
      'tos_acceptance[date]': Math.floor(Date.now() / 1000),
      'tos_acceptance[ip]': '127.0.0.1',
      'tos_acceptance[user_agent]': 'Captro Stripe sandbox integration',
      'settings[payouts][schedule][interval]': 'manual',
      external_account: 'tok_visa_debit_us_transferSuccess',
      'metadata[captro_auth_user_id]': creator.authUser.id,
      'metadata[captro_app_user_id]': creator.appUser.id,
      'metadata[captro_test_run_id]': process.env.GITHUB_RUN_ID,
    },
  });
  let lastReadiness = null;
  for (let attempt = 0; attempt < 90; attempt++) {
    const account = await stripe(`/accounts/${created.id}?expand[]=external_accounts`);
    const accountV2 = await stripeV2Get(`/core/accounts/${created.id}`, [
      'configuration.recipient', 'requirements', 'defaults', 'identity',
    ]);
    const transferCapability = accountV2.configuration?.recipient?.capabilities
      ?.stripe_balance?.stripe_transfers;
    const cards = account.external_accounts?.data || [];
    const debit = cards.find(card => card.object === 'card' && card.funding === 'debit'
      && card.available_payout_methods?.includes('instant'));
    if (account.details_submitted && transferCapability?.status === 'active' && account.payouts_enabled
        && account.requirements?.currently_due?.length === 0 && debit) return { account, debit };
    lastReadiness = {
      detailsSubmitted: account.details_submitted === true,
      transfersEnabled: account.capabilities?.transfers === 'active',
      recipientTransferStatus: String(transferCapability?.status || '').slice(0, 40),
      recipientTransferStatusDetails: (transferCapability?.status_details || [])
        .map(value => String(value?.code || '').slice(0, 80)),
      payoutsEnabled: account.payouts_enabled === true,
      currentlyDue: (account.requirements?.currently_due || []).map(value => String(value).slice(0, 80)),
      pendingVerification: (account.requirements?.pending_verification || []).map(value => String(value).slice(0, 80)),
      disabledReason: String(account.requirements?.disabled_reason || '').slice(0, 80),
      cardAttached: cards.some(card => card.object === 'card' && card.funding === 'debit'),
      instantCardEligible: Boolean(debit),
      capabilities: Object.fromEntries(Object.entries(account.capabilities || {}).map(([key, value]) => [key, String(value).slice(0, 40)])),
    };
    await sleep(1000);
  }
  throw new Error(`Stripe test connected account not ready: ${JSON.stringify(lastReadiness)}`);
}

async function runBuyerOnly(local, admin, api) {
  const rows = path => json(local.API_URL + '/rest/v1/' + path, {headers:admin});
  const seller = await createLocalUser(local,admin,api,'unonboarded');
  const buyer = await createLocalUser(local,admin,api,'freshbuyer');
  assert.equal((await rows('app_connected_accounts?user_id=eq.'+seller.authUser.id)).length,0);
  assert.equal((await rows('app_stripe_customers?user_id=eq.'+buyer.authUser.id)).length,0);
  await json(api+'/stripe/webhook',{method:'POST',headers:{'Content-Type':'application/json'},body:'{}'},400);
  const post = await json(api+'/posts',{method:'POST',headers:seller.authorized,body:JSON.stringify({
    client_request_id:randomUUID(),post_type:'event',title:'Captro Five Dollar Sandbox Ticket',content:'Isolated payment acceptance test.',visibility:'public',
    commerce:{enabled:true,contentType:'event',paymentModel:'paid',commerceClass:'outside_app',title:'Captro Five Dollar Sandbox Ticket',
      description:'Sandbox only',locationName:'Test Venue',city:'New York',startsAt:new Date(Date.now()+86400000).toISOString(),
      endsAt:new Date(Date.now()+90000000).toISOString(),capacity:20,passRequired:true,prices:[{label:'General',unitAmount:500,capacity:20}]}
  })});
  const commerce=(await json(api+'/commerce/posts/'+post.id,{headers:buyer.authorized})).commerce;
  assert.equal(commerce.lowestPrice.unitAmount,500);assert.equal(commerce.lowestPrice.buyerTotal,500);
  for(const p of await rows('app_prices?purchasable_id=eq.'+commerce.id))if(p.stripe_price_id)cleanupPrices.add(p.stripe_price_id);
  for(const p of await rows('app_purchasables?id=eq.'+commerce.id))if(p.stripe_product_id)cleanupProducts.add(p.stripe_product_id);
  let savedCard;
  let firstCustomerId;
  const receipts=[];
  const receiptBuyers=[];
  for(const quantity of [1,2]) {
    const customer=quantity===1?buyer:await createLocalUser(local,admin,api,'quantitytwo');
    const body={contentId:post.id,contentType:'event',quantity,selectedPriceId:commerce.lowestPrice.id,idempotencyKey:randomUUID()};
    const options={method:'POST',headers:customer.authorized,body:JSON.stringify(body)};
    const checkout=await json(api+'/payments/create',options);
    assert.equal(checkout.purchase.totalAmount,500*quantity);assert.equal(checkout.paymentSheet.mode,'test');
    const replay=await json(api+'/payments/create',options);assert.equal(replay.purchase.id,checkout.purchase.id);
    assert.match(checkout.paymentSheet.customerId,/^cus_/);
    assert.match(checkout.paymentSheet.customerSessionClientSecret,/^cuss_/);
    const pi=checkout.paymentSheet.paymentIntentClientSecret.split('_secret_')[0];
    const pending=await stripe('/payment_intents/'+pi);
    assert.equal(pending.payment_method,null);assert.equal(pending.transfer_data,null);assert.equal(pending.on_behalf_of,null);
    assert.equal(pending.amount,500*quantity);assert.equal(pending.livemode,false);
    assert.equal((await rows('app_entitlements?purchase_id=eq.'+checkout.purchase.id)).length,0);
    if(quantity===1){
      firstCustomerId=checkout.paymentSheet.customerId;
      // Synthetic sandbox buyer explicitly consents. Never migrate live consent.
      savedCard=await stripe('/payment_methods',{method:'POST',params:{type:'card','card[token]':'tok_visa',allow_redisplay:'always'}});
    }
    const paid=await stripe('/payment_intents/'+pi+'/confirm',{method:'POST',params:{payment_method:quantity===2?'pm_card_bypassPending':savedCard.id,...(quantity===1?{setup_future_usage:'on_session'}:{}),return_url:'https://captro.app/payments/return'}});
    assert.equal(paid.status,'succeeded');
    // Read DB directly: GET purchase cannot conceal a broken webhook by reconciling it.
    const order=await waitFor('signed webhook issues fresh buyer ticket',async()=>{
      const data=await rows('app_purchases?id=eq.'+checkout.purchase.id);
      return data[0]?.status==='confirmed'?data[0]:null;
    });
    assert.equal(order.settlement_model,'deferred');assert.equal(order.provider_transfer_id,null);assert.equal(order.connected_account_id,null);
    const entitlements=await rows('app_entitlements?purchase_id=eq.'+order.id);assert.equal(entitlements.length,1);assert.equal(entitlements[0].status,'active');
    const pass=await json(api+'/commerce/entitlements/'+entitlements[0].id+'/pass',{headers:customer.authorized});
    assert.ok(pass.pass.token.startsWith('captro:'));assert.ok(pass.pass.code);
    const check={method:'POST',headers:seller.authorized,body:JSON.stringify({token:pass.pass.token})};
    await json(api+'/commerce/passes/validate',{...check,headers:customer.authorized},409);
    const valid=await json(api+'/commerce/passes/validate',check);assert.equal(valid.status,'valid');assert.equal(valid.quantity,quantity);
    if(quantity===2){
      assert.equal((await json(api+'/commerce/passes/consume',check)).status,'checked_in');
      const used=await json(api+'/commerce/passes/validate',check,409);assert.equal(used.code,'CAPTRO_PASS_ALREADY_USED');
    }
    const earnings=await rows('app_creator_earnings?purchase_id=eq.'+order.id);assert.equal(earnings.length,1);assert.equal(earnings[0].status,'pending');assert.equal(earnings[0].provider_transfer_id,null);
    const ledger=await rows('app_marketplace_ledger?order_id=eq.'+order.id);assert.equal(ledger.filter(x=>x.account==='pending').length,1);
    const transfers=await stripe('/transfers?transfer_group='+encodeURIComponent(paid.transfer_group));assert.equal(transfers.data.length,0);
    const reconciled=await json(api+'/payments/purchases/'+order.id,{headers:customer.authorized});
    assert.equal(reconciled.purchase.status,'confirmed');assert.equal((await rows('app_entitlements?purchase_id=eq.'+order.id)).length,1);
    console.log(JSON.stringify({event:'buyer_payment_confirmed',paymentIntentId:pi,orderId:order.id,amount:order.total_amount,quantity,ticketIssued:true,noTransfer:true}));
    receiptBuyers.push(customer);
    receipts.push({paymentIntentId:pi,orderId:order.id,amount:order.total_amount,quantity,ticketIssued:true,qrIssued:true,sellerPending:true,transferCreated:false});
  }
  // Second purchase by the SAME buyer, using Stripe's saved method, not a local PM reference.
  const secondPost=await json(api+'/posts',{method:'POST',headers:seller.authorized,body:JSON.stringify({client_request_id:randomUUID(),post_type:'event',title:'Second Sandbox Ticket',content:'Saved-card integration fixture',visibility:'public',commerce:{enabled:true,contentType:'event',paymentModel:'paid',commerceClass:'outside_app',title:'Second Sandbox Ticket',startsAt:new Date(Date.now()+86400000).toISOString(),endsAt:new Date(Date.now()+90000000).toISOString(),capacity:10,prices:[{label:'General',unitAmount:500,capacity:10}]}})});
  const secondAccess=(await json(api+'/commerce/posts/'+secondPost.id,{headers:buyer.authorized})).commerce;
  const second=await json(api+'/payments/create',{method:'POST',headers:buyer.authorized,body:JSON.stringify({contentId:secondPost.id,contentType:'event',quantity:1,selectedPriceId:secondAccess.lowestPrice.id,idempotencyKey:randomUUID()})});
  assert.equal(second.paymentSheet.customerId,firstCustomerId);
  assert.match(second.paymentSheet.customerSessionClientSecret,/^cuss_/);
  const methods=await stripe('/payment_methods?customer='+firstCustomerId+'&type=card');
  const saved=methods.data.find(x=>x.id===savedCard.id);
  assert.equal(saved?.allow_redisplay,'always');assert.equal(saved.customer,firstCustomerId);
  const secondPI=second.paymentSheet.paymentIntentClientSecret.split('_secret_')[0];
  const beforePay=await stripe('/payment_intents/'+secondPI);
  assert.equal(beforePay.customer,firstCustomerId);assert.equal(beforePay.payment_method,null);assert.equal(beforePay.status,'requires_payment_method');
  const paidSecond=await stripe('/payment_intents/'+secondPI+'/confirm',{method:'POST',params:{payment_method:saved.id,return_url:'https://captro.app/payments/return'}});
  assert.equal(paidSecond.status,'succeeded');
  await waitFor('second saved-card ticket',async()=>(await rows('app_purchases?id=eq.'+second.purchase.id))[0]?.status==='confirmed');
  assert.equal((await rows('app_stripe_customers?user_id=eq.'+buyer.authUser.id)).length,1);
  console.log(JSON.stringify({event:'saved_card_server_acceptance',customerId:firstCustomerId,firstPaymentIntentId:receipts[0].paymentIntentId,secondPaymentIntentId:secondPI,paymentMethodId:saved.id,allowRedisplay:saved.allow_redisplay,customerReused:true,noAutoConfirmation:true,physicalDevice:false}));
  const soldOut=await createLocalUser(local,admin,api,'soldout');
  const full=await json(api+'/payments/create',{method:'POST',headers:soldOut.authorized,body:JSON.stringify({contentId:post.id,contentType:'event',quantity:20,selectedPriceId:commerce.lowestPrice.id,idempotencyKey:randomUUID()})},409);
  assert.match(full.code,/CAPACITY|SOLD_OUT/);
  assert.equal((await rows('app_connected_accounts?user_id=eq.'+seller.authUser.id)).length,0);
  assert.equal((await rows('app_connected_accounts?user_id=eq.'+buyer.authUser.id)).length,0);
  // A stale customer from an old account must not strand checkout.
  const stale=await createLocalUser(local,admin,api,'stale');
  await json(local.API_URL+'/rest/v1/app_stripe_customers',{method:'POST',headers:admin,body:JSON.stringify({user_id:stale.authUser.id,app_user_id:stale.appUser.id,stripe_mode:'test',provider_customer_id:'cus_captroDeletedFixture'})},201);
  for(const [label,method] of [['declined','pm_card_chargeDeclined'],['3ds','pm_card_threeDSecure2Required'],['cancel',null]]) {
    const who=label==='declined'?stale:await createLocalUser(local,admin,api,label);
    const attempt=await json(api+'/payments/create',{method:'POST',headers:who.authorized,body:JSON.stringify({contentId:post.id,contentType:'event',quantity:1,selectedPriceId:commerce.lowestPrice.id,idempotencyKey:randomUUID()})});
    const pi=attempt.paymentSheet.paymentIntentClientSecret.split('_secret_')[0];
    if(method) {
      const response=await fetch('https://api.stripe.com/v1/payment_intents/'+pi+'/confirm',{method:'POST',headers:{Authorization:'Bearer '+process.env.STRIPE_SECRET_KEY,'Content-Type':'application/x-www-form-urlencoded'},body:new URLSearchParams({payment_method:method,return_url:'https://captro.app/payments/return'})});
      const data=await response.json();
      if(label==='declined'){assert.equal(response.status,402);assert.equal(data.error.code,'card_declined');}
      else {assert.equal(data.status,'requires_action');assert.ok(data.next_action);}
    }
    assert.equal((await rows('app_entitlements?purchase_id=eq.'+attempt.purchase.id)).length,0);
    const canceled=await stripe('/payment_intents/'+pi+'/cancel',{method:'POST'});assert.equal(canceled.status,'canceled');
    await waitFor('cancel releases hold',async()=>(await rows('app_purchases?id=eq.'+attempt.purchase.id))[0]?.status==='expired');
  }
  const replacement=(await rows('app_stripe_customers?user_id=eq.'+stale.authUser.id))[0];assert.notEqual(replacement.provider_customer_id,'cus_captroDeletedFixture');
  const refund=await stripe('/refunds',{method:'POST',params:{payment_intent:receipts[0].paymentIntentId}});assert.equal(refund.status,'succeeded');
  await waitFor('refund revokes ticket',async()=>(await rows('app_entitlements?purchase_id=eq.'+receipts[0].orderId))[0]?.status==='refunded');
  assert.equal((await rows('app_creator_earnings?purchase_id=eq.'+receipts[0].orderId))[0].status,'refunded');
  const beforeSetup=await json(api+'/commerce/earnings',{headers:seller.authorized});
  assert.ok(beforeSetup.balance.pending>0);assert.equal(beforeSetup.balance.available,0);
  if(process.env.CAPTRO_RELEASE_CHECKS==='true') {
    const order=receipts[1]; const buyerTwo=receiptBuyers[1];
    const reviewer=await createLocalUser(local,admin,api,'reviewer');
    await json(local.API_URL+'/rest/v1/app_users?id=eq.'+reviewer.appUser.id,{method:'PATCH',headers:admin,body:JSON.stringify({metadata:{admin_role:'admin'}})},204);
    await json(api+'/admin/finance/pools',{},401);
    await json(api+'/admin/finance/pools',{headers:buyer.authorized},403);
    await json(api+'/admin/finance/pools',{headers:seller.authorized},403);
    const poolBefore=await json(api+'/admin/finance/pools',{headers:reviewer.authorized});
    assert.equal(poolBefore.mode,'test');
    assert.ok(poolBefore.pools.some(p=>p.category==='event'&&p.pending>0));
    const poolRecords=await json(api+'/admin/finance/records?category=event&currency=USD',{headers:reviewer.authorized});
    assert.ok(poolRecords.items.some(p=>p.object_id===commerce.id&&p.seller_id===seller.authUser.id));
    const review={method:'POST',headers:reviewer.authorized,body:JSON.stringify({note:'Sandbox service completion and clearing reviewed',releaseAfter:new Date().toISOString()})};
    await json(api+'/admin/commerce/purchases/'+order.orderId+'/release',{...review,headers:buyerTwo.authorized},403);
    const incomplete=await json(api+'/admin/commerce/purchases/'+order.orderId+'/release',review,409);assert.equal(incomplete.code,'CAPTRO_FULFILLMENT_NOT_COMPLETED');
    await json(api+'/commerce/purchases/'+order.orderId+'/complete',{method:'POST',headers:buyer.authorized,body:'{}'},404);
    await json(api+'/commerce/purchases/'+order.orderId+'/complete',{method:'POST',headers:buyerTwo.authorized,body:'{}'});
    await json(api+'/admin/commerce/purchases/'+order.orderId+'/release',review,409); // Buyer acknowledgement cannot override a future event end.
    // Advance only the disposable fixture's service clock; never modify a live event.
    await json(local.API_URL+'/rest/v1/app_purchasables?id=eq.'+commerce.id,{method:'PATCH',headers:admin,body:JSON.stringify({starts_at:new Date(Date.now()-7200000).toISOString(),ends_at:new Date(Date.now()-60000).toISOString()})},204);
    const noAccount=await json(api+'/admin/commerce/purchases/'+order.orderId+'/release',review,409);assert.equal(noAccount.code,'CAPTRO_PAYOUTS_NOT_READY');
    const ready=await createReadyTestConnectedAccount(seller);
    await json(local.API_URL+'/rest/v1/app_connected_accounts',{method:'POST',headers:admin,body:JSON.stringify({user_id:seller.authUser.id,app_user_id:seller.appUser.id,provider_account_id:ready.account.id,stripe_mode:'test',account_type:'custom'})},201);
    const released=await json(api+'/admin/commerce/purchases/'+order.orderId+'/release',review);assert.equal(released.status,'transferred');
    const replay=await json(api+'/admin/commerce/purchases/'+order.orderId+'/release',review);assert.equal(replay.transferId,released.transferId);
    const earning=(await rows('app_creator_earnings?purchase_id=eq.'+order.orderId))[0];
    assert.equal(earning.status,'transferred');assert.ok(earning.creator_amount<order.amount);
    const balance=await waitFor('released funds in actual Stripe payout balance',async()=>{
      const result=await json(api+'/commerce/earnings',{headers:seller.authorized});
      return result.balance.instantAvailable>=earning.creator_amount?result:null;
    });
    assert.equal(balance.balance.available,earning.creator_amount);
    const quote=await json(api+'/creator/payouts/quote',{method:'POST',headers:seller.authorized,body:JSON.stringify({requestId:randomUUID(),amount:earning.creator_amount})});
    const payoutOptions={method:'POST',headers:seller.authorized,body:JSON.stringify({quoteId:quote.id})};
    const paid=await json(api+'/creator/payouts',payoutOptions);
    const repeated=await json(api+'/creator/payouts',payoutOptions);assert.equal(paid.payout.id,repeated.payout.id);
    const settled=await waitFor('signed payout paid webhook',async()=>{
      const data=await rows('app_payouts?id=eq.'+paid.payout.id);
      return data[0]?.status==='paid'?data[0]:null;
    });
    const final=await json(api+'/commerce/earnings',{headers:seller.authorized});
    assert.equal(final.balance.paidOut,earning.creator_amount);assert.equal(final.balance.available,0);
    const finance=await json(api+'/admin/finance/orders/'+order.orderId,{headers:reviewer.authorized});
    assert.equal(finance.order.paid_out,earning.creator_amount);
    assert.equal(finance.order.available,0);
    assert.equal(finance.order.pending,0);
    assert.equal(finance.order.category,'event');
    assert.ok(finance.entries.some(e=>e.stripe_object_id===settled.provider_payout_id&&e.account==='paid_out'));
    await json(api+'/admin/finance/orders/'+order.orderId,{headers:buyer.authorized},403);
    const poolsAfter=await json(api+'/admin/finance/pools',{headers:reviewer.authorized});
    assert.equal(poolsAfter.pools.find(p=>p.category==='event'&&p.currency==='USD').paid_out,earning.creator_amount);
    console.log(JSON.stringify({event:'finance_pool_acceptance',adminOnly:true,category:'event',orderId:order.orderId,paidOut:earning.creator_amount,ledgerDerived:true}));
    console.log(JSON.stringify({event:'deferred_release_and_payout_acceptance',transferId:released.transferId,payoutId:settled.provider_payout_id,amount:earning.creator_amount,reviewRequired:true,connectKYC:true,separateIdentitySDKTest:false,duplicateTransferPrevented:true,duplicatePayoutPrevented:true}));
  }
  console.log(JSON.stringify({event:'deferred_buyer_acceptance',mode:'test',realStripe:true,signedWebhook:true,newBuyerNoSavedCard:true,sellerWithoutConnect:true,receipts,nativePaymentSheetDeviceTest:false}));
}

async function main() {
  assert.equal(process.env.GITHUB_ACTIONS, 'true');
  assert.equal(process.env.STRIPE_MODE, 'test');
  assert.ok(/^acct_[A-Za-z0-9]+$/.test(process.env.STRIPE_EXPECTED_ACCOUNT_ID || ''), 'The expected sandbox account ID is required');
  assert.ok(/^(sk|rk)_test_/.test(process.env.STRIPE_SECRET_KEY || ''), 'A sandbox secret key is required');
  assert.ok(/^pk_test_/.test(process.env.STRIPE_PUBLISHABLE_KEY || ''), 'A sandbox publishable key is required');
  const platformAccount = await stripe('/account');
  assert.equal(platformAccount.id, process.env.STRIPE_EXPECTED_ACCOUNT_ID, 'Stripe credentials target the wrong platform account');
  console.log(JSON.stringify({
    event: 'stripe_platform_verified',
    accountId: platformAccount.id,
    displayName: String(platformAccount.settings?.dashboard?.display_name
      || platformAccount.business_profile?.name || '').slice(0, 120) || null,
    mode: 'test',
  }));
  await probePlatformPaymentIntent();
  assert.equal(process.platform, 'linux');
  const local = JSON.parse(await readFile(join(process.env.RUNNER_TEMP, 'supabase-status.json'), 'utf8'));
  assert.ok(['127.0.0.1', 'localhost'].includes(new URL(local.API_URL).hostname));
  const api = 'http://127.0.0.1:8788/api';
  const listener = start('stripe', ['listen', '--forward-to', `${api}/stripe/webhook`, '--forward-connect-to', `${api}/stripe/connect-webhook`], {
    env: { ...process.env, STRIPE_API_KEY: process.env.STRIPE_SECRET_KEY },
  });
  let signingSecret;
  for (let i = 0; i < 45; i++) {
    signingSecret = listener.output.match(/whsec_[a-zA-Z0-9]+/)?.[0];
    if (signingSecret) break;
    assert.ok(listener.exitCode === null && !listener.startError, 'Stripe webhook listener failed to start');
    await sleep(1000);
  }
  assert.ok(signingSecret, 'Stripe must supply the real forwarding signature secret');
  const directory = join(process.env.RUNNER_TEMP, 'captro-worker');
  await mkdir(directory);
  const config = {
    name: 'captro-payments-ephemeral', main: resolve('src/index.ts'), compatibility_date: '2024-12-01',
    compatibility_flags: ['nodejs_compat'],
    d1_databases: [{ binding: 'DB', database_name: 'captro-payments-ephemeral', database_id: '00000000-0000-0000-0000-000000000001' }],
    kv_namespaces: [{ binding: 'KV', id: '00000000000000000000000000000001' }],
    vars: { ENVIRONMENT: 'test', STRIPE_MODE: 'test', DATABASE_PRIMARY: 'supabase_postgres', SUPABASE_URL: local.API_URL,
      FRONTEND_URL: 'https://captro.app', CAPTRO_SERVICE_FEE_BPS: process.env.CAPTRO_BUYER_ONLY === 'true' ? '0' : '500', CAPTRO_SERVICE_FEE_FIXED_CENTS: process.env.CAPTRO_BUYER_ONLY === 'true' ? '0' : '50',
      CAPTRO_PAYOUT_FEE_POLICY: 'platform_absorbs' },
  };
  await writeFile(join(directory, 'wrangler.json'), JSON.stringify(config));
  const secrets = {
    SUPABASE_ANON_KEY: local.ANON_KEY, SUPABASE_SERVICE_ROLE_KEY: local.SERVICE_ROLE_KEY,
    STRIPE_SECRET_KEY: process.env.STRIPE_SECRET_KEY, STRIPE_PUBLISHABLE_KEY: process.env.STRIPE_PUBLISHABLE_KEY,
    STRIPE_WEBHOOK_SECRET: signingSecret, STRIPE_CONNECT_WEBHOOK_SECRET: signingSecret,
    CAPTRO_TICKET_SIGNING_SECRET: randomBytes(32).toString('hex'), JWT_SECRET: randomBytes(32).toString('hex'),
  };
  await writeFile(join(directory, '.dev.vars'), Object.entries(secrets).map(([key, value]) => `${key}=${JSON.stringify(value)}`).join('\n'), { mode: 0o600 });
  const worker = start(process.execPath, [resolve('node_modules/wrangler/bin/wrangler.js'), 'dev', '--config', join(directory, 'wrangler.json'), '--local', '--ip', '127.0.0.1', '--port', '8788'], {
    env: { ...process.env, WRANGLER_SEND_METRICS: 'false', CI: 'true' },
  });
  let healthy = false;
  for (let i = 0; i < 60; i++) {
    healthy = await fetch('http://127.0.0.1:8788/', { signal: AbortSignal.timeout(1000) }).then(r => r.ok).catch(() => false);
    if (healthy) break;
    assert.ok(worker.exitCode === null && !worker.startError, 'Isolated Worker failed to start');
    await sleep(1000);
  }
  assert.ok(healthy, 'Isolated Worker must start');
  const admin = { apikey: local.SERVICE_ROLE_KEY, Authorization: `Bearer ${local.SERVICE_ROLE_KEY}`, 'Content-Type': 'application/json' };

  if (process.env.CAPTRO_BUYER_ONLY === 'true') return runBuyerOnly(local, admin, api);

  // Verify Captro's native, Captro-managed payout setup without opening a hosted
  // Stripe Express or Account Link flow.
  const onboardingUser = await createLocalUser(local, admin, api, 'onboarding');
  await json(`${api}/commerce/payout-account`, {}, 401);
  const capabilities = await json(`${api}/commerce/stripe-capabilities`, { headers: onboardingUser.authorized });
  assert.equal(capabilities.liveMode, false);
  assert.equal(capabilities.connectAvailable, true);
  await json(`${api}/stripe/webhook`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: '{}' }, 400);
  const before = await json(`${api}/commerce/payout-account`, { headers: onboardingUser.authorized });
  assert.equal(before.account.ready, false);
  // Captro owns the embedded Account Onboarding presentation. Stripe collects
  // the payout card and any required identity details without an Express login
  // or a hosted Account Link. Device UI covers the actual card entry.
  const nativeSetup = await json(`${api}/commerce/payout-account/session`, {
    method: 'POST', headers: onboardingUser.authorized, body: '{}',
  });
  assert.equal(nativeSetup.mode, 'test');
  assert.ok(nativeSetup.publishableKey.startsWith('pk_test_'));
  assert.ok(nativeSetup.accountSessionClientSecret.length > 20);
  assert.equal(nativeSetup.account.ready, false);
  const deprecatedLink = await json(`${api}/commerce/payout-account/onboarding-link`, {
    method: 'POST', headers: onboardingUser.authorized, body: '{}',
  }, 410);
  assert.equal(deprecatedLink.code, 'CAPTRO_PAYOUT_APP_UPDATE_REQUIRED');
  const deprecatedManage = await json(`${api}/commerce/payout-account/manage-link`, {
    method: 'POST', headers: onboardingUser.authorized, body: '{}',
  }, 410);
  assert.equal(deprecatedManage.code, 'CAPTRO_PAYOUT_APP_UPDATE_REQUIRED');
  const onboardingRows = await json(`${local.API_URL}/rest/v1/app_connected_accounts?user_id=eq.${onboardingUser.authUser.id}`, { headers: admin });
  assert.equal(onboardingRows.length, 1);
  assert.equal(onboardingRows[0].stripe_mode, 'test');
  const onboardingAccount = await stripe(`/accounts/${onboardingRows[0].provider_account_id}`);
  cleanupAccounts.add(onboardingAccount.id);
  const onboardingAccountV2 = await stripeV2Get(`/core/accounts/${onboardingAccount.id}`, [
    'configuration.recipient', 'requirements', 'defaults', 'identity',
  ]);
  assert.equal(onboardingRows[0].account_type, 'custom');
  assert.equal(onboardingAccountV2.dashboard, 'none');
  assert.equal(onboardingAccount.controller?.requirement_collection, 'application');
  assert.equal(onboardingRows[0].charges_enabled, onboardingAccount.charges_enabled);
  assert.equal(onboardingRows[0].payouts_enabled, onboardingAccount.payouts_enabled);
  assert.equal(onboardingRows[0].details_submitted, onboardingAccount.details_submitted);

  // Prove the exact one-entry-card primitive used by the native app: the
  // device sends the debit details straight to Stripe with Captro's
  // publishable key, then Captro receives only the opaque tok_ identifier.
  // This is deliberately not a Stripe fixture token, so the test catches a
  // missing Raw Card Data API approval instead of masking it.
  const debitToken = await stripePublishable('/tokens', {
    params: {
      'card[number]': '4000056655665556',
      'card[exp_month]': 12,
      'card[exp_year]': 2034,
      'card[cvc]': '123',
      'card[name]': 'Captro Sandbox Debit',
      'card[address_line1]': 'address_full_match',
      'card[address_city]': 'Schenectady',
      'card[address_state]': 'NY',
      'card[address_zip]': '12345',
      'card[address_country]': 'US',
      'card[currency]': 'usd',
    },
  });
  assert.ok(debitToken.id?.startsWith('tok_'));
  assert.equal(debitToken.livemode, false);
  assert.equal(debitToken.type, 'card');
  assert.equal(debitToken.used, false);
  assert.equal(debitToken.card?.funding, 'debit');
  assert.equal(debitToken.card?.last4, '5556');
  assert.equal(debitToken.card?.currency, 'usd');
  const attachedDebit = await stripe(`/accounts/${onboardingAccount.id}/external_accounts`, {
    method: 'POST',
    params: {
      external_account: debitToken.id,
      default_for_currency: true,
      'metadata[captro_probe]': 'publishable_raw_debit_token',
      'metadata[captro_test_run_id]': process.env.GITHUB_RUN_ID,
    },
  });
  assert.ok(attachedDebit.id?.startsWith('card_'));
  // Stripe's external-account card response may omit livemode. The request
  // already used a verified test key and a test-mode connected account.
  assert.notEqual(attachedDebit.livemode, true);
  assert.equal(attachedDebit.funding, 'debit');
  assert.equal(attachedDebit.currency, 'usd');
  assert.equal(attachedDebit.last4, '5556');
  assert.equal(attachedDebit.default_for_currency, true);
  assert.ok(attachedDebit.available_payout_methods?.includes('instant'));
  cleanupExternalAccounts.set(onboardingAccount.id, attachedDebit.id);

  const providerOnboardingSession = await stripe('/account_sessions', {
    method: 'POST',
    stripeVersion: '2024-10-28.acacia',
    params: {
      account: onboardingAccount.id,
      'components[account_onboarding][enabled]': true,
      'components[account_onboarding][features][external_account_collection]': true,
      'components[account_onboarding][features][disable_stripe_user_authentication]': true,
    },
  });
  assert.equal(providerOnboardingSession.object, 'account_session');
  assert.equal(providerOnboardingSession.components?.account_onboarding?.features?.external_account_collection, true);
  assert.equal(providerOnboardingSession.components?.account_onboarding?.features?.disable_stripe_user_authentication, true);

  // A disposable Captro-managed recipient lets CI exercise money movement.
  const creator = await createLocalUser(local, admin, api, 'creator');
  const buyer = await createLocalUser(local, admin, api, 'buyer');
  const readyStripe = await createReadyTestConnectedAccount(creator);
  const connectedRows = await json(`${local.API_URL}/rest/v1/app_connected_accounts?on_conflict=provider_account_id`, {
    method: 'POST', headers: { ...admin, Prefer: 'resolution=merge-duplicates,return=representation' },
    body: JSON.stringify({ user_id: creator.authUser.id, app_user_id: creator.appUser.id,
      provider_account_id: readyStripe.account.id, stripe_mode: 'test', account_type: 'custom' }),
  }, [200, 201]);
  assert.equal(connectedRows.length, 1);
  const payoutAccount = await json(`${api}/commerce/payout-account`, { headers: creator.authorized });
  assert.equal(payoutAccount.account.ready, true);
  assert.equal(payoutAccount.account.payoutCard?.instantPayoutEligible, true);

  const startsAt = new Date(Date.now() + 7 * 86400_000).toISOString();
  const endsAt = new Date(Date.now() + 7 * 86400_000 + 3 * 3600_000).toISOString();
  const post = await json(`${api}/posts`, {
    method: 'POST', headers: creator.authorized,
    body: JSON.stringify({
      client_request_id: randomUUID(), post_type: 'event', title: 'Captro Sandbox Event',
      content: 'Disposable real Stripe test-mode purchase and payout.', visibility: 'public',
      commerce: { enabled: true, contentType: 'event', paymentModel: 'paid', commerceClass: 'outside_app',
        title: 'Captro Sandbox Event', description: 'Sandbox event', locationName: 'Captro Test Venue',
        city: 'New York', startsAt, endsAt, capacity: 2, passRequired: true,
        prices: [{ label: 'General Admission', unitAmount: 2000, capacity: 2 }] },
    }),
  });
  assert.ok(post.id, 'Captro must create the paid event post');
  const commerce = await json(`${api}/commerce/posts/${encodeURIComponent(post.id)}`, { headers: creator.authorized });
  assert.equal(commerce.commerce.paymentModel, 'paid');
  assert.equal(commerce.commerce.lowestPrice.unitAmount, 2000);
  assert.equal(commerce.commerce.lowestPrice.serviceFeeAmount, 150);
  assert.equal(commerce.commerce.lowestPrice.buyerTotal, 2150);
  const purchasableRows = await json(`${local.API_URL}/rest/v1/app_purchasables?id=eq.${commerce.commerce.id}&select=*`, { headers: admin });
  const priceRows = await json(`${local.API_URL}/rest/v1/app_prices?purchasable_id=eq.${commerce.commerce.id}&select=*`, { headers: admin });
  assert.ok(purchasableRows[0]?.stripe_product_id?.startsWith('prod_'));
  assert.ok(priceRows[0]?.stripe_price_id?.startsWith('price_'));
  assert.equal(purchasableRows[0]?.stripe_product_mode, 'test');
  assert.equal(priceRows[0]?.stripe_price_mode, 'test');
  cleanupProducts.add(purchasableRows[0].stripe_product_id);
  cleanupPrices.add(priceRows[0].stripe_price_id);
  console.log(JSON.stringify({ event: 'stripe_catalog_fixture_created',
    productId: purchasableRows[0].stripe_product_id, priceId: priceRows[0].stripe_price_id,
    productName: 'Captro Sandbox Event', cleanup: 'archive' }));

  const paymentRequestId = randomUUID();
  const paymentBody = { contentId: post.id, contentType: 'event', quantity: 1,
    selectedPriceId: commerce.commerce.lowestPrice.id, idempotencyKey: paymentRequestId };
  let checkout;
  try {
    checkout = await json(`${api}/payments/create`, {
      method: 'POST', headers: buyer.authorized, body: JSON.stringify(paymentBody),
    });
  } catch (error) {
    const diagnostic = worker.output.split(/\r?\n/)
      .filter(line => line.includes('commerce_purchase_begin_failed'))
      .slice(-1)[0];
    throw new Error(`${error.message}${diagnostic ? `; Worker diagnostic: ${diagnostic}` : ''}`);
  }
  assert.equal(checkout.purchase.itemAmount, 2000);
  assert.equal(checkout.purchase.creatorAmount, 2000);
  assert.equal(checkout.purchase.serviceFeeAmount, 150);
  assert.equal(checkout.purchase.totalAmount, 2150);
  assert.equal(checkout.paymentSheet.mode, 'test');
  assert.ok(checkout.paymentSheet.paymentIntentClientSecret?.startsWith('pi_'));
  const replay = await json(`${api}/payments/create`, {
    method: 'POST', headers: buyer.authorized, body: JSON.stringify(paymentBody),
  });
  assert.equal(replay.purchase.id, checkout.purchase.id, 'Payment request IDs must be idempotent');
  assert.equal(replay.paymentSheet.paymentIntentClientSecret, checkout.paymentSheet.paymentIntentClientSecret);
  const paymentIntentId = checkout.paymentSheet.paymentIntentClientSecret.split('_secret_')[0];
  const confirmedIntent = await stripe(`/payment_intents/${paymentIntentId}/confirm`, {
    method: 'POST', params: { payment_method: 'pm_card_bypassPending', return_url: 'https://captro.app/payments/return' },
  });
  assert.equal(confirmedIntent.status, 'succeeded');

  let purchase;
  try {
    purchase = await waitFor('signed payment webhook confirmation', async () => {
      const rows = await json(`${local.API_URL}/rest/v1/app_purchases?id=eq.${checkout.purchase.id}&select=*`, { headers: admin });
      return rows[0]?.status === 'confirmed' ? rows[0] : null;
    });
  } catch {
    const purchaseRows = await json(`${local.API_URL}/rest/v1/app_purchases?id=eq.${checkout.purchase.id}&select=status,provider_payment_id,stripe_destination_account_id,creator_amount,total_amount,currency`, { headers: admin });
    const webhookRows = await json(`${local.API_URL}/rest/v1/app_payment_webhook_events?select=event_type,status,error_code,provider_event_id&order=created_at.desc&limit=100`, { headers: admin });
    const providerEvents = await stripe('/events?type=payment_intent.succeeded&limit=20');
    const providerEvent = providerEvents.data?.find(event => event.data?.object?.id === paymentIntentId);
    const currentIntent = await stripe(`/payment_intents/${paymentIntentId}?expand[]=latest_charge.balance_transaction`);
    const chargeId = typeof currentIntent.latest_charge === 'string'
      ? currentIntent.latest_charge : currentIntent.latest_charge?.id;
    const currentCharge = chargeId ? await stripe(`/charges/${chargeId}?expand[]=balance_transaction`) : null;
    const transferGroup = currentIntent.transfer_group;
    const groupedTransfers = transferGroup ? await stripe(`/transfers?transfer_group=${encodeURIComponent(transferGroup)}&limit=10`) : null;
    throw new Error(`Payment confirmation evidence: ${JSON.stringify({
      purchase: purchaseRows[0] || null,
      providerEvent: providerEvent ? { id: providerEvent.id, type: providerEvent.type, pendingWebhooks: providerEvent.pending_webhooks } : null,
      intent: { id: currentIntent.id, status: currentIntent.status, transferGroup: transferGroup || null,
        latestChargeId: chargeId || null },
      charge: currentCharge ? { id: currentCharge.id, status: currentCharge.status,
        balanceTransactionId: typeof currentCharge.balance_transaction === 'string'
          ? currentCharge.balance_transaction : currentCharge.balance_transaction?.id || null,
        transferId: typeof currentCharge.transfer === 'string' ? currentCharge.transfer : currentCharge.transfer?.id || null } : null,
      groupedTransfers: (groupedTransfers?.data || []).map(transfer => ({ id: transfer.id,
        destination: typeof transfer.destination === 'string' ? transfer.destination : transfer.destination?.id || null,
        sourceTransaction: typeof transfer.source_transaction === 'string'
          ? transfer.source_transaction : transfer.source_transaction?.id || null,
        amount: transfer.amount, currency: transfer.currency })),
      webhookAudit: webhookRows.filter(row => row.event_type?.startsWith('payment_intent.')).slice(0, 10),
    })}`);
  }
  assert.equal(purchase.provider_payment_id, paymentIntentId);
  assert.equal(purchase.creator_amount, 2000);
  const payments = await json(`${local.API_URL}/rest/v1/app_payments?purchase_id=eq.${purchase.id}&select=*`, { headers: admin });
  const entitlements = await json(`${local.API_URL}/rest/v1/app_entitlements?purchase_id=eq.${purchase.id}&select=*`, { headers: admin });
  const earningsRows = await json(`${local.API_URL}/rest/v1/app_creator_earnings?purchase_id=eq.${purchase.id}&select=*`, { headers: admin });
  assert.equal(payments.filter(row => row.status === 'confirmed').length, 1);
  assert.equal(entitlements.length, 1);
  assert.equal(entitlements[0].kind, 'ticket');
  assert.equal(entitlements[0].status, 'active');
  const tickets = await json(`${local.API_URL}/rest/v1/app_commerce_tickets?entitlement_id=eq.${entitlements[0].id}&select=*`, { headers: admin });
  assert.equal(tickets.length, 1);
  assert.equal(tickets[0].status, 'active');
  assert.equal(earningsRows.length, 1);
  assert.equal(earningsRows[0].creator_amount, 2000);
  assert.ok(['pending', 'available'].includes(earningsRows[0].status));
  const paymentEvents = await waitFor('payment webhook audit record', async () => {
    const rows = await json(`${local.API_URL}/rest/v1/app_payment_webhook_events?event_type=eq.payment_intent.succeeded&status=eq.processed&select=*`, { headers: admin });
    return rows.length ? rows : null;
  }, 30, 1000);
  assert.ok(paymentEvents.length >= 1, 'The signed Stripe event must be recorded as processed');

  const earnings = await waitFor('Stripe instant balance reconciliation', async () => {
    const result = await json(`${api}/commerce/earnings`, { headers: creator.authorized });
    return result.balance.status === 'available' && result.balance.instantAvailable >= 2000 ? result : null;
  }, 30, 1000);
  assert.ok(earnings.recent.some(row => row.purchaseId === purchase.id && row.creatorAmount === 2000));
  const payoutQuote = await json(`${api}/creator/payouts/quote`, {
    method: 'POST', headers: creator.authorized,
    body: JSON.stringify({ requestId: randomUUID(), amount: 2000 }),
  });
  assert.equal(payoutQuote.amount, 2000);
  assert.equal(payoutQuote.netAmount, 2000);
  const payout = await json(`${api}/creator/payouts`, {
    method: 'POST', headers: creator.authorized, body: JSON.stringify({ quoteId: payoutQuote.id }),
  });
  assert.equal(payout.payout.amount, 2000);
  assert.ok(['pending', 'in_transit', 'paid'].includes(payout.payout.status));
  const paidPayout = await waitFor('signed payout webhook confirmation', async () => {
    const result = await json(`${api}/commerce/payouts`, { headers: creator.authorized });
    return result.payouts.find(row => row.amount === 2000 && row.status === 'paid') || null;
  }, 60, 1000);
  assert.equal(paidPayout.card?.last4, readyStripe.debit.last4);
  const payoutEvents = await waitFor('payout webhook audit record', async () => {
    const rows = await json(`${local.API_URL}/rest/v1/app_payment_webhook_events?event_type=eq.payout.paid&provider_account_id=eq.${readyStripe.account.id}&status=eq.processed&select=*`, { headers: admin });
    return rows.length ? rows : null;
  }, 30, 1000);
  assert.ok(payoutEvents.length >= 1);

  console.log(JSON.stringify({ realWorker: true, realSupabaseAuth: true, unsignedWebhookRejected: true,
    stripeConnectAccountCreated: true, nativeAccountOnboardingSessionCreated: true,
    hostedOnboardingLinkDisabled: true,
    nativePaymentIntentCreated: true, nativePaymentIntentConfirmed: true, signedPaymentWebhookProcessed: true,
    purchaseConfirmed: true, ticketIssued: true, creatorEarningRecorded: true,
    eligibleDebitCardValidated: true, instantPayoutCreated: true, signedPayoutWebhookProcessed: true,
    nativePaymentSheetValidated: false,
    note: 'Money movement used Stripe test mode. Native payment-card and payout-card UI remain device acceptance gates.' }));
}

async function cleanupStripeFixtures() {
  if (!/^(sk|rk)_test_/.test(process.env.STRIPE_SECRET_KEY || '')) return;
  for (const [accountId, externalAccountId] of cleanupExternalAccounts) {
    await fetch(`https://api.stripe.com/v1/accounts/${accountId}/external_accounts/${externalAccountId}`, {
      method: 'DELETE', headers: { Authorization: `Bearer ${process.env.STRIPE_SECRET_KEY}` },
      signal: AbortSignal.timeout(15_000), redirect: 'error',
    }).catch(() => undefined);
  }
  for (const priceId of cleanupPrices) {
    await fetch(`https://api.stripe.com/v1/prices/${priceId}`, {
      method: 'POST', headers: { Authorization: `Bearer ${process.env.STRIPE_SECRET_KEY}`, 'Content-Type': 'application/x-www-form-urlencoded' },
      body: 'active=false', signal: AbortSignal.timeout(15_000), redirect: 'error',
    }).catch(() => undefined);
  }
  for (const productId of cleanupProducts) {
    await fetch(`https://api.stripe.com/v1/products/${productId}`, {
      method: 'POST', headers: { Authorization: `Bearer ${process.env.STRIPE_SECRET_KEY}`, 'Content-Type': 'application/x-www-form-urlencoded' },
      body: 'active=false', signal: AbortSignal.timeout(15_000), redirect: 'error',
    }).catch(() => undefined);
  }
  for (const accountId of cleanupAccounts) {
    await fetch(`https://api.stripe.com/v1/accounts/${accountId}`, {
      method: 'DELETE', headers: { Authorization: `Bearer ${process.env.STRIPE_SECRET_KEY}` },
      signal: AbortSignal.timeout(15_000), redirect: 'error',
    }).catch(() => undefined);
  }
}

try { await main(); }
catch (error) {
  const source = String(error?.stack || '').match(/stripe-sandbox-runtime\.mjs:\d+:\d+/)?.[0] || 'unknown_step';
  console.error(`Stripe API integration incomplete at ${source}: ${error.message}`);
  process.exitCode = 1;
} finally {
  await cleanupStripeFixtures();
  for (const child of processes.reverse()) {
    if (!child.pid || child.exitCode !== null) continue;
    try { process.kill(-child.pid, 'SIGTERM'); } catch {}
    await Promise.race([new Promise(resolve => child.once('close', resolve)), sleep(5000)]);
    try { process.kill(-child.pid, 'SIGKILL'); } catch {}
  }
}
