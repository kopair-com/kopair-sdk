# REST API

[← SDK overview](../README.md) · [Method reference](../README.md#method-reference)

Use a server-to-server HTTPS request with a Bearer key, JSON and no browser Origin header. The following commands show three distinct moments in the lifecycle. Each call is independent.

```sh
# Before rendering
curl -sS https://kopair.com/api/v1/decide \
  -H "Authorization: Bearer $KOPAIR_SECRET" -H "Content-Type: application/json" \
  -d '{"experiment":"checkout","visitor_id":"visitor_123","path":"/checkout"}'

# After applying the variant, if confirming on your backend
curl -sS https://kopair.com/api/v1/exposure \
  -H "Authorization: Bearer $KOPAIR_SECRET" -H "Content-Type: application/json" \
  -d '{"decision_id":"DECISION_ID"}'

# Independent site event after the purchase succeeds
curl -sS https://kopair.com/api/v1/track \
  -H "Authorization: Bearer $KOPAIR_SECRET" -H "Content-Type: application/json" \
  -d '{"visitor_id":"visitor_123","event":"purchase","event_id":"order_789"}'
```

- `POST /decide` returns `{"variant":"A","decision_id":"…"}` or `{"variant":null,"decision_id":null}` if there is no active match. `path` defaults to `/`. Use the actual path without an origin, query string or fragment. With **Assign visitors yourself** enabled, include the actual group, for example `"variant":"B"`. Reuse the same assignment for every visit. The experiment key and variant letter are case-sensitive.
- Optional `context` fields are `country` (two uppercase letters), `language` (lowercase language code), `viewport` (`mobile`, `tablet`, `desktop`), `referrer` (lowercase hostname), `utm_source`, `utm_medium` and `utm_campaign`. Supply the fields required by your audience rules.
- When your code owns the display, confirm it within 30 minutes. A lookup alone does not enroll a visitor. Obtain a new decision for each view. Pass the decision ID unchanged.
- `track` stores a site event. Omit `experiment` to credit all matching active experiments with a previously confirmed display. The same visitor and goal convert only once. Earlier events are never credited retroactively.
- HTTP 202 returns `accepted` and `rejected`. A display can create both an assignment and an impression. For `track`, `accepted: 1` indicates storage, `accepted: 0` indicates a duplicate and `conversions` counts newly credited goals. Retry temporary failures with backoff and the same event ID. Check credentials on 401, site access on 403, input on 400 and conflicting visitor links, groups or inactive decisions on 409.

## Configuration

The server SDKs call `POST /api/v1/config` with the same Authorization header and an empty JSON object `{}`. The response includes the site namespace, issue time and a map of experiments keyed by SDK key. Each entry includes targeting rules, variant boundaries and a time-limited grant for display confirmation. See the [example response](../tests/config.json). Keep grants and local decisions on the originating client.

## Link events at sign-in

Send `POST /api/v1/identify` with `{"visitor_id":"user_123","anonymous_id":"guest_456"}` on your backend after login. The receipt reports accepted and rejected operations. This link supports attribution across IDs. Future decisions still use whichever ID you pass to the lookup.

## Confirming a server decision in the browser

Use `getVariantRemote` on the backend and keep the same `track` calls. Replace the server-side `exposure` call with a browser confirmation. Render the escaped `decision_id` in `<html data-kopair-decision="…">` for an included visitor. Only the signed decision belongs in the page. Keep the server key private. For additional browser events use the same visitor ID.

```js
window.kopairReady = window.kopairReady || [];
window.kopairReady.push(kp => {
  const id = document.documentElement.dataset.kopairDecision;
  if (id) kp.confirm(id);
});
```

Use this only for pages without automatic visual edits, after the chosen version is visible. Local acceptance does not guarantee delivery. The browser links URL and click goals to the same decision. Use authenticated server requests for server-only goals.
