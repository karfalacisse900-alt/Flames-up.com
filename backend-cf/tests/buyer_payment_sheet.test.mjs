import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';
const native = (name) => readFileSync(new URL('../../ios_native/MIRA/Sources/MIRANative/Screens/' + name + '.swift', import.meta.url), 'utf8');
const backend=readFileSync(new URL('../src/index.ts',import.meta.url),'utf8');
test('activity details have no buyer payment sheet or checkout return screen', () => {
 for (const name of ['PostDetailNativeView', 'CaptroTeaView', 'CaptroCommerceDetailViews']) {
   assert.doesNotMatch(native(name), /CaptroPaymentSheetView|CaptroCheckoutBrowser|paymentConfiguration|checkoutDestination/);
 }
});
test('shopping bag has no card chooser and existing pickups stay accessible', () => {
 const orders = native('CaptroBusinessOrders');
 assert.doesNotMatch(orders, /Choose payment method|Resume checkout|import StripePaymentSheet/);
 assert.match(orders, /CaptroPickupOrders/);
 assert.match(orders, /order.pickupToken/);
});
test('intent creation never selects a saved card or seller destination',()=>{
 const flow=backend.split('async function createCommercePaymentIntent')[1].split('async function completeCommercePurchaseFromIntent')[0];
 assert.doesNotMatch(flow,/payment_method:|confirm: true|off_session:|requireReadyConnectedAccount\(/);
});
