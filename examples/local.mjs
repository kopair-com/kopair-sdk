// Run from the repository root with a Development server key in KOPAIR_SECRET.
import { Kopair } from '../node/index.js';

const [experiment = 'checkout', path = '/checkout', ...ids] = process.argv.slice(2);
const key = process.env.KOPAIR_SECRET;
if (!key) throw new Error('Set KOPAIR_SECRET in the server environment');
const kp = await Kopair.init({ key, refreshInterval: 0 });
try {
  if (!await kp.ready()) throw new Error('Could not load experiment rules');
  const visitors = ids.length ? ids : ['guest_42', 'user_123', 'guest_42'];
  console.table(visitors.map(visitorId => {
    const { variant } = kp.getVariant(experiment, visitorId, { path });
    return { experiment, visitorId, variant: variant ?? '(original, outside experiment)' };
  }));
} finally {
  kp.stopLocal();
}
