'use strict';

const {configValid, assignVariant} = require('./local');

class KopairError extends Error {
  constructor(status, message) {
    super(message);
    this.name = 'KopairError';
    this.status = status;
  }
}

class Kopair {
  #key;
  #base;
  #timeout;
  #snapshot;
  #timer;
  #pending;
  #generation = 0;
  #refreshInterval;

  // Load the first snapshot before serving requests. Subsequent reads are synchronous.
  static async init({key, ...options}) {
    const client = new Kopair(key, options);
    await client.ready();
    return client;
  }

  constructor(key, { baseUrl = 'https://kopair.com/api/v1', timeoutMs = 1500, autoRefresh = true, refreshInterval = 60 } = {}) {
    if (!/^kp_secret_(test_)?[a-f0-9]{64}$/.test(key)) throw new TypeError('Invalid kopair server key');
    const url = new URL(baseUrl);
    if ((url.protocol !== 'https:' && !(url.protocol === 'http:' && url.hostname === '127.0.0.1')) ||
        url.username || url.password || url.search || url.hash) throw new TypeError('Invalid API URL');
    if (!Number.isSafeInteger(timeoutMs) || timeoutMs < 1) throw new TypeError('Invalid timeout');
    if (!Number.isInteger(refreshInterval) || refreshInterval < 0 || refreshInterval > 2147483) {
      throw new RangeError('refreshInterval must be a non-negative whole number of seconds up to 2147483');
    }
    this.#refreshInterval = refreshInterval;
    this.#base = url.href.replace(/\/$/, '');
    this.#key = key;
    this.#timeout = timeoutMs;
    if (autoRefresh) this.startLocal().catch(() => {});
  }

  async #post(action, payload) {
    const response = await fetch(this.#base + '/' + action, {
      method: 'POST', redirect: 'error', signal: AbortSignal.timeout(this.#timeout),
      headers: { Authorization: 'Bearer ' + this.#key, 'Content-Type': 'application/json' },
      body: JSON.stringify(payload)
    });
    const data = await response.json().catch(() => null);
    if (!response.ok) throw new KopairError(response.status, data?.error || 'kopair request failed');
    if (action === 'config') {
      if (!configValid(data)) throw new KopairError(200, 'Invalid configuration');
      return data;
    }
    if (!data || (action === 'decide'
      ? !(data.variant === null && data.decision_id === null ||
          /^[A-H]$/.test(data.variant) && typeof data.decision_id === 'string' && data.decision_id)
      : !Number.isInteger(data.accepted) || data.rejected !== 0)) {
      throw new KopairError(response.status, 'Unexpected kopair response');
    }
    return data;
  }

  // Wait for the current fetch if needed, without starting any network work.
  async ready() {
    if (!this.#snapshot && this.#pending) await this.#pending.catch(() => {});
    const age = Date.now() - this.#snapshot?.loaded;
    return age >= 0 && age < 900000;
  }

  // Resume automatic updates after stopLocal().
  startLocal() {
    if (this.#refreshInterval && !this.#timer) {
      const reference = new WeakRef(this);
      this.#timer = setInterval(function tick() {
        const client = reference.deref();
        if (!client) return clearInterval(this);
        client.refreshLocal().catch(() => {});
      }, this.#refreshInterval * 1000);
      this.#timer.unref();
    }
    return this.refreshLocal();
  }

  refreshLocal() {
    if (this.#pending) return this.#pending;
    const generation = this.#generation, loaded = Date.now();
    this.#pending = this.#post('config', {}).then(data => {
      if (generation === this.#generation) this.#snapshot = {...data, loaded};
    }).catch(error => {
      if (generation === this.#generation && [401,403,404].includes(error.status)) this.#snapshot = undefined;
      throw error;
    }).finally(() => {
      if (generation === this.#generation) this.#pending = undefined;
    });
    return this.#pending;
  }

  stopLocal() {
    clearInterval(this.#timer);
    this.#generation++;
    this.#timer = this.#snapshot = this.#pending = undefined;
  }

  getVariant(experiment, visitorId, options = {}) {
    return assignVariant(this.#snapshot, experiment, visitorId, options);
  }

  getVariantRemote(experiment, visitorId, { path = '/', variant, context } = {}) {
    return this.#post('decide', { experiment, visitor_id: visitorId, path, variant, context });
  }
  exposure(decisionId) {
    return this.#post('exposure', { decision_id: decisionId });
  }
  identify(visitorId, anonymousId) {
    return this.#post('identify', { visitor_id: visitorId, anonymous_id: anonymousId });
  }

  track(visitorId, event, options = {}) {
    const { experiment, sessionId, eventId, anonymousId } =
      typeof options === 'string' ? { experiment: options } : options || {};
    return this.#post('track', { visitor_id: visitorId, event, experiment,
      session_id: sessionId, event_id: eventId, anonymous_id: anonymousId });
  }
}

exports.Kopair = Kopair;
exports.KopairError = KopairError;
