# iOS and Android

[← SDK overview](../README.md) · [Method reference](../README.md#method-reference)

Use the Swift package on iOS 15+ and the Kotlin library on Android API 23+. In **Sites → Site settings → Settings & SDK**, choose **iOS & Android** and click **Enable app access**. Copy the **Publishable key**. It is the same UUID as in the website tag `https://cdn.kopair.com/agent/<UUID>.js`. Apps can run without installing the script. Keep the secret key (`kp_secret_…`) on the backend.

Each app stores visitor and session IDs per publishable key. Disabling app access stops iOS and Android events and invalidates pending decisions. The website continues to work. Re-enable app access with the same publishable key.

kopair assigns variants by default. Use **Advanced settings → Assign visitors yourself** only if your app chooses the group. Use a stable screen path such as `/checkout` and custom event goals. Rendering, taps and screen events are explicit in native apps. The native SDK records no UI automatically. Create one client after your app permits analytics. It loads configuration automatically. Call `stopLocal()` and stop sending events on consent withdrawal.

## iOS

In Xcode add the package dependency `https://github.com/kopair-com/kopair-sdk.git`, select branch `main` or pin a reviewed revision, then add product `Kopair` to the app target. There are no external Swift package dependencies.

```swift
import Kopair

let publishableKey = "YOUR_SITE_UUID"
let kp = try Kopair(publishableKey: publishableKey)

try await kp.track("checkout_opened")

// At sign-in, keep the guest session.
try await kp.identify("user_123")

_ = await kp.ready() // Optional at startup
if let decision = try await kp.getVariant("checkout", path: "/checkout") {
    // Your own function must finish once this screen is actually visible.
    await showCheckout(variant: decision.variant)
    try await kp.exposure(decision)
}

// On success, reuse this event ID if you retry the same action.
try await kp.track("signup", eventID: "signup_789")
```

## Android

Clone this repository. Include the Android project in the consuming app’s `settings.gradle.kts` and add the dependency in `app/build.gradle.kts`. This builds from source with Gradle 8.14.3, JDK 17 and Android SDK 36. Adjust the checkout path as needed.

```kotlin
// settings.gradle.kts
includeBuild("../kopair-sdk/android")

// app/build.gradle.kts
dependencies {
    implementation("com.kopair:kopair-android:0.1.0")
}
```

```kotlin
import com.kopair.sdk.Kopair

val publishableKey = "YOUR_SITE_UUID"
val kp = Kopair(applicationContext, publishableKey)

// Call suspend functions from your coroutine.
kp.track("checkout_opened")

// At sign-in, keep the guest session.
kp.identify("user_123")

kp.ready() // Optional at startup
kp.getVariant("checkout", path = "/checkout")?.let { decision ->
    showCheckoutAndWaitUntilVisible(decision.variant) // your UI
    kp.exposure(decision)
}
kp.track("signup", eventId = "signup_789")
```

## Lifecycle and delivery

- To forward both IDs together, use `let visit = await kp.getContext()` in Swift (`visit.visitorID` and `visit.sessionID`) or `val visit = kp.getContext()` in Kotlin (`visit.visitorId` and `visit.sessionId`). You can also read either ID individually. Use opaque IDs only. Never use emails, phone numbers, access tokens or sensitive form contents.
- `setVisitor` sets a known user without linking accounts. At sign-in, `identify` links the previous anonymous visitor for site analytics. Confirm the anonymous link independently on your trusted server before relying on it for backend conversions. Select the user before deciding a variant. `reset()` on logout creates a new anonymous visitor and session.
- Automatic sessions renew on tracked events or session ID reads and expire after 30 minutes of inactivity. `setSession` pins an explicit session until replacement. Pass `nil` on iOS or `null` on Android to restart automatic sessions.
- Pass `variant: "B"` in Swift or `variant = "B"` in Kotlin to `getVariant` or `getVariantRemote` if your app assigned group B. Supply `context` as a string map if you target language, country or viewport. Keep the default screen usable when a decision is absent or a request fails. Never record a fallback as control. Confirm each real display within 30 minutes, including A. Never reuse a decision across screens, accounts or platforms.
- Calls throw on network/API errors. There is no automatic retry or offline queue. Keep the chosen screen visible if confirmation fails. Handle `KopairError.http` or `KopairException` and respect HTTP 429. Enable **Server only** for financial outcomes in **Goals → Site events**. An app request for a protected event returns 403.
- These clients call `POST https://kopair.com/api/v1/mobile/{ios|android}/{config|decide|exposure|identify|track}` with `Authorization: Bearer <PUBLISHABLE_KEY>`. A public key identifies the site and cannot establish a trusted account link. Site reports distinguish iOS and Android, with event IDs deduplicated across all sources.
- Run `swift test` at the repository root and `gradle testDebugUnitTest assembleRelease` in `android/`. For manual AAR integration, also include `org.jetbrains.kotlinx:kotlinx-coroutines-core:1.9.0`. The release artifact is in `android/build/outputs/aar/`.

## Local configuration

Both SDKs fetch rules with an empty JSON object. Set `refreshInterval` in seconds at construction. The default is 60. Zero loads the rules once. A snapshot expires within 15 minutes. Call `refreshLocal()` to fetch new rules, `stopLocal()` to discard them and `startLocal()` to resume. Use `autoRefresh: false` in Swift or `autoRefresh = false` in Kotlin for an events-only app.

```swift
let kp = try Kopair(publishableKey: publishableKey, refreshInterval: 0)
let loaded = await kp.ready()
```

```kotlin
val kp = Kopair(applicationContext, publishableKey, refreshInterval = 0)
val loaded = kp.ready()
```

Swift uses `await` to access the client actor. The local decision itself runs without a network call. After a change from a guest ID to an account ID, get a new decision for the next screen. Both SDKs reject a display confirmation for a previous visitor.
