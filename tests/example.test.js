const test = require('node:test');
const assert = require('node:assert/strict');

test('the quick start performs one configuration request and no writes', async t => {
  const original = {fetch, argv: process.argv, key: process.env.KOPAIR_SECRET, table: console.table};
  t.after(() => {
    global.fetch = original.fetch;
    process.argv = original.argv;
    console.table = original.table;
    if (original.key === undefined) delete process.env.KOPAIR_SECRET;
    else process.env.KOPAIR_SECRET = original.key;
  });

  const calls = [];
  let output;
  process.env.KOPAIR_SECRET = 'kp_secret_test_' + '0'.repeat(64);
  process.argv = ['node','examples/local.mjs','checkout','/checkout','guest_42','user_123','guest_42'];
  console.table = rows => { output = rows; };
  global.fetch = async (url, options) => {
    calls.push([url,options.body]);
    const fixture = structuredClone(require('./config.json'));
    const x = fixture.experiments.checkout;
    x.rules = [];
    x.paths = ['/checkout'];
    x.variants[1].until = 10000;
    return {ok:true, json:async () => fixture};
  };

  await import('../examples/local.mjs');
  assert.deepEqual(calls, [['https://kopair.com/api/v1/config','{}']]);
  assert.equal(output.length,3);
  assert.deepEqual(output[0],output[2]);
  assert.equal(output[1].variant,'B');
});
