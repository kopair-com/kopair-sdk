# kopair SDKs

Run an A/B test on your website, backend and mobile apps. **One configuration download serves every visitor.** The SDK selects a variant locally, including the first time it sees an ID. You decide when to report the display and the conversion.

[Quick start](#quick-start) · [Choose an SDK](#choose-an-sdk) · [How it works](#local-assignment) · [Visitor IDs](#visitor-ids) · [Method reference](#method-reference) · [REST](docs/rest.md)

## Quick start

In kopair, create an experiment with the key `checkout` and the path `/checkout`. Start a [Development run](docs/setup.md) and set `KOPAIR_SECRET` to your **Development server key**. Keep this key on the server.

Try the [runnable example](examples/local.mjs) with Node.js 18 or later. It needs no package installation.

```sh
git clone https://github.com/kopair-com/kopair-sdk.git
cd kopair-sdk
node examples/local.mjs checkout /checkout guest_42 user_123 guest_42
```

The two `guest_42` rows will match. The account may land in either group. The example makes one configuration request and sends no events. If all rows show the original, check the environment, experiment key, path, traffic share and audience filters.

### Add it to a Node.js app

Install from a local checkout with `npm install ./kopair-sdk/node`. Create the client once when your server starts. The example assumes your code renders checkout and the visual editor has no changes on this page.

```js
import { Kopair } from '@kopair/server';

const kp = await Kopair.init({ key: process.env.KOPAIR_SECRET });

async function checkout(visitorId) {
  const d = kp.getVariant('checkout', visitorId, { path: '/checkout' });
  if (!d.variant) return showOriginal();

  await showCheckout(d.variant);       // Your UI displays A or B
  await kp.exposure(d.decision_id);    // Confirm one real display
}

async function paymentSucceeded(visitorId, orderId) {
  await kp.track(visitorId, 'purchase', { eventId: orderId });
}
```

Replace the rendering functions with your own. Keep the visitor ID with the order. Report `purchase` after payment succeeds and use the same event ID on retries. If your server only produces HTML, see [how to confirm in the browser](docs/rest.md#confirming-a-server-decision-in-the-browser).

## Choose an SDK

| Platform | Install and integrate | Credential |
| --- | --- | --- |
| Browser | [Website tag and visual editor](#browser) | Site script from **Site settings** |
| Node.js / TypeScript | [Node.js guide](docs/server.md#nodejs-and-typescript) · [Source](node/) | Server key |
| Python | [Python guide](docs/server.md#python) · [Source](python/) | Server key |
| Go | [Go guide](docs/server.md#go) · [Source](go/) | Server key |
| PHP | [PHP guide](docs/server.md#php) · [Source](php/) | Server key |
| iOS / Swift | [Swift Package Manager](docs/mobile.md#ios) · [Source](ios/) | Publishable key |
| Android / Kotlin | [Gradle](docs/mobile.md#android) · [Source](android/) | Publishable key |
| Other languages | [REST endpoints and curl examples](docs/rest.md) | Server key on your backend |

Use separate [Production and Development credentials](docs/setup.md). You can also [track site events](docs/events.md) before you create an experiment.

## Local assignment

```text
Startup or refresh     SDK ─── POST /config {} ───► kopair
                        │
                        ▼
Page or screen         rules + visitor ID + path + audience
                        │
                        ├── outside experiment ──► show original
                        └── A or B ──────────────► display the variant
                                                       │
After display          exposure ◄──────────────────────┘
After success          track("purchase")
```

The SDK checks the path and audience, then maps the visitor ID and experiment salt to one of 10,000 buckets. Traffic share and variant weights determine the result. The same ID, environment, rules and matching inputs give the same result across SDKs and process restarts. A changed ID or allocation can give a different result.

| Operation | Requests to kopair | What it records |
| --- | --- | --- |
| Start a server or native client | One rules request, shared by all visitors | No visitor data |
| `getVariant` for 1 or 10,000 visitors | **Zero** | Nothing |
| `getVariantRemote` | One per call | Nothing |
| `exposure` after rendering A or B | A display confirmation | An impression |
| `track` after an action | An event request | A site event and any matching conversions |

The browser tag loads its own configuration and can batch analytics. A lookup never counts as a display. An assigned **A** is a real exposure. If no variant matches, keep the original experience and skip confirmation. Each local decision has a fresh display ID, even when the letter stays the same.

### Refresh interval

`refreshInterval` is optional, in seconds. Omit it for automatic updates every 60 seconds. To load once, use zero.

```js
const kp = await Kopair.init({
  key: process.env.KOPAIR_SECRET,
  refreshInterval: 0
});

const a = kp.getVariant('checkout', 'guest_42', { path: '/checkout' });
const b = kp.getVariant('checkout', 'guest_42', { path: '/checkout' });
console.log(a.variant === b.variant); // true
```

Server and app rules expire **within 15 minutes**, or earlier if the experiment ends. With polling off, call `await kp.refreshLocal()` explicitly for fresh rules. After expiry, local reads return no variant. They never fall back to a remote decision. The PHP client uses a shared file and checks it at construction. See [refresh settings by language](docs/server.md#refresh-settings) and [mobile configuration](docs/mobile.md#local-configuration).

### Visitor IDs

Pass one stable `visitorId` to `getVariant`. Use the same ID on your website, in your app and on your server to get the same group under the same experiment rules. If checkout spans sign-in, keep using the same ID throughout checkout. Switching IDs can change the variant.

Use 1–128 ASCII letters, digits or `_.:-`. Avoid personal data and access tokens. Session IDs are optional for events and have no effect on the group.

For analytics, you can [link events across sign-in](docs/events.md#link-events-across-sign-in) or [report a specific session](docs/events.md#automatic-sessions). Both steps are optional.

## Browser

Set `window.kopairVisitorId` before loading the kopair tag if your server already knows the visitor. Otherwise the tag creates a guest ID, available through `kp.getVisitorId()`. For a code-only checkout, queue a callback before the script loads.

```js
window.kopairVisitorId = 'guest_42'; // Example only. Use the ID for this visit.
window.kopairReady = window.kopairReady || [];
window.kopairReady.push(async kp => {
  const letter = kp.getVariant('checkout');
  if (!letter) return showOriginal();
  await showCheckout(letter);
  kp.exposure('checkout', letter);
});
```

If the visual editor applies a change, the tag records the page view, including control A. Use `kp.getVariant` to coordinate your code with the visible change. Skip a second confirmation for that page. On your backend, check `decision.visual_changes` (Go `VisualChanges`). A visual change already on screen stays in place until navigation.

The tag polls code-only experiments in visible tabs after the first lookup, within the lifetime of the original configuration. To disable polling, set `window.kopairOptions = {refreshInterval: 0}` before loading the tag. Installation checks and analytics use their own requests.

## Native

[Set up iOS and Android](docs/mobile.md) using the same public key as your website. Enable app access first. Each app manages its visitor and session IDs. Call `setVisitor` before the lookup if the backend already knows the visitor. Use a screen path such as `/checkout` and confirm the decision when the screen becomes visible.

## Server clients

[Install Node.js, Python, Go or PHP](docs/server.md). Keep a single client per environment in each long-lived process. Use `ready` at startup if the first screen depends on the result. In Node.js `await Kopair.init({key})` waits for the initial attempt. The constructor `new Kopair(key)` starts loading in the background. The local method always returns synchronously.

## Method reference

| Platform | Default lookup | Explicit API call | Optional wait at startup |
| --- | --- | --- | --- |
| Browser | `kp.getVariant(key)` | `await kp.getVariantRemote(key)` | `window.kopairReady.push(callback)` |
| Node.js / TypeScript | `kp.getVariant(key, id, options)` | `await kp.getVariantRemote(key, id, options)` | `await kp.ready()` |
| Python | `kp.get_variant(key, id, path="/pay")` | `kp.get_variant_remote(key, id, path="/pay")` | `kp.ready(timeout=2)` |
| Go | `kp.GetVariant(ctx, key, id, opts)` | `kp.GetVariantRemote(ctx, key, id, opts)` | `kp.Ready(ctx)` |
| PHP | `$kp->getVariant($key, $id, '/pay')` | `$kp->getVariantRemote($key, $id, '/pay')` | `$kp->ready()` checks the file |
| Swift | `try await kp.getVariant(key, path: "/pay")` | `try await kp.getVariantRemote(key, path: "/pay")` | `await kp.ready()` |
| Kotlin | `kp.getVariant(key, path = "/pay")` | `kp.getVariantRemote(key, path = "/pay")` | `kp.ready()` in a coroutine |

In Swift, `await` accesses the SDK actor. It does not imply a network request. Browser lookups return a letter or `null`. Server and native lookups return a decision. No match means a null variant in Node.js, Python and PHP, an empty variant in Go, or an absent decision in Swift and Kotlin.

| Task | Node.js and PHP | Python | Go | Swift and Kotlin |
| --- | --- | --- | --- | --- |
| Wait for rules | `ready()` | `ready(timeout=2)` | `Ready(ctx)` | `ready()` |
| Reload now | `refreshLocal()` | `refresh_local()` | `RefreshLocal(ctx)` | `refreshLocal()` |
| Stop or resume | `stopLocal()`, `startLocal()` in Node.js | `stop_local()`, `start_local()` | `StopLocal()`, `StartLocal(ctx)` | `stopLocal()`, `startLocal()` |
| Confirm display | `exposure(id)` | `exposure(id)` | `Exposure(ctx, id)` | `exposure(decision)` |
| Record action | `track(id, event)` | `track(id, event)` | `Track(ctx, id, event, "")`, `TrackEvent(ctx, event)` | `track(event)` |

For `exposure`, `id` is the decision ID. For `track` it is the visitor ID. PHP offers `runLocalWorker()` for dedicated CLI polling. A local decision can contain audience data. Keep it on the originating client and confirm within 30 minutes. Only a signed remote decision supports browser `confirm`.

| Browser and device methods | Purpose |
| --- | --- |
| `getContext()` | Read the current visitor and session together |
| `getVisitorId()`, `getSessionId()` | Browser IDs. Swift uses `visitorID` and `sessionID`. Kotlin uses `visitorId` and `sessionId` |
| `setSession(id)` | Override the session. Pass `null` or Swift `nil` to resume automatic sessions |
| `setVisitor(id)` | Native apps only. Set the ID without linking accounts |
| `reset()` | Start a fresh guest visit on logout |
| `exposure(key, letter)`, `confirm(signedDecisionId)` | Browser only. Confirm a code-rendered variant or a signed backend decision |
| `track(event)` | Record a site event |

[Optional analytics method · `identify`](docs/events.md#link-events-across-sign-in)

### Supply your own group

If your system chooses A or B, enable **Assign visitors yourself** in Advanced settings and supply the actual group. Use a stable allocation. The SDK still checks the path, audience and validity of the rules.

```js
const d = kp.getVariant('checkout', visitorId, {
  path: '/checkout',
  variant: 'B',
  context: { language: 'en' }
});
if (d.variant) {
  await showCheckout(d.variant);
  await kp.exposure(d.decision_id);
}
```

## Contract tests

From the repository root with Go and the corresponding runtime installed, run any of these commands. The harness starts a temporary loopback server and checks request paths, authorization, payloads, excluded visitors and HTTP errors. No real credentials or production traffic are required.

```sh
node --test tests/local.test.js tests/example.test.js
go run ./tests node tests/client.js
go run ./tests python tests/client.py
go run ./tests go run ./tests/goclient
go run ./tests php tests/client.php
```

[Apache License 2.0](LICENSE)
