import test from 'node:test';
import assert from 'node:assert/strict';
import {Hono} from 'hono';
import {RegExpRouter} from 'hono/router/reg-exp-router';

// Regression shapes from GHSA-h7mg-cq63-vhpq. Use the installed production
// router, not a mocked authorization decision or any customer's data.
test('wildcard authorization covers equivalent parameter routes and broad handlers',async()=>{
 for(const [guard,route,url] of [
  ['/api/:tenant{[^/]+}/admin/*','/api/:tenant/admin/:id','/api/fixture/admin/private'],
  ['/admin/*','/admin*','/admin/private'],
 ]) {
  const app=new Hono({router:new RegExpRouter()});let entered=false;
  app.use(guard,c=>c.text('Unauthorized',401));
  app.get(route,c=>{entered=true;return c.text('Fixture private response');});
  assert.equal((await app.request(url)).status,401);assert.equal(entered,false);
 }
});
test('encoded line terminators cannot skip a wildcard authorization boundary',async()=>{
 for(const suffix of ['%0A','%0D','%E2%80%A8','%E2%80%A9']) {
  const app=new Hono({router:new RegExpRouter()});let entered=false;
  app.use('*',c=>c.text('Unauthorized',401));
  app.notFound(c=>{entered=true;return c.text('Fixture fallback');});
  assert.equal((await app.request('/private/'+suffix)).status,401);assert.equal(entered,false);
 }
});
