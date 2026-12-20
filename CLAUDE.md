# Nexmile customer app

Flutter app (Android and iOS) for Nexmile, a food delivery service in India. Package `com.nexmile.app`.

The rider app is a separate repo at `../Rider-App` and follows the same structure. A separate backend developer owns the Laravel API at `https://api.nexmile.in/api`. They send briefs that usually touch both apps, and replies to them are a regular deliverable.

`docs/API.md` lists every call the app makes, with the screen that makes it. Update it whenever a call or a field changes. Parts of `README.md` are out of date: its "Current state" table predates the live storefront. Trust the code.

## Working rules

- **Commit straight to `main`.** Both repos keep only `main`, with no feature branches. Commit or push only when the user asks.
- **Builds:** finish a change with `flutter analyze` and `flutter test`. Build an APK or an iOS app only when the user asks for one.
- **Never commit these** (all gitignored):
  - `android/key.properties`;
  - the keystores in `~/keystores/`;
  - `android/maps.properties` and `ios/Flutter/Secrets.xcconfig` (the Maps keys);
  - `google-services.json` and `GoogleService-Info.plist`.

  Never print an API key.
- **Don't run `dart format` on existing files.** It reflows the hand-kept style and buries the real change. It's fine on brand-new files.
- Don't rewrite git history; the backend developer asked for this.

## Commands

```bash
flutter pub get
flutter analyze            # two old RadioGroup deprecation warnings in filter_sheet.dart are known
flutter test               # about 400 tests

# Release APK. Needs this JDK. Never build this app and the rider app at the same time (Gradle conflicts).
JAVA_HOME=/Users/josephvijay/development/jdk/jdk-17.0.20.1+1/Contents/Home flutter build apk --release

# iOS compile check, no signing. CocoaPods lives in ~/.gem, off the PATH.
export PATH="$HOME/.gem/ruby/2.6.0/bin:$PATH" LANG=en_US.UTF-8
flutter build ios --simulator --debug
```

Dart defines:
- `NEXMILE_API_BASE_URL` points the app at another server, e.g. `http://10.0.2.2:8000/api`.
- `NEXMILE_SUPPORT=demo` runs the support chat against `DemoSupportRepository` instead of the server.

## Architecture

- **State:** Provider plus `ChangeNotifier` controllers.
- **Folders:** each feature has `features/<name>/{data,state,presentation}`. `data` holds the models and repositories, `state` the controllers.
- **Dependency injection:** `lib/app.dart` (`NexmileApp`) takes every repository and service through its constructor, including the push, support, support voice and payment gateway services. `main.dart` passes the real ones and tests pass fakes. A new service follows the same pattern: a constructor parameter, a `Provider`, and a fake in the tests.
- **`core/`:**
  - `network` holds `ApiClient`, the error type and a disk image cache. Image links are opaque, at the backend's request: request them exactly as sent, never rebuild them, never store them. Only the cache key drops signing parameters. For the same reason the saved session leaves out `avatar_url`, and the storefront fetches the profile once per launch;
  - `push` holds FCM and the notification-tap routing (`push_destination.dart`);
  - `theme` and `motion` hold the look and the animations;
  - `localization` holds the language support.
- **Theme:**
  - `AppColors` and `AppTypography`;
  - `ThemeController` (light, dark, or follow the phone);
  - font Plus Jakarta Sans.

## Languages and text

- **Languages:** English plus all 22 Eighth Schedule languages, in `lib/l10n/app_<code>.arb`. Generated code goes to `lib/generated/l10n`.
- **Translations:** a test requires every key to be translated in all 22 ARBs. Add the English key, then the 22 translations; a subagent works well for those. Edit ARB files by inserting lines as text. Rewriting them with `json.dumps` reformats every line.
- **Indic text:**
  - never use negative `letterSpacing`, which collides conjuncts (digit-only money amounts are the only exception);
  - keep line heights generous, at 1.28 or more;
  - the rules are documented at the top of `app_typography.dart`.
- **Unchecked translations:** the voice strings in brx, ks, kok, mni, sat and doi were translated without a native speaker and still want one to check them.

## Features and where they live

- **Auth** (`features/auth`):
  - OTP sign-in, mobile number first (code by SMS), with "Use email instead";
  - email and phone are separate accounts on the server;
  - the OTP screen says "expired, request a new one" after 5 wrong tries or `expires_in`, and says to use the newest message after a resend;
  - `docs/API.md` has the SMS rules;
  - tokens are kept in `flutter_secure_storage`, never `SharedPreferences`.
- **Address** (`features/address`): GPS and a draggable map pin, a 1 km delivery radius, and Google Places search. The address picker still uses `flutter_map`.
- **Catalogue and orders** (`features/catalogue`): home, search (including voice search), restaurant menu with filters, cart, checkout, order status, ratings and reorder.
- **Promoted banners** (`data/promotions_repository.dart`, `BannerCarousel`):
  - **"Sponsored" tag (legal requirement):** any banner with `sponsored: true` must show it, and `BannerCarousel` draws it;
  - **home:** `banner_top` is drawn above everything, with no extra request;
  - **taps:** `BannerAction.resolve` decides. A restaurant needs a numeric id, a cuisine must be on the home rail, and anything else (collection, url, junk like `"none"`) is drawn but not tappable and counts no click. Alt text with no letter or digit (live banners send `"-"`) is never read out;
  - **search:** asks `GET /v1/promotions?placement=search` once per open;
  - **counts:** impressions are sent once per screen through `BannerImpressions`, and a click as the destination opens. Fire-and-forget, never retried;
  - **not yet built:** the `category` slot. The contract is in `docs/API.md`.
- **Live tracking** (`live_tracking_screen.dart`, `widgets/rider_map.dart`, `widgets/tracking/route_geometry.dart`):
  - polls `GET /v1/orders/{id}/track` every 8 seconds while the order is moving, the app's biggest load on the server;
  - the server's `route` is an encoded polyline or null;
  - `route_starts_at` (`restaurant` | `rider`) says where that polyline begins;
  - `next_stop` (`restaurant` | `customer`) says where the rider is heading;
  - `restaurant` and `destination` give the two pins;
  - before a rider is assigned, the map fits both pins and shows the food route, with a "finding a delivery partner" state. It reframes when a pin changes, and retries a refused fit, since no rider fix will;
  - `no_rider_found` is its own state (support icon, no spinner, orange wash), on both the tracking and order screens. Dispatch comes from `/track` when sent, else from the order, which is re-read every fourth poll while searching;
  - the sheet opens with the restaurant and order number, since two orders from one kitchen look alike;
  - the rider card appears only once there is a rider;
  - the order details block is at the bottom.
  - **A white map with no streets** is almost always the Maps key, not the app: look for "Authorization failure" in logcat. A fresh clone without `android/maps.properties` builds with an empty key and only a Gradle warning, and a phone whose build's SHA-1 isn't on the key draws white too.
- **Support chat** (`features/support`), against the `/v1/support/...` calls in `docs/API.md`:
  - **Replies:** a reply is expected only while `pending_reply` is true. The chat polls every 2 seconds for at most 30 seconds. Keep the 30: since December 2026 a reply can take about 26 s.
  - **Timeout:** after 30 s with no reply, the chat offers a person first (a filled button), and "Retry" second. Retry resends under the same `client_id`, which the controller keeps even when the server's copy of the message drops it.
  - **"Did that sort it out?":** after `support.idle_prompt_seconds` (app config; none sent means never) of silence since the last message, a row at the foot of the thread, never a dialog. "Yes" posts `/close`; "I still need help" hides it for that silence, kept in preferences. Never on a handed-over thread, while waiting or timed out, or offline.
  - **Talk to a person:** while the assistant has the thread, a "Talk to a person" button sits above the composer the whole time (key `support-person`). The ⋮ menu holds only "Mark as solved".
  - **Hand-over:** once the thread is `handed_over` (also read from `with_agent`), a person owns it. The chat shows no typing dots and no timeout, and offers "Start a new chat".
  - **Language:** the thread's language comes from `data.language` or `meta.language`.
  - **Order cards:** `SupportOrderCard` shows an order inside the chat. `restaurant` is a string.
  - **Buttons on a reply:** one filled button per message: the first destination (`track_order`, `view_order`, `call_rider`, `reorder`, `leave_review`, `close_thread`), else `talk_to_person`. Everything else is a plain text button. Filled means primary, never "tapped": a chosen one-time choice gets a tick and the others fade. Order choices without a card are tonal chips. No outlines.
  - **Order choices:** a `select_order` is a card (a faint fill, no border) when it has `status_label` or `placed_at`: title and amount (tabular figures), then a `StatusLine` ("● Ready · 4:10 pm", the dot coloured from the raw `status`), then the order number, smallest and grey. Without those but with `detail`, the card shows `detail` whole. With neither, it stays a chip. `placed_at` is shown on its own wall clock, never converted between zones. Never show `status` as words, never split `detail`, and treat every order field as optional.
  - **Layout:** name and avatar once per run of messages from one sender, time once at the end of a run, a "Today" or date divider, a time divider after more than an hour's gap (which also starts a new run), system lines as small grey left-aligned text, spacing on an 8 grid (8 in a run, 24 between runs), and the mic inside the field with the send button always beside it. The title has "Replies in a few seconds" under it while the assistant has the thread.
  - **Colours:** text on green uses `AppColors.greenInk` (#28800C) and orange text uses `orangeInk` (#C74200), because white on `greenDeep` is 4.37:1 and fails AA. `status_tone.dart` holds the status dot colours (amber, blue, green, grey) for light and dark; the colour goes on the dot only, never on the words. Only the support chat uses the ink colours so far; buttons elsewhere still put white on `greenDeep`.
  - **Waiting:** the typing row changes its words after 10 s. With replies taking up to 26 s, that line now carries most long waits.
  - **Voice:** `support_voice.dart` uses on-device speech-to-text and `flutter_tts`, with no audio uploaded. Replies are read from the `spoken` field when present.
  - **iPhone audio:** reading aloud uses the playback audio mode, so the silent switch doesn't mute it.
- **Wallet** (`features/wallet`): Razorpay sits behind the `PaymentGateway` interface. Orders are paid only by cash on delivery or wallet; Razorpay is used for wallet top-ups alone.
- **Payment settings** (`wallet/presentation/payment_settings_screen.dart`, from the profile): the default way to pay (`cod` or `wallet` only, which presets the cart's wallet toggle) and saved cards. The cards section is hidden while `saved_cards_available` is false (cash-only, until the Razorpay live keys are in). There is no "add card": cards are saved inside the Razorpay sheet (`customer_id` and `save: 1`), and no card data ever goes to the API. The contract is in `docs/API.md`.
- **Chat with the delivery partner** (`features/rider_chat`):
  - text and quick replies, with a mic that turns speech into text;
  - opened from the tracking screen's Message button when tracking sends `chat.enabled` (otherwise that button opens SMS), and from an `order.chat` push;
  - polls every 4 s only while the chat is open;
  - a quick reply sends a code with its text, and `quickReplyText` shows the code in the reader's language;
  - a failed message is retried with the same `client_id`;
  - the contract is in `docs/API.md`;
  - photos and live location are not built yet.
- **Tips for the delivery partner** (`widgets/tracking/tip_card.dart`, `data/tip_models.dart`):
  - the card sits on the tracking sheet and on the order screen, and shows only when the server sends `tip` on the order or tracking (the server's switch);
  - the customer picks a preset or types an amount under "Other";
  - it's paid from the wallet with `POST /v1/orders/{id}/tip`. A `client_id` per tap, reused on a retry, means the tip is paid once;
  - a short wallet is topped up first through the normal Razorpay top-up;
  - states: open, paid (thank-you), refunded (order cancelled);
  - `docs/API.md` has the contract.
- **Account and profile** (`features/account`, `features/profile`): coupons, favourites, help, the profile and its edit sheet, and signed-in devices.
- **Push** (`core/push`): FCM through `firebase_messaging` and `flutter_local_notifications`. `docs/PUSH-SETUP.md` explains the setup.
- **Crash reporting** (`core/services/crash_reporting.dart`):
  - Firebase Crashlytics, started in `main.dart` right after push starts Firebase;
  - release builds only, with no personal data attached;
  - the Gradle plugin is applied only when `google-services.json` is present, like google-services itself;
  - upgrade the `firebase_*` plugins together, never one alone. Each pins one exact Firebase iOS SDK, so mixing releases breaks the iOS build. `flutter pub upgrade firebase_core firebase_messaging firebase_crashlytics` keeps them in step;
  - iOS native crashes need a dSYM upload build phase in Xcode, which isn't added yet (Dart errors are reported without it).
- **Delete account** (`features/profile/account_closure_sheet.dart`):
  - `GET /v1/profile/closure` is asked first. Blockers are shown in the server's words, and a wallet balance that will be lost must be ticked as accepted;
  - then `DELETE /v1/profile`. A refusal (409/422) keeps the account and shows the server's reason;
  - Google Play requires this. Its Console URLs are `https://nexmile.in/delete-account` and `https://nexmile.in/privacy`.

## Maps

Google Maps (`google_maps_flutter`) since November 2026. The Maps keys are dedicated keys and are not the Firebase auto-created ones:
- Android: `android/maps.properties`, passed to the manifest as `mapsApiKey`.
- iOS: `ios/Flutter/Secrets.xcconfig`, read into `Info.plist` as `GMSApiKey` and then by `AppDelegate`.

A fresh clone needs both files recreated by hand. The road route for tracking is built by the backend on the Routes API.

## Tests

- **Main file:** `test/widget_test.dart`. Its `_pumpApp` injects fakes such as `_FakeVoice` and `_RecordingSupport`.
- **Pumping:** use `_pumpFrames` / `_pumpLive`, never `pumpAndSettle`. The app has animations that never end.
- **Taps:** call `pump()` before tapping `support-send`, because the mic button turns into the send button only after text is entered.
- **Map markers:** `ui.Image` encoding never finishes under fake async, so markers need a fallback icon. `runAsync` breaks the GoogleMap platform view.
- **Checking the map:** read the polylines from `tester.widget<GoogleMap>(...).polylines`.
- **Golden screenshots:** temporary screenshot tests go between `// >>> TEMP SHOTS` markers and are always removed afterwards.

## iOS notes

- **Plugins:** most come through Swift Package Manager. `flutter_tts`, `flutter_secure_storage` and `google_maps_flutter_ios` need CocoaPods, and `Podfile.lock` is committed.
- **Permission text:** the microphone and speech permission texts in `Info.plist` cover both search and the support assistant. Keep them in step with how the app uses the microphone.

## Open items (as of 2026-12-20)

- **User:** rotate the old Maps key. If it is an app key, put the new key in both apps and rebuild before deleting the old one, or maps go blank on installed phones.
- **On a device:** on an iPhone, check that replies are read aloud with the silent switch on. On the Android phone with the white tracking map, run the logcat check first (`adb logcat | grep -i "Authorization\|Google Maps"`, with the key masked, since that log prints it). No phone was attached here.
- **Support handovers:** a handover on an ordinary "where is my order" after the backend's December 2026 timeout fix means the fix wasn't enough. Tell the backend.
- **Translations:** have a native speaker review the guessed voice strings, and the support strings `supportRepliesFast`, `supportTimedOutOffer`, `supportSettledAsk`, `supportSettledYes` and `supportSettledNo` in sat, brx, mni, ks, kok, doi, sa and mai.
- **Server speech (not built):** the contract for `POST /v1/speech/transcribe` and `/speak` is in `docs/API.md`. Both answer 503 until the backend sets a provider. They will give notice; the client, the privacy texts and the `Info.plist` texts then ship in one release. Until then the on-device mic stays, and `speech_enabled: false` never hides it.
- **Razorpay saved cards on top-ups:** `POST /v1/wallet/topups` now sends `customer_id` (null means no saved section). Before release, check in Razorpay test mode that `save: 1` shows the save-card consent, and tell the backend if it doesn't.
- **Support redesign:** built (December 2026), with the backend's design pass and the "Did that sort it out?" row. The push version of that question waits for the `support.notify` scope, after launch.
- **App-wide contrast:** buttons outside the support chat still put white text on `greenDeep` (4.37:1). Move them to `greenInk`. The rider app likely has the same problem.
