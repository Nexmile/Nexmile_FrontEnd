 # Nexmile — APIs the app calls

Every network call the customer app makes, and the screen that makes it.

**Base URL** `https://api.nexmile.in/api`
Overridable at build time without touching source:

```bash
flutter run --dart-define=NEXMILE_API_BASE_URL=http://10.0.2.2:8000/api
```

Defined in [app_config.dart](../lib/core/config/app_config.dart). `10.0.2.2` is how the Android
emulator reaches the host machine; on a physical device use the machine's LAN address.

**Every request carries** `Accept: application/json` — without it the API answers HTML on an error
and the decoder gets a login page instead of a payload. Requests with a body add
`Content-Type: application/json`, and authenticated ones add `Authorization: Bearer <token>`.
All of this is centralised in [api_client.dart](../lib/core/network/api_client.dart).

**Totals: 28 endpoints**, 27 of them in active use — 6 auth and profile (one unused, noted below),
6 address, 4 restaurants, 6 cart, 6 checkout and orders.

---

## 1. Authentication

Customer auth is OTP only. There is no registration, password or password-reset endpoint —
the account is created by the server on the first successful code verification.

| Method | Path | Called from | Notes |
|---|---|---|---|
| `POST` | `/v1/auth/otp/request` | [login_screen.dart](../lib/features/auth/presentation/login_screen.dart) | Body carries **either** `email` **or** `phone`, never both. Returns `resend_after` for the cooldown, and `debug_code` outside production. |
| `POST` | `/v1/auth/otp/verify` | [otp_verification_screen.dart](../lib/features/auth/presentation/otp_verification_screen.dart) | Same identifier plus `code` and `device_name`. Returns the token pair and the user. |
| `POST` | `/v1/auth/refresh` | [api_client.dart](../lib/core/network/api_client.dart) | Fired automatically on a 401. Concurrent 401s share one refresh, and one failure drops the session rather than looping. |
| `POST` | `/v1/auth/logout` | [profile_screen.dart](../lib/features/profile/profile_screen.dart) | The local session is cleared whether or not this succeeds — a signed-out customer must not stay signed in because the network was down. |
| `GET` | `/v1/profile` | [home_tab.dart](../lib/features/catalogue/presentation/home_tab.dart), [profile_screen.dart](../lib/features/profile/profile_screen.dart) | Once when the storefront first loads, and each time the profile opens. The saved copy renders first, without a photo: `avatar_url` is never stored with the session, so the photo always comes from the latest answer. Does not re-register the device. |
| `GET` | `/v1/auth/me` | — | **Built but not called by any screen.** `/v1/profile` returns the same customer with more fields, so the profile screen uses that instead. Kept because the refresh path may want a cheap identity check. |
| `POST` | `/v1/devices` | [device_registrar.dart](../lib/core/push/device_registrar.dart) | Push registration: after sign-in, on every token rotation, and once at launch on a restored session. Idempotent. The payload shape is assumed, not confirmed — see [PUSH-SETUP.md](PUSH-SETUP.md). |
| `DELETE` | `/v1/devices` | [device_registrar.dart](../lib/core/push/device_registrar.dart) | Runs on sign-out **before** the session is cleared; afterwards it can only 401. Failures are swallowed — an orphaned device row is the server's to reap, and the customer is signed out either way. |

### Rate limits worth knowing
Codes are capped at 5 per hour per identifier, 60 seconds apart, and five wrong attempts burn a
code. A `429` surfaces as "Too many attempts"; a `403` means the account is suspended.

### Deleting the account (live, December 2026)
[account_closure_sheet.dart](../lib/features/profile/account_closure_sheet.dart), opened from the
profile. The rider app uses the same two calls. Google Play needs the deletion page
`https://nexmile.in/delete-account` and the privacy policy `https://nexmile.in/privacy`.

| Method | Path | Used for |
|---|---|---|
| `GET` | `/v1/profile/closure` | Asked before the button is offered. Returns `can_close`, `blockers` (each a `code` such as `ORDER_IN_HAND`, `PAYOUT_OWED` or `STOREFRONT_OPEN`, and a `message`), `forfeited_wallet_balance`, and `retained` (sentences). Blocker messages are shown exactly as sent, because they carry amounts only the server knows. |
| `DELETE` | `/v1/profile` | Only after the customer confirms. A forfeited wallet balance must be ticked as accepted first, on the screen that asks. A refusal (`409` for an order in hand or money owed, `422` for a merchant whose shop is open) is shown in the server's words, and the account and its push registration stay as they were. Success revokes every session and answers `{"message", "forfeited_wallet_balance"}`. |

The wallet balance never blocks closing: the wallet is closed-loop and can't be paid out. Every
refusal is temporary.

### Sign-in by SMS (live on the server, December 2026)
The sign-in field asks for a mobile number first; "Use email instead" switches it. The code goes
by SMS through MSG91 on the server. The MSG91 key is a server credential and never belongs in the
app.
- **Phone format:** `phone` must match `^[6-9]\d{9}$`. `LoginIdentifier` strips `+91`, a 12-digit
  `91…`, spaces, dashes and a leading `0`, so the screen can accept a pasted number. The response's
  `channel` is `sms`.
- **Limits:** 6-digit code; 5-minute lifetime (`expires_in`); 5 wrong attempts; `resend_after`
  (60 s) drives the countdown; 5 codes per number per hour; 20 requests per IP per hour.
- **A new code kills the old one,** so after a resend the app says to use the newest message.
- **Dead codes:** the 5th wrong attempt consumes the code, so the correct one stops working too.
  The OTP screen counts wrong tries and the code's age, and then says "That code has expired.
  Request a new one." rather than "wrong code".
- **Separate accounts:** email and phone accounts are separate on the server. A customer who has
  only used email gets a new, empty account by signing in with their phone. The backend can merge
  named accounts on request.

---

## 2. Address book

Delivery is limited to 1 km, so latitude and longitude are mandatory on every write and the
map-pin step is not skippable. All six endpoints are used, plus one new one for the door photo.

| Method | Path | Called from | Notes |
|---|---|---|---|
| `GET` | `/v1/addresses` | [address_book_screen.dart](../lib/features/address/presentation/address_book_screen.dart) | Also read by the cart, so checkout has an address to offer. |
| `GET` | `/v1/addresses/{id}` | [address_controller.dart](../lib/features/address/state/address_controller.dart) | Single re-read after a delete promotes a new default. |
| `POST` | `/v1/addresses` | [address_map_screen.dart](../lib/features/address/presentation/address_map_screen.dart) | Coordinates are sent as numbers, not strings. Empty optional fields are dropped rather than sent blank. `line1` is what the customer types (flat, floor, house number); `line2`, `landmark`, `city`, `state` and `pincode` come from the pin's reverse geocode. `contact_name` and `contact_phone` are the receiver: the customer themselves by default, or someone else. A new address is sent with `is_default: true`, because it is where the customer just chose to deliver. |
| `PATCH` | `/v1/addresses/{id}` | [address_map_screen.dart](../lib/features/address/presentation/address_map_screen.dart) | Same payload, used when correcting a saved address. |
| `DELETE` | `/v1/addresses/{id}` | [address_book_screen.dart](../lib/features/address/presentation/address_book_screen.dart) | When the deleted one was the default, the list is re-read — the server promotes another and the app must not be left with none. |
| `POST` | `/v1/addresses/{id}/default` | [address_book_screen.dart](../lib/features/address/presentation/address_book_screen.dart) | The default is what `GET /v1/restaurants` is anchored on. Picking a saved address in "Select a location" calls this. |
| `POST` | `/v1/addresses/{id}/photo` | [address_map_screen.dart](../lib/features/address/presentation/address_map_screen.dart), [address_book_screen.dart](../lib/features/address/presentation/address_book_screen.dart) | `multipart/form-data`, one file in field `photo`: jpg, jpeg, png or webp, up to 4 MB (the app sends at most 1600 px a side, usually 150–500 KB). **Must send `Accept: application/json`**, or a failed validation is a 302 redirect instead of a `422` with `errors.photo`; `ApiClient.upload` does. Answers with the address, `photo_url` filled in. A second upload replaces the first. Sent after the address saves; if it fails, the address stays saved and the customer is told the photo did not upload. |
| `DELETE` | `/v1/addresses/{id}/photo` | [address_book_screen.dart](../lib/features/address/presentation/address_book_screen.dart), [address_map_screen.dart](../lib/features/address/presentation/address_map_screen.dart) | Takes the photo off. Answers with the address, `photo_url` null. From a saved card's camera button, or "Remove" while editing (sent on save). |

Every address resource carries `photo_url`, null when there is none. It is a signed link that
**lasts 3 hours** (dish photos last 24), on purpose: with the coordinates beside it, it says
where someone lives. Never store the URL; refetch the address or the order for a fresh one.
`contact_name` and `contact_phone` are validated server-side with `^[6-9]\d{9}$`, the same rule
the app uses, and are snapshotted onto each order.

"Use current location" on "Select a location" saves nothing: the storefront queries
`GET /v1/restaurants` by `latitude`/`longitude` instead of `address_id`, and checkout asks
for a saved address before an order can be placed.

**Address search** calls Google Places (New) directly from the app, not through this API:
`POST https://places.googleapis.com/v1/places:autocomplete` while typing, then
`GET https://places.googleapis.com/v1/places/{placeId}` for the one picked, under one
session token so a search is billed once. It uses the app's own Maps key, read at run time
from the native config, so **Places API (New)** must be enabled in Google Cloud and allowed
on the Android and iOS Maps keys. Without it the app falls back to the phone's own geocoder.

A `422` here comes back as `errors.<field>[0]` and is shown under the field that caused it,
verbatim — the server's wording is more accurate than anything the app could invent.

---

## 3. Restaurants

| Method | Path | Called from | Notes |
|---|---|---|---|
| `GET` | `/v1/restaurants` | [home_tab.dart](../lib/features/catalogue/presentation/home_tab.dart), [search_tab.dart](../lib/features/catalogue/presentation/search_tab.dart) | Query: `address_id` **or** `latitude`+`longitude`, plus optional `search` and `service_category`. The saved address wins — the API knows that pin better than a fresh GPS read, and it is the one checkout validates the 1 km radius against. |
| `GET` | `/v1/restaurants/deals` | [home_tab.dart](../lib/features/catalogue/presentation/home_tab.dart) | Food Rescue: surplus food, discounted, time-limited. A failure here is swallowed — deals are a nice-to-have and must not take the restaurant list down with them. |
| `GET` | `/v1/restaurants/{id}` | [restaurant_screen.dart](../lib/features/catalogue/presentation/restaurant_screen.dart) | `distance_metres` is absent when fetched directly, so no distance is shown rather than "0.0 km". Carries `photos` (up to eight, merchant order, signed URLs) — storefront only, so a list of twenty shops does not ship a hundred and sixty signed URLs. `banner_url` stays the hero and leads the carousel. |
| `GET` | `/v1/restaurants/{id}/menu` | [restaurant_screen.dart](../lib/features/catalogue/presentation/restaurant_screen.dart) | Returns `menu` (categories) **and** a separate `uncategorised` bucket. Both are rendered — a shop that never made categories would otherwise look empty. Menu items carry `rating` / `rating_count`, null until three people have rated; the badge is hidden on null rather than shown as zero. Menu search, filters (Veg / Egg / Non-veg, Rated 4.0+, Offers) and sorting all run on the device over this one response, so they need no endpoint. `is_bestseller` (boolean) marks a restaurant's top 5 dishes by quantity sold, recomputed nightly from delivered orders; a dish needs 5 units sold in 30 days to qualify, so a new restaurant or city returns every dish `false`. That is correct: the badge and the Bestseller chip simply stay hidden until some dish qualifies. |
| `GET` | `/v1/restaurants/{id}/reviews` | [reviews_screen.dart](../lib/features/catalogue/presentation/reviews_screen.dart) | Newest first, paginated. `meta` carries `rating`, `rating_count` and a per-star `breakdown` for the histogram. `?with_comment=1` hides ratings with no words. **Never cached** — moderation can take a review down between two reads, so the screen always starts again at page one. |

`is_open` gates ordering. When it is false, `within_operating_hours` says *why*: inside its hours
means "not taking orders", outside means "closed right now". Only one of those is worth waiting for.

---

## 4. Cart

Carts live on the server, one per restaurant, so an unfinished basket survives a reinstall and the
app never has to enforce a single-restaurant rule itself.

| Method | Path | Called from | Notes |
|---|---|---|---|
| `GET` | `/v1/restaurants/{id}/cart` | [cart_screen.dart](../lib/features/catalogue/presentation/cart_screen.dart), [restaurant_screen.dart](../lib/features/catalogue/presentation/restaurant_screen.dart) | A `404` means "no basket yet" and is not surfaced as an error. |
| `POST` | `/v1/restaurants/{id}/cart/items` | [customise_sheet.dart](../lib/features/catalogue/presentation/widgets/customise_sheet.dart) | `menu_item_id`, `quantity`, `option_ids`, `notes`. A dish with a required option group goes through the sheet first, so the 422 never happens. |
| `PATCH` | `/v1/restaurants/{id}/cart/items/{itemId}` | [cart_screen.dart](../lib/features/catalogue/presentation/cart_screen.dart) | The id is the **cart-item** id, not the menu-item id. Quantity `0` removes the line, so the minus button needs no special case. |
| `DELETE` | `/v1/restaurants/{id}/cart/items/{itemId}` | [cart_screen.dart](../lib/features/catalogue/presentation/cart_screen.dart) | Used to drop sold-out lines in one go. |
| `DELETE` | `/v1/restaurants/{id}/cart` | [cart_screen.dart](../lib/features/catalogue/presentation/cart_screen.dart) | "Clear cart". |
| `GET` | `/v1/carts` | [app_shell.dart](../lib/features/shell/app_shell.dart) | Every restaurant with an unfinished basket. Powers the "you left something at ___" bar above the navigation bar. |
| `POST` | `/v1/restaurants/{id}/cart/coupon` | [cart_screen.dart](../lib/features/catalogue/presentation/cart_screen.dart) | Body `{"code": "WELCOME50"}`, sent in capitals. Answers with the full cart: `totals.discount_total` filled in and an `applied_coupon` block (the app needs only its `code`; `title` and a discount amount are shown when present). A refusal is `422` under `errors.code`, shown under the field word for word. The coupon lives on the cart, so the bill shows the saving before checkout. |
| `DELETE` | `/v1/restaurants/{id}/cart/coupon` | [cart_screen.dart](../lib/features/catalogue/presentation/cart_screen.dart) | Takes it off. Answers with the full cart. |

Every mutation returns the whole cart, so app state is **replaced** from the response rather than
patched locally. Totals, the minimum, sold-out lines and `can_checkout` are all the server's answer;
recomputing any of them on the client would only drift.

---

## 5. Checkout and orders

| Method | Path | Called from | Notes |
|---|---|---|---|
| `POST` | `/v1/restaurants/{id}/cart/checkout` | [cart_screen.dart](../lib/features/catalogue/presentation/cart_screen.dart) | `fulfilment_type` (`delivery`/`pickup`), `payment_method` (`cod`, or `wallet` when the balance covers it all), `use_wallet`, `address_id` on delivery only, optional `note` (whole order, up to 500 characters). `delivery_instructions`: codes `leave_at_door`, `no_bell`, `no_call`, `leave_with_security`, `pet_at_home` (at most five, [delivery_instruction.dart](../lib/features/catalogue/data/delivery_instruction.dart)), delivery only, seen by the rider alone after accepting. `no_cutlery: true`, seen by the restaurant alone, kept on pickup. Both are echoed on the order and shown on the order screen. A `422` under `delivery_instructions` is a developer message (a code this server build does not know), never shown: the app places the order again without the chips. |
| `GET` | `/v1/orders` | [orders_tab.dart](../lib/features/catalogue/presentation/orders_tab.dart) | Optional `active=1`. In-flight orders are lifted above finished ones. |
| `GET` | `/v1/orders/{id}` | [order_status_screen.dart](../lib/features/catalogue/presentation/order_status_screen.dart) | Full order: items, timeline, bill, pickup code. Also the two fixed ends of the journey — `delivery_address.latitude/longitude` and `restaurant.latitude/longitude` — which the tracking map draws as the home and shop pins. **Either can be null** (a merchant who never set a location, an address saved before coordinates were required) and the map draws what it has. Never geocoded from the address text: it costs per call and puts narrow streets on the wrong side. |
| `GET` | `/v1/orders/{id}/track` | [order_status_screen.dart](../lib/features/catalogue/presentation/order_status_screen.dart) | Small and cheap, polled every 8 seconds while in flight. Polling stops the moment the order finishes, so a delivered order does not keep a timer alive. Carries the rider's name, phone and live position. `route` is an encoded road polyline or null (never a two-point line), and `route_starts_at` says what it joins: `restaurant` before pickup (the food's journey to the customer, drawn whole with the rider placed beside it) or `rider` after (the rider's own road, used only while they are within 150 m of it). `next_stop` (`restaurant` / `customer`) is what the dotted line points at and what "N km away" is measured to; an older server without it is read from the status. `dispatch_status` (`searching`, `no_rider_found`, …) and `dispatch_label` (the server's sentence; a value shaped like a translation key, `portal.dispatch.…`, is dropped for our own words) are read here, over the order's copy; the order sends the same two fields. `no_rider_found` gets its own look on both screens (no spinner, a support icon, the server's label or our own sentence). If `/track` leaves them out, the order (`GET /v1/orders/{id}`) is read again every fourth poll (about 32 s), only while it says the search is on and no rider is named. The camera fits the pins it has (`restaurant`, `destination`, and the rider once there is one), never tighter than about 330 m a side, so a kitchen and a door 140 m apart show with their street around them ([rider_map.dart](../lib/features/catalogue/presentation/widgets/rider_map.dart) `framingBounds`). It goes wherever the coordinates are: the seeded test orders are in Chennai. |
| `POST` | `/v1/orders/{id}/cancel` | [order_status_screen.dart](../lib/features/catalogue/presentation/order_status_screen.dart) | Body: `reason`. Only allowed while the order is `placed`; after that the API returns 422, so the button is hidden rather than left to fail. |
| `POST` | `/v1/orders/{id}/review` | [rate_order_screen.dart](../lib/features/catalogue/presentation/rate_order_screen.dart) | `rating` (required), optional `comment`, and an optional `dishes` object keyed by **menu item** id. Only dishes the customer actually rated are sent — an untouched dish is not a one-star dish. Each order line carries `menu_item_id`; a line without one (an old order) offers no stars rather than being rated against whichever dish shares that number. |
| `GET` | `/v1/orders/{id}/invoice` | [order_status_screen.dart](../lib/features/catalogue/presentation/order_status_screen.dart) | The one non-JSON call: a printable HTML tax invoice, opened in the browser rather than parsed. |

Everything is re-checked server-side at checkout — availability, opening hours, the 1 km radius,
the minimum — so a `422` is expected even when the cart looked fine a moment earlier. Whatever
comes back in `errors.<field>[0]` is shown to the customer word for word.

Order status is read from `status`, but the **label** shown on screen is the server's
`status_label`. The server knows about statuses this build may not; an unrecognised one decodes to
`unknown` and renders neutrally instead of crashing.

---

### Home and tracking extras (built server-side, deploying)

From the backend's November 2026 reply. Each is read already and hidden until sent, so it lights up
with no app release:

- `offers` on every restaurant in `GET /v1/restaurants` and `GET /v1/home` is **already live**:
  `[{label, type}]`, first one shown. Labels arrive translated, so they are printed as sent, never
  templated. `type` is `food_rescue` or `free_delivery` today (coupons will add one).
- `eta_min_minutes` / `eta_max_minutes` on each restaurant in both lists: cooking plus the ride, never
  under 15, the same speed figure the tracking countdown uses. The card shows "25–30 min".
  **Absent** (not null) on `GET /v1/restaurants/{id}`, which has no customer position, so the
  restaurant page reuses the window from the card it was opened from, and otherwise falls back to
  `avg_prep_time_minutes`.
- `POST /v1/orders/{id}/reorder` ([reorder_flow.dart](../lib/features/catalogue/presentation/reorder_flow.dart)):
  answers with the cart (same shape as `GET .../cart`) plus `skipped: [{name}]`. It **replaces** that
  restaurant's basket, so the app asks first when the basket has dishes in it, waits behind a spinner
  (never optimistic), opens the cart, and names what was left out. Offered on the home "Order again"
  row, on delivered orders in the Orders tab and on a delivered order's screen.
- `rider.rating` (with `rating_count`) in `GET /v1/orders/{id}/track`: null until enough ratings, and
  the badge is hidden on null. `rider.photo_url` is always null for now, by design (who takes it,
  whether a rider can decline, what happens when they leave are unanswered), so the card shows the
  rider's initial.
- `restaurant.id` on each order in `GET /v1/orders` lets "Order again" open the restaurant.
- `menu_item_id` is on every order line, and `item_option_id` on every option (null once that choice
  is removed). The app uses the reorder endpoint rather than rebuilding a cart from these.

---

### Home cards and history (live, November 2026)

- `featured_dish: {id, name, price, is_veg}` on each restaurant in `GET /v1/restaurants` and
  `GET /v1/home`: always a bestseller, never sold out, and absent for most shops, so the card works
  without it. Shown on the photo ("Non Veg Loaded · ₹202"); `id` is unused for now.
- `photos`: up to 3 on lists, in the merchant's order, the same shape as `GET /v1/restaurants/{id}`
  (which still sends the whole carousel). Two or more make the card's photo swipeable.
- `restaurant.area` and `restaurant.logo_url` on each order in `GET /v1/orders`: the history card's
  second line and picture. `logo_url` is null for most shops today, so the placeholder stays.

Every photo link here is signed for a day. The app caches the picture, keyed on the link without its
signature ([image_disk_cache.dart](../lib/core/network/image_disk_cache.dart)), never the link; a
stale link answers `403` and the card shows its fallback until the list is fetched again.

The backend is moving customer-facing photos to a public bucket behind CloudFront (told 15 December
2026; it will name the day): short, stable links with no signature, in the same `image_url` fields.
Nothing in the app changes, as the cache key is then simply the link. Image links are opaque: they
are requested exactly as sent, never rebuilt, and never stored on the phone to reuse later.

### Ratings (live, November 2026)

The rating screen ([rate_order_screen.dart](../lib/features/catalogue/presentation/rate_order_screen.dart))
rates the delivery, the food and restaurant, and single dishes, in one call to
`POST /v1/orders/{id}/review`:

```json
{
  "rating": 4,
  "comment": "Biryani was great",
  "dishes": {"41": 5, "44": 3},
  "tags": ["tasty", "good_packaging"],
  "rider": {"rating": 5, "tags": ["on_time"], "comment": "Thanks!"}
}
```

- `rating` (the food and restaurant, 1–5) is the only required field. `rider` is never sent for a
  pickup; its `comment` and `tags` are private by design, never public anywhere.
- The window is **7 days**, one review per order. Refusals about the order (not delivered, already
  reviewed, past the window) are `422` with a message in `errors` written for the customer; the app
  shows it verbatim.
- Refusals under `tags`/`tags.*` and `rider.tags`/`rider.tags.*` are developer messages naming codes
  the server does not know, so they are never shown. The app sends only codes from its own lists,
  each under its own subject, and if one is refused anyway it sends the review again without
  `tags` or `rider.tags`, keeping the stars, the dishes and both comments
  ([storefront_repository.dart](../lib/features/catalogue/data/storefront_repository.dart)).
- Tags are checked by subject, not sentiment: a delivery code sent as a food tag is a `422`, but any
  food code is accepted at any star count. The app offers praise for 4–5 stars and issues for 1–3.
  Codes live in [review_tags.dart](../lib/features/catalogue/data/review_tags.dart); all 24 are
  accepted.
- On each order: `review` (null or `{rating, rider_rating}`), `can_review`, and
  `rider: {name, photo_url}`. `can_review` uses the endpoint's own rule, so the rating prompts
  (order screen, history cards, home) only show when the server would accept. `photo_url` stays null:
  riders have no photo, and an identity document is never served as an avatar.
- Food tags are public on `GET /v1/restaurants/{id}/reviews`, shown as chips under each review
  (codes this build cannot name are left out).
- `order.review_requested` push about 45 minutes after delivery, with `order_id`, skipped if already
  rated. It opens the order, where the rating card is.
- Before `review` reached the app, a rated order was remembered on the phone
  ([rated_orders.dart](../lib/features/catalogue/state/rated_orders.dart)); the server's `review`
  wins whenever it is sent.
- Not built server-side: an alert to the operations team on `asked_extra_money` or `rude`. Both are
  stored against the rider; nothing reaches a person yet.

---

## 6. Profile page extras

The profile page (top-right avatar on the storefront, or the Profile tab) also uses calls that
already exist: `GET`/`PATCH /v1/profile`, the wallet, `GET /v1/favourites`, the devices list and
account deletion. The ones below were asked of the backend in November 2026. Until each one is
live the app treats a `404` as "nothing yet", so the page still works.

State as of the backend's November 2026 reply: **preferences** and **feedback** are built and go
live with the next deploy. **Coupons** and **app config** wait on business decisions (who creates
coupons and who funds the discount; the real support numbers, hours and FAQ text). **Safety reports**
are not built, on purpose: nothing can reach a person yet (no SMS gateway), so the app has no report
button at all and the safety screen is "Call 112" first, then the Nexmile line.

| Method | Path | Called from | Notes |
|---|---|---|---|
| `GET` | `/v1/profile/preferences` | [account_controller.dart](../lib/features/account/state/account_controller.dart) | `data: {veg_mode, promotional_notifications}`, both booleans. Read when the storefront first loads and when the profile opens, so veg mode set on one phone follows the customer to another. |
| `PATCH` | `/v1/profile/preferences` | [profile_screen.dart](../lib/features/profile/profile_screen.dart), [account_sheets.dart](../lib/features/account/presentation/account_sheets.dart) | Sends only the field that changed; answers with both. Shown at once and put back if refused. A `404` keeps the choice on the phone alone. Marketing pushes should skip anyone with `promotional_notifications: false`; order updates always go. |
| `GET` | `/v1/coupons` | [account_screens.dart](../lib/features/account/presentation/account_screens.dart) | `data: [...]`, only coupons this customer can use now. Each: `id`, `code`, `title`, `description`, `discount_type` (`flat` or `percent`), `discount_value`, `max_discount`, `min_order_value`, `valid_until` (ISO 8601), `restaurant` (`{id, name}`, or null for every restaurant), `terms` (list of strings). A coupon without a `code` is skipped. The profile tile shows how many. |
| `GET` | `/v1/app/config` | [account_screens.dart](../lib/features/account/presentation/account_screens.dart), [account_sheets.dart](../lib/features/account/presentation/account_sheets.dart) | `data: {support_phone, support_whatsapp, support_email, safety_phone, support_hours, terms_url, privacy_url, faqs: [{question, answer}]}`. Every field may be null; a missing one hides its button. Phones are digits only, WhatsApp with the country code (`91…`). |
| `POST` | `/v1/feedback` | [account_sheets.dart](../lib/features/account/presentation/account_sheets.dart) | `rating` (1–5, required), `message` (up to 1000 characters, may be empty), `platform` (`android`/`ios`, optional), `app_version` (such as `1.4.0 (12)`, optional). Answers `201`. Read at `/admin/feedback`, filterable by build. |

Veg mode is the saved default for the storefront's "Pure veg" filter, and opens every menu on its
veg dishes. The customer can still switch either off for the visit. With the filter on, the app sends
`veg_only=1` to both `GET /v1/restaurants` and `GET /v1/home`. The home filters its restaurant
sections (banners, cuisine tiles and collections stay, as merchandising) and echoes
`meta.veg_only: true`; the curated home is kept only when that echo comes back, so a server that
ignored the flag falls back to the plain veg list rather than showing non-veg restaurants.

---

## Wallet

Screen: [wallet_screen.dart](../lib/features/wallet/presentation/wallet_screen.dart) and
[wallet_widgets.dart](../lib/features/wallet/presentation/wallet_widgets.dart); state:
[wallet_controller.dart](../lib/features/wallet/state/wallet_controller.dart).

| Method | Path | Used for |
|---|---|---|
| `GET` | `/v1/wallet` | `balance` and the latest 50 `transactions`, newest first: `id`, `type` (`topup`, `order_payment`, `refund`), `amount`, `direction`, `description`, `order_number`, `created_at`. Read on open and on pull. |
| `POST` | `/v1/wallet/topups` | `{"amount": 500}` (₹10 to ₹10,000; a 422 outside that, or past the ₹10,000 balance ceiling, is shown in the server's words). Answers with the Razorpay `razorpay_order_id`, the public `razorpay_key_id`, `amount_paise`, `currency`, and `customer_id` (live on production since December 2026; null when the gateway can't hold a customer). When present it is passed to the sheet with `save: 1`, so saved cards show and a new one can be saved there; null opens the sheet without its saved section, which is not an error. The secret never reaches the app. **Before release:** confirm in test mode that the sheet asks consent before saving a card with `save: 1`; the backend added no consent step of its own on that understanding. |
| `POST` | `/v1/wallet/topups/{id}/verify` | The three `razorpay_*` fields from checkout. The server checks the signature and credits the wallet once, however often it is called; the app moves the balance only on this answer. If it never arrives (a dropped connection after paying), the Razorpay webhook credits it and the app re-reads the wallet and says the payment is being confirmed. |

The app also reads, when sent, on each transaction: `status` (`success` / `pending` / `failed`;
missing means success, since the ledger holds settled money), `payment_method` or `method` (`upi`,
`card`, `netbanking`…), a gateway `reference` (or `razorpay_payment_id`), and `balance_after`; and
`updated_at` on the wallet. Without them the app shows what it can truthfully derive: top-ups as
"Online payment", order payments as "Nexmile Wallet", refunds as "Refund to wallet", every entry
as successful, and "Updated" as the time the balance was last read.

Filters (all / money added / money spent), search and the date range run on the phone over those
50 entries. Not yet possible without the server: older history (needs a paged
`GET /v1/wallet/transactions?page=`), and a downloadable PDF receipt (the app shares a text receipt
built from the transaction instead).

## Payment settings (December 2026)

[payment_settings_screen.dart](../lib/features/wallet/presentation/payment_settings_screen.dart), from the
profile; the calls are on `WalletRepository`. The backend's own document is `docs/PAYMENTS.md` in its
repo.

| Method | Path | Used for |
|---|---|---|
| `GET` | `/v1/payment-methods` | On every open of the screen, and once per run by the cart for the default. `saved_cards_available: false` is a cash-only deployment (every one until the Razorpay live keys are in): the saved-cards section is not drawn at all. `saved_cards_reachable: false` means Razorpay could not be asked, so the empty list is unknown, not empty: the screen offers a retry. Each card: `id` (`token_...`), `last4`, `network`, `issuer`, `type`, `expiry_month`, `expiry_year`. |
| `PUT` | `/v1/payment-methods/default` | `{"default_payment_method": "cod"}`. Only `cod` and `wallet` are offered, because those are the only ways checkout pays an order; card, UPI and netbanking are top-up only. Shown at once and put back on a 422. The server also takes `null` to clear it, which the app does not use. |
| `DELETE` | `/v1/payment-methods/{token_id}` | After a confirm. A `404` (nothing to remove) counts as done. |

- **The default at checkout:** a default of `cod` starts the cart's wallet toggle off; anything else
  leaves it on, as before. The customer's own pick in "Pay using" wins.
- **No "add card":** by RBI rules only the issuer and network hold card data. A card is saved inside the
  Razorpay sheet, with consent, while paying. No card number, expiry or CVV is ever sent to the API.
- **Not built, on purpose:** saved rows for UPI apps, Amazon Pay, Mobikwik, LazyPay or netbanking
  (the sheet offers those from the phone), and "pay on delivery if online payment fails".
- **Not used yet:** `POST /v1/orders/{id}/payment` now carries `customer_id`, but the app does not
  pay orders online; orders are cash on delivery or wallet.

## Tips for the delivery partner (app ready, waiting on the server)

Card: [tip_card.dart](../lib/features/catalogue/presentation/widgets/tracking/tip_card.dart), on the
tracking sheet and on the order screen; state:
[orders_controller.dart](../lib/features/catalogue/state/orders_controller.dart). The card appears
only when the server sends `tip`, so tipping goes live from the server without an app release.

`tip` on `GET /v1/orders/{id}` and on every `GET /v1/orders/{id}/track`:

```json
"tip": {
  "amount": 0,              // rupees tipped; 0 with no tip
  "status": "none",         // none | paid | refunded (order cancelled, tip back in the wallet)
  "can_tip": true,          // may the customer add one now? false once paid, on a cancelled
                            // or pickup order, and after the window closes
  "presets": [15, 20, 30],  // up to three one-tap amounts
  "min": 10,                // limits for a typed amount
  "max": 500
}
```

| Method | Path | Used for |
|---|---|---|
| `POST` | `/v1/orders/{id}/tip` | `{"amount": 20, "payment_method": "wallet", "client_id": "<uuid>"}`. Whole rupees, paid from the wallet, one tip per order. `client_id` is made per tap and sent again unchanged on a retry, so the server must pay it once. Answers `{"data": {"tip": {…as above…}, "wallet": {"balance": 100.0}}}`. A refusal (already tipped, window closed, not enough in the wallet, out of limits) is a 422 or 409 with a `message` the app shows as it is. |

When the wallet is short, the app first adds the difference (at least ₹10) through the usual
`/v1/wallet/topups` flow, then calls `/tip`. There is no separate Razorpay order for a tip.

**Backend review (2026-12-09), not yet built server-side:**
- **Accepted as written,** with two changes:
  - the duplicate-payment key is `(order_id, client_id)`, which needs no app change;
  - `can_tip` is about eligibility only and stays true with an empty wallet, which the app handles by topping up first.
- **Open legal question:** the wallet is a closed-loop prepaid balance. A tip paid out to the rider's bank turns wallet money into cash, so an accountant has to approve it, along with GST and TDS.
- **Fallback:** if the accountant says no, `/tip` may instead return a Razorpay payment step. The app therefore never assumes a tip is paid in one call: it thanks the customer only when the answer's `tip.status` is `paid`. Otherwise it re-reads tracking and shows whatever the server says.

## Chat with the delivery partner (live on production since 2026-12-08)

Screen: [rider_chat_screen.dart](../lib/features/rider_chat/presentation/rider_chat_screen.dart);
state: [rider_chat_controller.dart](../lib/features/rider_chat/state/rider_chat_controller.dart).
Text and quick replies. The rider app has the same chat under `/v1/rider/orders/{id}/chat/…`.

`chat` on every `GET /v1/orders/{id}/track`: `{"enabled": true, "can_send": true, "unread": 2}`.
Without it the tracking screen's Message button opens the phone's own SMS app, as before.

| Method | Path | Used for |
|---|---|---|
| `GET` | `/v1/orders/{id}/chat/messages?after_id=` | The thread, oldest first; with `after_id`, only what is newer. Polled every 4 s while the chat is open, never otherwise. Reading marks the partner's messages read. `meta`: `can_send`, `read_up_to_id` (the newest of the customer's messages the partner has read, for "Seen"), `rider` (`name`, `phone`) and `restaurant_name`, so a chat opened from a notification can name everyone. |
| `POST` | `/v1/orders/{id}/chat/messages` | `{"body": "…", "client_id": "<uuid>", "quick_reply": "leave_at_door"}` (`quick_reply` only for a quick reply). Up to 500 characters. `client_id` is sent again unchanged on a retry, so it must be stored once. Answers with the saved message. `409` means the chat has closed; a `422` is shown in the server's words. |

A message: `id`, `client_id`, `sender` (`customer` / `rider` / `system`), `body`, `quick_reply`
(or null), `created_at`. A quick reply carries its code as well as the sender's words, and each app
shows a code it knows in its own language. Customer codes: `leave_at_door`, `call_on_arrival`,
`coming_down`, `wait_few_minutes`. Rider codes: `on_my_way`, `at_restaurant`, `arrived`, `traffic`,
`cant_find`, `come_to_gate`.

Push: `{"type": "order.chat", "order_id": "…"}` with a visible notification, worded by the server
in the reader's language for a quick reply; a tap opens the chat.

Details as deployed (the backend's full contract is `docs/ORDER_CHAT.md` in the backend repo):
- `chat` is on the tracking response and on the rider's orders, and reports `enabled: false`
  until a rider is assigned.
- **Contact name:** the rider endpoint names the person receiving the order as `meta.contact`
  (`name`, `phone`), the same person as the delivery card's contact, who isn't always the account
  holder. The rider app also accepts the older `meta.customer`.
- **System lines:** these carry `system_code` (`rider_changed` so far). The apps word known codes
  in the reader's language, and `body` is the English fallback.
- **Quick replies:** when `quick_reply` is set, the app shows the code's own wording and ignores
  `body`. An unknown code is refused by the server with a 422, and each side has its own set.
- **Timestamps:** `created_at` carries microseconds (`2026-12-08T13:39:00.000000Z`).
- **"Seen":** `read_up_to_id` is null until the other side has read something. The app then shows
  "Sent", never "unseen".
- **Notifications:** the server always pushes. The app leaves out the notification for the chat
  that is on screen and reads the thread at once instead (`core/push/open_chat.dart`; Android only,
  since iOS presents foreground banners itself).

## Promoted banners (live on the server, December 2026)

[promotions_repository.dart](../lib/features/catalogue/data/promotions_repository.dart);
the carousel is [home_sections.dart](../lib/features/catalogue/presentation/widgets/home_sections.dart).
The backend's own document is `docs/PROMOTIONS.md` in its repo.

- **Slots:**
  - `home_top`: `GET /v1/home` sends it as a `banner_top` section, drawn above everything;
  - `home_carousel`: the existing `banners` section;
  - `search`: built, above the results;
  - `category`: not yet built in the app.
- **No extra call on home:** home uses no promotions request; its banners come with `/v1/home`.
- **"Sponsored" label (required by law):** every banner carries `sponsored`. When it is true, the
  carousel draws a "Sponsored" tag on the image. Undisclosed paid placement breaks Indian
  advertising standards, so this tag is not optional.
- **A tap opens only what resolves** (`BannerAction.resolve` in
  [home_models.dart](../lib/features/catalogue/data/home_models.dart)): `restaurant` needs a numeric
  id, and `cuisine` has to be a slug on the home cuisine rail. `collection` and `url` have no screen
  yet. Anything else, an absent `action` included, draws the banner without a tap and counts no
  click. Live banners have arrived with the word `"none"` as their value, typed into the admin form.
  A cuisine banner adds that cuisine to the filters and never takes it off; in search it searches the
  cuisine's name.
- **`alt_text`:** live banners carry a bare `"-"`. Text with no letter or digit is not read out; the
  screen reader hears "Offers for you" instead, plus "Sponsored" on a paid one.
- **Count:** `/v1/home` sends up to 6 carousel banners (raised from 4 in December 2026, server
  config only); the carousel draws however many come.
- **Ids:** a `restaurant` action value is a merchant id, always digits (checked against the merchants
  table when the banner is made). A merchant deleted later can leave a stale id: it stays a silent
  no-op. `collection` exists server-side and is not built in the app.

| Method | Path | Used for |
|---|---|---|
| `GET` | `/v1/promotions?placement=search` (or `category&cuisine=biryani`) | Once per screen open. Same item shape as home banners: `id`, `image_url`, `alt_text`, `placement`, `sponsored`, `action`. Cached by the server for 60 s. |
| `POST` | `/v1/promotions/impressions` | `{"banner_ids": [12, 15]}`: the banners a screen actually drew, sent once per screen (10 s after the first appeared, or when the screen closes), at most 20 ids. |
| `POST` | `/v1/promotions/{banner}/click` | Fired as the destination opens, never instead of opening it. |

Both counts always answer 202. The app sends them without waiting, never retries and never shows
an error; an undercount is the intended failure. They are not billing.

## 7. Support chat (live)

The backend's contract is "Nexmile Support Bubble — Flutter Work Item" (and `docs/SUPPORT.md` in the
backend repository). **The endpoints are live on production**, and builds talk to them by default
([support_repository.dart](../lib/features/support/data/support_repository.dart)). The server's own
switch is `chat_enabled` in `/v1/app/config`. `--dart-define=NEXMILE_SUPPORT=demo` swaps in an
on-phone demo for showing the screens offline
([demo_support_repository.dart](../lib/features/support/data/demo_support_repository.dart)), with a
banner saying the answers are samples; `NEXMILE_SUPPORT=off` hides the chat.

| Method | Path | Used for |
|---|---|---|
| `GET` | `/v1/app/config` | No token. `{"data": {"support": {"phone", "email", "chat_enabled"}, "locales": […]}}` ([account_models.dart](../lib/features/account/data/account_models.dart), which still reads the older flat `support_phone` style). `phone` is null until a real number is set, and every call button hides on null. **`chat_enabled: false` is the chat's deliberate off switch: the bubble, "Need help?", the History menu item and "Chat with us" all hide** (not the same as `available: false`, which keeps the bubble for the phone number). Read at launch by the bubble. **`idle_prompt_seconds`** (live, 30 in December 2026) is how long a thread sits silent before the chat asks "Did that sort it out?" (below); missing, zero or not a number means never ask. The app keeps no number of its own. |
| `GET` | `/v1/support/entry` | Reads without creating a thread: a customer who never asked for help gets `unread: 0, has_open_thread: false, available: true`. The home bubble: `label` (server wording), `unread` (badge), `available` (false when the platform cannot be reached: the bubble still shows, and the chat leads with a person and the phone number). |
| `POST` | `/v1/support/conversations` | `order_id` (optional) and `language`. Answers with the open thread if there is one; a different `order_id` moves that thread to the new order, with a system line saying so. **Marks the thread read**, so opening the chat is one call and clears the badge. |
| `GET` | `/v1/support/conversations/{id}` | The thread and `pending_reply`, which brings back the typing indicator after an app restart. Fetching it marks it read. |
| `GET` | `/v1/support/conversations/{id}/messages?after_id=` | Polled every 2 s while a reply is outstanding, for at most 30 s; never while idle. Since December 2026 a reply can take up to about 26 s (6 s for the order lookup, 20 s for the model), so a reply at second 24 is normal: the 30 s stays. `meta.pending_reply` keeps the typing dots for a second question; `false` with nothing new ends the wait quietly, with no failure shown. |
| `POST` | `/v1/support/conversations/{id}/messages` | `content` and `client_id` (a UUID made per message, sent again unchanged on retry). `202` with the saved message and `meta.pending_reply`: `true` starts the typing dots and the poll; `false` means no automated reply is queued, so there are no dots, no poll and no "took too long". Once the thread's `status` is `handed_over`, a person owns it: never dots or a timeout, only a quiet "A member of the team will reply" note, and the customer keeps writing. |
| `POST` | `/v1/support/conversations/{id}/order` | `{"order_id": 10432}` (a number, though the `select_order` action carries it as a string): the customer picked one of several live orders. Answers with `meta.pending_reply: true`, and the reply is polled for exactly as after a message. Refusals: `404` (not this customer's order) is a small note in the chat; `409` (thread closed) shows the chat as closed with "Start a new chat"; `503` (platform or order system unreachable) is tried once more after 2 s, then left as a small note while the customer keeps typing. None of them closes the chat. |
| `POST` | `/v1/support/conversations/{id}/handover` | `system_message` is shown exactly as sent; the app writes no promise of its own. |
| `POST` | `/v1/support/conversations/{id}/close` | From "Yes, all done" under "Did that sort it out?", "Mark as solved" in the ⋮ menu, and "Start a new chat" on a handed-over thread. The composer becomes "Start a new chat". |
| `POST` | `/v1/support/messages/{id}/feedback` | `{"value": "up"}` or `{"value": "down"}` (confirmed). |

- Senders `customer`, `ai`, `agent`, `system` are drawn four ways. Every AI message carries the
  "AI assistant" label; a person shows a first name, an initial and a bordered bubble, never the AI's
  style. `system` is a small grey line with an info icon, lined up with the replies: not a bubble,
  not centred italics. The thread's `status` is `open`, `handed_over` (also read from `with_agent`,
  the name the December 2026 idle-prompt brief used) or `closed` (also `resolved`); anything else
  is read as `open`.
- Action codes `track_order`, `view_order`, `call_rider`, `reorder`, `leave_review`, `talk_to_person`,
  `close_thread`, and `select_order` (one button per live order when there are several). Since
  December 2026 a `select_order` also carries `title` (restaurant), `detail` ("Delivered · 28 Nov,
  7:12 pm · NX261128V1C6", already in the thread's language), `status`, `status_label`,
  `order_number`, `amount` ("₹429") and `placed_at` (ISO, already IST), every one optional and
  `status` null when unknown. With `detail`, `status_label` or `placed_at` the button is a card, each fact in its
  own place: `title` and `amount` (tabular figures) on top; then `status_label` as a pill coloured
  from the raw `status` (never its words) beside the time from `placed_at`; then `order_number`. The
  time is `placed_at`'s own clock, read and never converted to the phone's zone, shown in the chat's
  time format (the date too when it is not today). With neither `status_label` nor `placed_at`, the
  card shows `detail` whole under the title instead (never split). Without `detail`, `status_label`
  and `placed_at`, as on offers saved before the fields existed, it is a chip showing the translated
  `label` alone. Since December 2026 the assistant's reply no longer names the orders: the cards are
  the only place they appear. A finished order gets `view_order` (order details) rather than `track_order`. Unknown
  codes are skipped silently. Order destinations fetch fresh data on arrival
  (the rider's number comes from `/track`), so nothing shown is read out of the AI's words.
- The thread and the draft live on the phone (shared preferences) so the chat opens before the network
  answers and works read-only offline. Both are wiped on sign-out and account deletion.
- Failures: a message that does not send stays on screen as "Not sent · Try again"; a reply that has
  not come in 30 s while the server still says one is being written is treated as the moment to
  offer a person, not as a failure: "No answer yet. Someone from our team can take this over.",
  a filled **Talk to a person** (the handover) and then "Try again", which **asks again**: the last unanswered question is sent again with its own
  `client_id`, which the server does not store twice but answers again when nothing is in flight (a
  worker that died mid-job). A resend while a job is still running queues no second model call
  (the server checks `pending_reply_at`). The app keeps the `client_id` it sent a message under even
  when the server's copy of that message leaves it out, so the resend always carries the same one. `429` asks the customer to slow down and is never retried automatically.
- `503` means the support platform itself cannot be reached, so nothing sent is saved anywhere: the
  chat offers the phone number and "Try again", not a person (that would not get through either), and
  a message that fails shows "Not sent". An AI that is merely down is handled on the server: it still
  answers `202`, keeps the message and hands over to a person.
- After a handover the customer can keep typing; it is added to the thread and the AI stays quiet.
  The "A member of the team will reply" note also offers **Start a new chat**, since a thread waiting
  for a person is reused on every open: it posts `/close` (a failure there is ignored) and then
  `POST /conversations` for a fresh thread with the assistant.
- **Order card.** A reply about a settled order may carry `card` beside `content`: `order_id`,
  `order_number`, `restaurant` (a plain string), `status` (raw, for the icon only),
  `status_label` (the server's translated words), `eta_minutes`, `distance_metres` (only while the
  rider carries it), `rider_name` and `tracking_stale`. Drawn under the reply on a faint fill with
  no outline and no divider: `restaurant` with `order_number` beside it (smallest, grey, never first
  in a line), then `status_label` as a plain sentence (never bold) after a dot coloured from the raw
  `status`, then "Arriving in" and "Delivery partner" as small labelled facts. A field that is
  absent gets no row at all, never a dash. `tracking_stale: true` greys the rider's distance.
- **Language.** The thread's `language` is read from every response and never fixed at open:
  `data.language` on the thread, `meta.language` on the poll (beside `meta.pending_reply`, since the
  poll is the only call made while the customer is typing): writing in Tamil script switches
  the thread to Tamil on the server. The voice listens and speaks in it.
- **Voice.** Reads a reply's `spoken` when it has one, else its `content`. `spoken` is the same
  reply written to be heard (order numbers as words, the card's facts in the sentence, since a card is
  silent); it is null when `content` already reads well, and `content` is what the screen shows.
  The mic in an empty composer listens on the phone (speech_to_text, in the thread's
  language, `-IN` voices first) and sends what it heard as an ordinary message; the reply is then read
  aloud on the phone (flutter_tts, falling back to en-IN where the language has no voice). Every
  reply has a read-aloud / stop button. Nothing heard offers typing instead, with the cursor in the
  box. No audio leaves the phone and the API is unchanged.
  `support.speech_enabled` in `/v1/app/config` (missing means false) will switch the chat to the
  server's speech calls below. It is parsed but not acted on yet. `false` means the phone's own
  recogniser and voice, **never** a hidden mic (settled December 2026; an earlier brief said
  otherwise and was withdrawn).
- **Server speech (contract received, not built).** The provider is unset on the server, so both
  calls answer `503 {"error": {"code": "SPEECH_UNAVAILABLE"}}` and no audio leaves any phone. The
  backend will give notice before switching it on, with the provider's retention policy, so the
  client, the iOS permission texts, the Play Data safety form and the privacy policy change in one
  release. Until then the privacy texts stay as they are.
  - `POST /v1/speech/transcribe`, multipart: `audio` (file, at most 512 KB; WAV, 16 kHz, mono,
    16-bit PCM, to be pinned server-side) and an optional `language` hint (`en`|`ta`|`hi`).
    `200 {"data": {"text", "language"}}`, where `language` is what was **heard**, which may differ
    from the hint: use it for the message and the `/speak` call. Nothing recognised is still `200`,
    with `text: null` and a `message` to show.
  - `POST /v1/speech/speak`, JSON: `text` (at most 600 characters; the reply's `spoken`, not
    `content`) and `language` (`en`|`ta`|`hi`). `200 {"data": {"audio": "<base64>", "encoding":
    "base64", "format": "wav"}}`: bytes, played once, never cached.
  - Neither talks to the assistant: transcribe, send the text to `/messages` as if typed, and read
    the reply's `spoken` back through `/speak`. Rate limit 20 a minute per user; the server gives up
    at 8 s, so allow about 10 s. A `503` is not a failure: fall back to the phone, as today.
- While a reply is outstanding the assistant's typing row says "AI assistant is typing…"; after
  10 s it changes to "Still working on it. This can take a few more seconds.", in the same place.
- **Layout (December 2026 redesign and design pass).** "Talk to a person" sits above the composer
  for as long as the assistant has the thread (not in the ⋮ menu), and the title says "Replies in a
  few seconds" meanwhile. **One filled button per reply**: the first place to go (`track_order`,
  `view_order`, `call_rider`, `reorder`, `leave_review`, `close_thread`), whatever order the server
  lists the actions in, with every other action as plain text beside it, `talk_to_person`
  included. With nowhere to go, `talk_to_person` is the filled one, as wide as the order cards above
  it. Filled means primary, never "tapped": a one-time choice gets a tick and keeps its look, and
  the others on that reply fade. Order choices without a card are tonal chips with no outline. The
  name and avatar head a run of messages from one voice, the time closes it; "Today" or the date
  heads each day, and the time heads a message more than an hour after the one before (which also
  starts a new run). Spacing is on an 8 grid: 8 inside a run, 24 between runs, 16 under a
  separator. The mic sits inside the box, neutral, with send beside it. Text on green uses
  `AppColors.greenInk` and a person's name `orangeInk` (both 5:1 on white). Status colours are on
  the dot alone (amber at the restaurant, blue on the way, green delivered, grey for cancelled and
  anything new), never brand green and never on the words, in
  [status_tone.dart](../lib/features/support/presentation/status_tone.dart).
- **"Did that sort it out?"** Threads never close themselves, so after `support.idle_prompt_seconds`
  of silence the chat asks, in a row at the foot of the thread (never a dialog): **Yes, all done**
  posts `/close`; **I still need help** takes the row away. The silence is counted from the last
  message either way, not from when the screen opened: a message that arrives while the app runs
  starts it then, and one read with the thread starts it at its `created_at`. Never asked while the
  thread is `handed_over`, while a reply is outstanding or timed out, offline, or before anything
  has been answered. Asked once per silence: ignored, it stays put; answered "still need help", it
  is not asked again about that silence, even after a restart; the next message from either side
  starts a new one. A push version waits for the `support.notify` scope (after launch).
- Push `support.reply` (`type` and `conversation_id` only; no preview, by design, since a lock screen
  is read by whoever holds the phone) opens the chat
  ([push_destination.dart](../lib/core/push/push_destination.dart)).
- Ways in: the bubble, docked in the bottom bar beside the Delivery / History tabs (so it never
  covers the basket bar or a place-order button, and needs no dismissing). It shows the nexmile CX
  logo where it fits beside the tabs and the logo's mark in a circle where it does not, with a
  brand-coloured ring that glows for two beats every few seconds and whenever a reply arrives.
  Also "Need help?" on the order screen and on live tracking (with `order_id`), "Need help?" in a
  History card's ⋮ menu, and "Chat with us" on Help.

## Error handling

| HTTP | Meaning in this app |
|---|---|
| `401` | One automatic refresh and retry. If the refresh fails, the session is dropped and the customer is sent back to sign-in. |
| `403` | Account suspended. |
| `404` | On a cart, "no basket yet". Elsewhere, an error. |
| `422` | Validation. `errors.<field>[0]` is shown verbatim, under the field where one exists. |
| `429` | Rate limited — "too many attempts". |
| `5xx` / unparseable body | Generic "something went wrong". An HTML error page does not crash the decoder. |

Mapping lives in [api_exception.dart](../lib/core/network/api_exception.dart) and
[auth_failure.dart](../lib/features/auth/data/auth_failure.dart).

## Watching the calls live

Debug builds log every request and response through
[api_log.dart](../lib/core/network/api_log.dart), which sits inside `ApiClient` so all 28 endpoints
pass through it.

```
flutter run
```

Output appears in that console and, in Android Studio, under **Logcat** with the filter:

```
package:com.nexmile.app nexmile.api
```

Lines go out through `debugPrint`, so they reach logcat under the `flutter` tag whether or not a
debugger is attached — `dart:developer`'s `log()` only reaches the VM service, which is why the
filter matches on the `[nexmile.api]` prefix rather than on a tag.

A call looks like this:

```
[nexmile.api] → POST /v1/auth/otp/request
   headers: {Accept: application/json, Content-Type: application/json}
   payload: {
     "phone": "9876543210"
   }
[nexmile.api] ← ✓ 200 POST /v1/auth/otp/request  (412ms)
   response: {
     "message": "Code sent",
     "data": { "resend_after": 60, "debug_code": null }
   }
```

**Nothing is logged from a release build.** Every method is a no-op behind `kDebugMode`, so the
tree shaker removes the whole file — a shipped app cannot leak a customer's session. Even in debug,
`Authorization` is reduced to `<redacted N chars>` (so "was a token attached?" stays answerable) and
`code`, `password`, `token`, `access_token` and `refresh_token` are replaced with `<redacted>`.
Bodies over 2000 characters are truncated, because Logcat drops long lines rather than wrapping
them.

## A note on decoding

The generated schema types several numerics and booleans as `string`, and money arrives as a JSON
number in some places and a decimal string in others. Every scalar is coerced on the way in — see
the helpers at the top of
[storefront_models.dart](../lib/features/catalogue/data/storefront_models.dart). A storefront that
crashes because a price came back as `"249.00"` is not worth shipping.
