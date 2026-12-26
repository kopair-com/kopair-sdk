# Site events and sessions

[← SDK overview](../README.md) · [Method reference](../README.md#method-reference)

Add a site and issue its server key in **Site settings**. You can start tracking before creating a goal or experiment. Store the key only on your server. Send events only when analytics is allowed.

Use stable, opaque IDs with 1–128 ASCII letters, digits or `_.:-`. Never use personal data or authentication tokens. Use the same account ID across channels. Each browser or app manages its own guest ID and session. On your server, take the visitor ID from the authenticated request. You only need the visitor ID and event name. Use a unique `event_id` per site and action, including on retries. Event names start with a letter and allow up to 80 characters from the same alphabet.

```js
await kp.track('user_123', 'purchase');
```
```python
kp.track("user_123", "purchase")
```
```php
$kp->track('user_123', 'purchase');
```
```go
receipt, err := kp.TrackEvent(ctx, kopair.SiteEvent{VisitorID: "user_123", Event: "purchase"})
```

## Automatic sessions

The browser and app SDKs include the current session when linking a guest at sign-in. Within a site and environment, kopair uses the single device session reported by a sign-in or a site event in the last 30 minutes. If there are several active device sessions or none, events without a session ID share a separate server session. Automatic sessions expire after 30 minutes of inactivity. Local variant lookups need no session and make no tracking requests.

To attribute a specific visit across devices or before the sign-in reaches kopair, forward the session ID in your own request. The SDK does not set headers on requests to your backend. Use `kp.getContext()` on the device for a snapshot of both IDs. Only trust your authenticated account ID for purchases.

```js
// In your browser checkout handler
const { sessionId } = kp.getContext();
await submitOrder({ orderId, sessionId });
```

```js
// In your Node.js backend, after successful payment
await kp.track(userId, 'purchase', { sessionId, eventId: orderId });
```

For the same override, pass `session_id` in REST or Python, `sessionId` in PHP or `SiteEvent.SessionID` in Go. An explicit session ID always takes precedence. In the browser, use `kp.getSessionId()` to read it and `kp.setSession('visit_456')` to override it.

## Link events across sign-in

This step is optional. Skip it if the visitor keeps the same ID. If a guest sees an offer and later pays under an account ID, `identify` lets kopair associate the purchase with the earlier display.

### Node.js

After a successful login, read `userId` from the authenticated session and `guestId` from the same visitor’s pre-login session. If you have both IDs, link them once on your backend.

```js
if (guestId !== userId) await kp.identify(userId, guestId);
```

The call sends a separate analytics request. It does not transfer an experiment group. Each local lookup uses the ID you pass.

```js
const options = { path: '/checkout' };
const sameVisit = kp.getVariant('checkout', guestId, options);
const byAccount = kp.getVariant('checkout', userId, options);
```

Use `guestId` to keep the guest’s group through checkout while the rules stay the same. Use `userId` across signed-in devices for an account-based experiment. The account may land in a different group. Choose one ID per lookup.

### Other SDKs and REST

| Platform | Link events after login |
| --- | --- |
| Python | `kp.identify(user_id, guest_id)` |
| PHP | `$kp->identify($userId, $guestId)` |
| Go | `kp.Identify(ctx, userID, guestID)` |
| Browser | `kp.identify(userId)` |
| Swift | `try await kp.identify(userId)` |
| Kotlin | `kp.identify(userId)` |

The browser and mobile SDKs remember the guest ID and switch to the account ID when you call `identify`. In the [browser SDK](https://kopair.com/docs/en/custom-events/), read `kp.getVisitorId()` before sign-in if you need to forward the guest ID to your backend. Call `kp.reset()` on logout.

For server-side attribution, confirm the link on your trusted backend using a server SDK or `POST /api/v1/identify` with `{"visitor_id":"user_123","anonymous_id":"ANONYMOUS_ID"}`. Alternatively, include `anonymous_id` with the event.

## Review events

In **Goals → Site events**, review activity for the last 30 days, create a goal, or restrict an event to server requests. Set **Server only** before accepting payments if you require authenticated confirmations.
