# Server SDKs

[← SDK overview](../README.md) · [Method reference](../README.md#method-reference)

Use kopair from Node.js / TypeScript, Python, Go or PHP. All four clients call the same REST API, have no third-party runtime packages, and use a 1.5-second timeout by default. They do not follow redirects or retry requests automatically.

```sh
git clone https://github.com/kopair-com/kopair-sdk.git
```

Run the installation examples from the directory containing the clone. Create one client per site and environment at process startup. For Python, initialize it after forking workers. Pin a reviewed revision for deployment.

These examples assume your app supplies the visitor ID and renders each view with its own functions. Treat rendering and payment as separate handlers. When the visual editor records the page view, skip the additional server exposure.

## Node.js and TypeScript

Requires Node.js 18 or later.

```sh
npm install ./kopair-sdk/node
```

```js
import { Kopair } from '@kopair/server';

const kp = await Kopair.init({key: process.env.KOPAIR_SECRET, timeoutMs: 800});
const decision = kp.getVariant('checkout', visitorId, { path: '/checkout' });
if (!decision.variant) {
  await renderOriginal();
} else {
  await renderVariant(decision.variant);
  await kp.exposure(decision.decision_id);
}

// In the payment confirmation handler
await kp.track(visitorId, 'purchase', 'checkout');
```

If your service assigned group B, add `variant: 'B'` to the options object. The package includes TypeScript declarations. HTTP errors throw `KopairError` with a `status` field. Handle network and timeout exceptions as well.

## Python

Requires Python 3.9 or later.

```sh
python -m pip install ./kopair-sdk/python
```

```python
import os
from kopair import Kopair

kp = Kopair(os.environ["KOPAIR_SECRET"], timeout=0.8)
kp.ready(timeout=2)
decision = kp.get_variant("checkout", visitor_id, path="/checkout")
if decision["variant"]:
    render_variant(decision["variant"])
    kp.exposure(decision["decision_id"])
else:
    render_original()

# In the payment confirmation handler
kp.track(visitor_id, "purchase", "checkout")
```

If your service assigned group B, pass `variant="B"`. This synchronous client raises `KopairError` with a `status` field. Transport failures have status zero.

## Go

Requires Go 1.20 or later.

```sh
go get github.com/kopair-com/kopair-sdk/go@main
```

```go
// import "github.com/kopair-com/kopair-sdk/go"
kp, err := kopair.New(os.Getenv("KOPAIR_SECRET"), kopair.Config{})
if err != nil { return err }
defer kp.StopLocal() // At application shutdown
kp.Ready(ctx)
d, err := kp.GetVariant(ctx, "checkout", visitorID, kopair.Options{Path: "/checkout"})
if err != nil || d.Variant == "" { return renderDefault() }
if err := renderVariant(d.Variant); err != nil { return err }
_, err = kp.Exposure(ctx, d.DecisionID)
return err
```

If your service assigned group B, pass `Variant: "B"`. In the success handler call `_, err := kp.Track(ctx, visitorID, "purchase", "checkout")`. An empty experiment key in Track targets all matching goals. Use `errors.As` to inspect `*kopair.APIError`.

## PHP

Requires PHP 8.1 or later and ext-curl.

Use the included Composer PSR-4 configuration via a path repository, or require the single file directly.

```php
<?php
require __DIR__ . '/kopair-sdk/php/src/Client.php';
$kp = new Kopair\Client(getenv('KOPAIR_SECRET'), timeoutMs: 800);
$d = $kp->getVariant('checkout', $visitorId, '/checkout');
if ($d['variant'] !== null) {
    renderVariant($d['variant']);
    $kp->exposure($d['decision_id']);
} else {
    renderOriginal();
}

// In the payment confirmation handler
$kp->track($visitorId, 'purchase', 'checkout');
```

If your service assigned group B, pass `variant: 'B'`. Catch `RuntimeException` and check `getCode()` for the HTTP status.

## Refresh settings

The interval is optional. Omit it for a background refresh every 60 seconds. Use zero to load the rules once. If the snapshot expires, the client returns no variant until a successful refresh. A snapshot lasts at most 15 minutes, and individual experiments can expire sooner.

| SDK | Load once | Manual refresh | Stop and resume |
| --- | --- | --- | --- |
| Node.js | `await Kopair.init({key, refreshInterval: 0})` | `await kp.refreshLocal()` | `kp.stopLocal()`, `await kp.startLocal()` |
| Python | `Kopair(key, refresh_interval=0)` | `kp.refresh_local()` | `kp.stop_local()`, `kp.start_local()` |
| Go | `seconds := 0` then `kopair.New(key, kopair.Config{RefreshInterval: &seconds})` | `kp.RefreshLocal(ctx)` | `kp.StopLocal()`, `kp.StartLocal(ctx)` |
| PHP | `new Kopair\Client($key, refreshInterval: 0)` | `$kp->refreshLocal()` | See the PHP worker below |

Use a nonnegative whole number of seconds. In Go a nil pointer selects the default. A transient error keeps the previous snapshot until its original deadline. HTTP 401, 403 and 404 clear the snapshot. For event-only or remote-only clients, disable the initial fetch with `autoRefresh: false` in Node.js or PHP, `auto_refresh=False` in Python or `DisableAutoRefresh: true` in Go.

### PHP worker

PHP checks a shared file during construction and warms it synchronously. Subsequent constructors use a lock to limit refreshes to the configured interval. With interval zero, a new instance reuses a fresh file and loads a new one if the cache is missing or expired. A lookup only reads the file.

Use a private writable `cacheDirectory` outside the document root or the default per-key temporary directory. For continuous refresh run `$kp->runLocalWorker()` with a positive interval under the same user in a dedicated CLI process. Set `autoRefresh: false` in PHP-FPM with the same directory. Remove obsolete files when retiring keys.
