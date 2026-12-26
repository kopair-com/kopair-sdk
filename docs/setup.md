# Project setup

[← SDK overview](../README.md) · [Method reference](../README.md#method-reference)

## Production and Development

Production is the default environment. In **Site settings → Environments**, add Development with the exact test origin (for example `http://localhost:3000`). Copy the Development tag or public key and, for backend calls, issue a separate Development secret. Each build should use the credentials of a single environment. The key selects the environment for all requests. Keep the same API URL, experiment key and event names.

| Credential | Production | Development |
| --- | --- | --- |
| Browser tag | Existing site tag | `https://kopair.com/agent/kp_test_<UUID>.js` |
| iOS, Android | Site UUID with app access enabled | `kp_test_<UUID>` |
| Server only, `KOPAIR_SECRET` | `kp_secret_<64 hex digits>` | `kp_secret_test_<64 hex digits>` |

Start a test run in Development. Pick automatic assignment or force a variant for everyone in that run. With self-assignment, supply the group as usual. Check the event log and the visitor counts for each variant. A restart takes a new snapshot of the shared draft and starts fresh counters. Reload your test page and request a new decision. Old confirmations cannot attach to a new run.

Use the normal Production launch checklist to release the reviewed draft. Test events, sessions and results stay in Development. Only enable test runs with content you can share with everyone who has the test tag. Keep server secrets out of client builds.

## Set up an experiment

1. Create a draft in kopair. Keep the generated key or set your own, such as `checkout`, in **Advanced settings**. If your site or app already chooses the variant, enable **Assign visitors yourself** there.
2. Issue a site server key in **Variants** or **Site settings** and store it in `KOPAIR_SECRET` on the backend. Keep the key out of source control, browser bundles, HTML and logs. A new key invalidates the old key and outstanding decisions.
3. Add a custom event goal, for example `purchase`. Complete your analysis plan and launch. A backend can run the entire test with event goals. Install the browser SDK for click or page goals. You can combine both sources.
4. Use a stable, opaque `visitor_id` for every call, including the payment webhook. Keep it with the order. Avoid email addresses, names and phone numbers. Allowed characters are ASCII letters, digits and `_.:-`, length 1 to 128.

The REST endpoint and `getVariantRemote` request a fresh decision. SDK examples use [local assignment](../README.md#local-assignment) by default. Keep the original experience available if a request times out, fails or returns no variant. Never record the fallback as a control exposure. Do confirm an assigned A. Avoid caching personalized HTML across visitors.
