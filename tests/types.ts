import {Kopair, Decision} from '../node';
declare const kp: Kopair;
const account: Decision = kp.getVariant('pricing', 'user_123');
const guest: Decision = kp.getVariant('pricing', 'guest_456');
const initialized: Promise<Kopair> = Kopair.init({key: 'secret', refreshInterval: 0});
const remote: Promise<Decision> = kp.getVariantRemote('pricing', 'user_123');
