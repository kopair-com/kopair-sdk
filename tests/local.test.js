const test = require('node:test');
const assert = require('node:assert/strict');
const {Kopair} = require('../node');

test('refresh runs in the background and never extends a failed snapshot', async t => {
  const fixture = structuredClone(require('./config.json'));
  let now = 10000, callback, calls = 0, stopped = false, fail = false;
  const original = {fetch, setInterval, clearInterval, now:Date.now};
  t.after(() => {
    global.fetch = original.fetch;
    global.setInterval = original.setInterval;
    global.clearInterval = original.clearInterval;
    Date.now = original.now;
  });
  Date.now = () => now;
  global.setInterval = (fn, ms) => {
    assert.equal(ms, 60000);
    assert.equal(callback, undefined);
    callback = fn;
    return {unref() {}};
  };
  global.clearInterval = () => { stopped = true; };
  global.fetch = async (url, options) => {
    assert.ok(url.endsWith('/config'));
    assert.equal(options.body, '{}');
    calls++;
    if (fail) throw new Error('offline');
    return {ok:true,json:async()=>structuredClone(fixture)};
  };
  const kp = new Kopair('kp_secret_' + '0'.repeat(64));
  const read = () => kp.getVariant('checkout','user_123',{path:'/pay', context:{country:'DE'}});
  assert.equal(calls,1);
  assert.deepEqual(await Promise.all([kp.ready(),kp.ready()]), [true,true]);
  assert.equal(calls,1);
  const first = read();
  assert.equal(first.variant,'B');
  assert.notEqual((read()).decision_id,first.decision_id);
  fixture.experiments.checkout.variants[0].until = 6000;
  now += 60000;
  callback();
  assert.equal((read()).variant,'B');
  await new Promise(resolve => setImmediate(resolve));
  assert.equal((read()).variant,'A');
  assert.equal(calls,2);
  fail = true;
  now += 899999;
  callback();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal((read()).variant,'A');
  now++;
  assert.equal((read()).variant,null);
  assert.equal(calls,3);
  kp.stopLocal();
  assert.ok(stopped);
});

test('a single snapshot serves every visitor and identify only links events', async t => {
  const original = {fetch, setInterval};
  t.after(() => Object.assign(global, original));
  const requests = [];
  const key = 'kp_secret_' + '0'.repeat(64);
  global.setInterval = () => assert.fail('unexpected timer');
  global.fetch = async (url, options) => {
    requests.push([url.split('/').pop(), JSON.parse(options.body)]);
    return {ok:true, json:async () => url.endsWith('/config')
      ? structuredClone(require('./config.json')) : {accepted:1,rejected:0}};
  };
  for (const refreshInterval of [-1, 1.5, null, Infinity, 2147484]) {
    assert.throws(() => new Kopair(key, {refreshInterval}), RangeError);
  }
  const kp = await Kopair.init({key,refreshInterval:0});
  const read = id => kp.getVariant('checkout',id,{path:'/pay',context:{country:'DE'}}).variant;
  for (let i=0; i<1000; i++) assert.equal(read('v'+i), read('v'+i));
  assert.equal(read('user_123'),'B');
  assert.equal(read('a'),'A');
  await kp.identify('a','user_123');
  assert.equal(read('a'),'A');
  assert.equal(read('user_123'),'B');
  assert.deepEqual(requests, [['config',{}],['identify',{visitor_id:'a',anonymous_id:'user_123'}]]);
  kp.stopLocal();
  assert.equal(read('a'),null);
});

test('custom polling interval is in seconds', async t => {
  const original = {fetch, setInterval};
  t.after(() => Object.assign(global, original));
  let interval;
  global.setInterval = (_,ms) => { interval = ms; return {unref(){}}; };
  global.fetch = async () => ({ok:true,json:async()=>require('./config.json')});
  const kp = await Kopair.init({key:'kp_secret_'+'0'.repeat(64),refreshInterval:120});
  assert.equal(interval,120000);
  kp.stopLocal();
});
