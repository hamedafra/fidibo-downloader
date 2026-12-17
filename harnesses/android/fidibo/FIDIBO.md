# Fidibo — reverse-engineering notes

App: **Fidibo** (`com.fidibo.app`), the Iranian ebook/audiobook/podcast store — the
same bookstore shape as Taaghche. Two APKs were supplied:

| file | package | Flutter | Dart | notes |
|---|---|---|---|---|
| `fidibo.apk` | `com.fidibo.app` | 3.32.8 (`edada7c56edf`) | 3.8.1 | current build, `librdpdf` **gone** |
| `f2.apk` | `com.fidibo.app` | older | — | earlier build, ships `librdpdf.so` (Radaee PDF, like Taaghche) |

Both are **Flutter** apps: `lib/app.so` is an ELF carrying the Dart AOT snapshot
(`_kDartVmSnapshotData` / `_kDartIsolateSnapshotData`). The DEX layer is only the
Android launcher; all the app logic lives in Dart.

## Tooling that cracked it open

- `dae` v0.1.17 (`ejfkdev/dae`) — static Dart-AOT decompiler. It found the embedded
  SDK profile `dart/3.8.3` by fingerprint and decompiled 44 373 functions.
- The matching engine Dart SDK:
  `https://storage.googleapis.com/flutter_infra_release/flutter/edada7c56edf4a183c1735310e123c7f923584f1/dart-sdk-darwin-x64.zip`
  (the engine hash comes from the `3.32.8 (stable) - Git hash edada7c56e` string in `libapp.so`).
- Workflow that worked: `dae pp` (object-pool dump) → grep the pool for endpoint /
  header / crypto string literals → `dae getmethod <Class.method>` for pseudocode →
  `dae callers` / `dae disasm` to follow the call chain.

Decompile lives in `export/` (asm + text); the SDK in `dart-sdk/`; the binary in `tools/dae`.

**dae caveats on this build:** `findrefs` reports **0** code sites for every pool
literal (its pool-ref scanner does not resolve compressed-pointer loads here), so
cross-function literal tracing is dead — follow the pool slots by hand or go through
`callers`. And the two pool addressings differ: `dae pp` lists entries at
`pp+0x<off>` where `<off>` is the **byte offset** (the dump row is `0x372b8`), while a
`getmethod`/`disasm` annotation `pp+0x<off>` uses `<off> = byte/8` (so the same string
is `pp+0x6e57` there — `0x372b8 / 8 = 0x6e57`). The disasm `ldr [PP, #0x<off>]` form
matches the `dae pp` dump directly. Easiest reliable move: grep the `dae pp` dump for
the literal's text, then read the byte offset off the row.

## Base URL & auth

- Base: `https://api.fidibo.com` (preset `com`), alternate `https://api.fidibo.tech`
  (`tech`), plus a `custom` debug preset. Web store: `https://fidibo.com`.
- Auth header: `Authorization: Bearer <token>` (set only when `shouldSendToken`).
- Standard headers on every call: `Content-Type: application/json`,
  `Accept: application/json`.

### Login endpoints (`identity/…`)

| method | path | body |
|---|---|---|
| `login` (prepare) | `identity/login/prepare` | `{username}` |
| `loginWithPassword` | `identity/api/v1/auth/login/password` | `{username, password}` |
| `loginWithOtp` | `identity/api/v1/auth/login/otp` | `{username, otp_code}` |
| `verifyCode` | `identity/api/v1/auth/verify/code` | `{username, code}` |
| `loginByGoogle` | `identity/api/v1/auth/login/google` | `{id_token}` |
| `forgotSetNewPassword` | `identity/api/v1/auth/password/reset` | — |
| (reset update) | `identity/api/v1/auth/password/reset/update` | — |
| (update password) | `identity/api/v1/auth/update-password` | — |
| `getRefreshToken` | `identity/auth/refresh-token` | `{refresh_token}` |
| `getCountryCodes` | `identity/api/v1/client/country-codes` | — |
| `signup` | `identity/api/v1/users/signup` | — |

`LoginResponseModel` fields: `can_login_with_password`, `login_type`, `ttl_seconds`,
`elapsed_seconds` — i.e. the OTP-vs-password decision and the lock-window signals
(the same "try again in N seconds" idea Taaghche uses).

### Device registration

- `addDeviceToUser` → `identity/user/devices` `{device_uuid}`
- `addDevice` → `identity/device` `{vendor, model, os, serial, app_version, app_open,
  installation_source, ads_id, event-platform, event-title, …}`
- `getDevices` → `identity/users/devices`; `revokeDevice` / `bulk-revoke` → same path.

## Custom device headers (`DeviceInfoServiceImpl.toMap`)

Sent on requests:

```
x-app-name, x-app-package-name, x-app-version, x-app-build-number,
x-app-build-signature, x-app-signature, x-debug-mode,
x-device-id, x-device-name, x-device-brand-name, x-device-brand-model,
x-device-os, x-device-os-version, x-device-target-platform
```

## Request signing (`X-Fdb-Sig`)

`fidibo_flutter/utils/security/payload_integrity.dart` → `PayloadIntegrity.stamp`:

```
sig = HMAC_SHA256(key = utf8("QmA9UGl3Ok3N4Sapd7hnbkLii5bRJw2G"),
                  message = <joined payload>).toString()   // hex
header["X-Fdb-Sig"] = sig
```

The secret `QmA9UGl3Ok3N4Sapd7hnbkLii5bRJw2G` and the `X-Fdb-Sig` name sit adjacent in
the object pool (pp `0x5e338` / `0x5e348`), next to a `_Sha256` instance. In this build
`stamp` is called from `BookOverviewRepositoryImpl.addQuoteToBook` (the `/quotes`
endpoint) — it may be scoped to that call, or wired more broadly through an interceptor
that `dae`'s `findrefs` does not resolve.

## Book library & download

- `LibraryRepositoryImp.getLibrary` → `GET flex/user/library` with query
  `filter, format, offset, limit, sort` (values: `fidiplus`, `retail`, `sample`, `read`,
  `unread`, `favorite`, `trash`, `newest`/`oldest`).
- `getContentInfo` → `GET userprofile/api/client/v1/users/user-contents/{uuid}/info`
- `getDownloadLink` → `GET userprofile/api/client/v1/users/contents/{uuid}/episodes/{id}/download`
- `getStreamLinks` → `GET userprofile/api/client/v1/users/contents/{uuid}/playlist/stream-links`
- `EpubRepositoryImpl.receive` → `GET userprofile/api/client/v1/users/contents/{uuid}/receive`
  (optional query `is_sample=1`).

`EpubReceiveDataModel` / `ReceivedContent` (the JSON the server returns):

```
{ state, content_type, download_password, download_link, stream_link, remaining_capacity }
```

`DownloadItemModel`: `{ media_uuid, content_uuid, download_link, format }`.

## The DRM — fully reversed and verified (2026-12-11)

Fidibo does **not** DRM-wrap the whole EPUB like Taaghche's Botan/AES-128 blob. The
saved file is a **plain OEBPS zip** — `container.xml`, `content.opf`, css and images are
plaintext — whose **text sections (`OEBPS/Text/*.xhtml`) are each AES-CBC encrypted**.
(There is no `META-INF/encryption.xml` in the saved file; every Text section is encoded.)
Decryption lives in `epub_reader/src/core/logics/decrypting/decryption_handler.dart`.

The complete chain, verified end-to-end against a real book (عزاداران بَیَل,
`1721ff2d-b4a8-43ca-82f2-397ad110c82e`) — `fidDecrypt.py` in this folder runs it:

```
1. receive → download_password = "71/ViKDJCUKWmsUvbT7fyA=="   (b64, 16 bytes)

2. unwrap with the app-wide master key (AES-128, ONE block, PKCS7):
       serverPass = AES-128-ECB( key = "m4n0Ma!iDoF@r5Ha" )
                      .decrypt( b64decode( blob ) )  − padding
   → "LfdGVQhb"   (8 chars; frida onLeave on decryptPassword agrees)

3. section key = the prefix glued in front:
       sectionKey = "t@l&6S3!" + serverPass        → 16 bytes, AES-128

4. per section:  AES-CBC( sectionKey, iv = "fedcba9876543210" )   (fixed IV)
       → strip zero padding → utf8 → strip bidi/zero-width chars → trim
       → HEX-DECODE → the real XHTML
```

Every constant was confirmed live: the master key off `AES._buildParams` (frida dump of
the Key object — it also sits in `libapp.so` at file offset `0xc5fe2` as a bare literal,
next to `pry`/`DynamicNavState`); the prefix `t@l&6S3!` from `decryptSection`'s
`StringBase_interpolate` parts list; the IV from `_decryptWithFlutterCrypto`; and the
known-plaintext pair (blob → `LfdGVQhb`) verifies the unwrap byte-for-byte.

Notes:

- The unwrap is a single AES block, so ECB and CBC-with-zero-IV give the same result.
- `decryptSection`'s plaintext is a **hex string** — the unusual double decode
  (utf8, then hex) is what makes it look scrambled.
- `isEncodedFile` only flags `OEBPS/Text/…` or `EPUB/Text/…` ending in `.xhtml`/`.xml`.
- The PDF path (`decryptPdfPassword`, `0xb7b974`) builds its parts list with `f4R39!Sj`
  (pp `0x4c348`) — an earlier wrong guess took that for the master key; it is the PDF
  variant's prefix, not the unwrap key.
- `serverPass` is **per book** (the blob differs per `/receive` response); the master
  key, the prefix and the IV are app-wide constants.
- The app also persists everything: `prefs.hive` holds the JWT + refreshToken in
  plaintext, `default.isar` holds the blob next to the book record, and the encrypted
  epub sits in `app_flutter/<content-uuid>.epub` — all readable with root.

### Where `serverPass` comes from at read time

`EpubReaderHelper._prepareAndIndexSection` builds the map `{serverPass, files, token}`:

- `serverPass` = the book's **encrypted password blob** (the `download_password` value),
- `files` = the section's archive files,
- `token` = the book **token** (a session/nonce value read off the section object).

`decodeArchiveList` reads all three and calls `DecryptionHandler.decryptArchive`, which
unwraps `serverPass` via `decryptPassword` (the master-key step above) and decrypts each
encoded section with `decryptSection` (prefix + IV + hex-decode above).

## Other API surface (full path list from the pool)

`flex/…` (catalog & dynamic UI): `flex/init`, `flex/lvl-zero`, `flex/list/book`,
`flex/book/editions/`, `flex/book/item/`, `flex/book/reviews/`, `flex/book/toc/`,
`flex/content-types`, `flex/dynamic-ui-elements`, `flex/search/result`,
`flex/search/suggestion`, `flex/search/list/content?order=RELEVANT&query=`,
`flex/search/frequent`, `flex/search/history`, `flex/user/library`,
`flex/user/profile`, `flex/user/profile/fidiplus`, `flex/user/shelves`,
`flex/subscriptions/plans`, `flex/publishers/`, `flex/persons/`, `flex/series/`,
`flex/page`, `flex/bundle/`, `flex/proposed-list/`, `flex/onboarding-categories`,
`flex/ms/app/health`.

`userprofile/api/client/v1/users/…`: `annotations`, `categories`, `contents/`,
`contents/quotes/`, `favorites`, `favorites/readList/`, `favorites/wantToRead/`,
`readings`, `reserved-plans/active`, `shelves`, `shelves/`, `user-contents/`,
`user-contents/put-back`, `user-contents/trash`, `demands/inform-me`.

`podcast/v1/client/…`: `podcast/`, `podcast/slug/`, `podcast/follow`, `podcast/unfollow`,
`episodes/playlink/`, `episode/add_listened`, `episode/remove_listened`,
`episode/bookmark`, `episode/remove_bookmark`, `episode/save_progress`.

`payment/api/v1/client/…`: `basket/add/item`, `basket/show`, `basket/remove-item`,
`basket/modify-currency`, `basket/verify-campaign-code`, `basket/remove-campaign-code`,
`payment/init`, `payment/callback`, `payment/donations`, `payment/solutions/`,
`wallet/cash-in`, `wallet/cash-in-solutions/rial`.

`club/api/v1/client/…`: `challenges/`, `rewards`, `users/challenge-participations`,
`users/challenges/overview`, `users/rewards`, `users/rewards/gain`, `users/total-point`.

Others: `tts/v1/client/tts`, `content/api/client/v1/persons`,
`publisher/api/client/v1/publishers/list`, `ratereview/api/client/v1/responses`,
`ratereview/api/client/v1/reviews/upsert`, `ticket/api/v1/tickets`,
`campaign/api/service/redeem/`, `profile/bug-report`, `profile/debug-settings`.

## Confirmed live (2026-12-11)

Everything below was verified against the real book on a rooted device
(`R5GL42LR1TH`) with frida 17.31.1 on the Windows PC (`hamed@192.168.0.148`),
the same setup as the Taaghche work — `fidhook.py` (runner) + `fidcap.js` /
`fidcap2.js` / `fidcap3.js` (hooks) in this folder:

1. **Login** — `identity/login/prepare` then `identity/api/v1/auth/login/password`;
   the JWT lands in `prefs.hive` in plaintext (`sub=16615055`, 7-day expiry).
2. **`/receive`** — fired for `1721ff2d-…`; the blob `71/ViKDJCUKWmsUvbT7fyA==`
   is persisted in `default.isar` next to the book record.
3. **`decryptPassword`** — onLeave returned `LfdGVQhb` (29×, stable); its master
   key came off `AES._buildParams` as `m4n0Ma!iDoF@r5Ha` and the file-offset
   literal at `0xc5fe2` agrees.
4. **Decryption** — `fidDecrypt.py` turns the raw blob into the readable book
   (27/27 sections, byte-identical to the onLeave-derived path).

The Dart string layout this all rests on (from a live `httpGet` dump): tagged
pointer → `obj+0x8` length as a Smi (`len<<1`), `obj+0x10` chars; compressed
32-bit fields elsewhere, heap base in the pointer's high half.

Still open (not blocking): whether `X-Fdb-Sig` rides on every request or only
`/quotes`; what `token` in the `{serverPass, files, token}` map is; and how
`f2.apk`'s older build (with Radaee `librdpdf.so`) differs on the PDF path.

---

# Round two — login, the device uuid, and the storefront (2026-12-11)

Everything below was verified live against `api.fidibo.com` with `fidapi.py`
(a curl-shaped probe: token from `/tmp/jwt0.txt`, the app's device headers),
and then ported into the KOReader plugin in this repo.

## The username format

`identity/login/prepare` (and login/password) validate the username as
`<country-code>-<national-number>`:

| username tried | answer |
|---|---|
| `09991337051` | «داده نامعتبر» |
| `0999-133-7051` | «کد کشور وارد شده اشتباه است» |
| `+98-999-133-7051` | «کد کشور وارد شده اشتباه است» |
| `98-999-133-7051` | «شماره موبایل وارد شده اشتباه است» (cc accepted!) |
| **`98-9991337051`** | **200** — `{login_type: otp, can_login_with_password: true}` |

So: **`98-` + the ten national digits, no other dashes.** The app's
`getNormalizedPhone` builds exactly this (replaceEnglishNumber → strip
spaces → drop the leading 0 → `<cc>-<number>`). The rate limit on prepare is
brutal (~4–5 per minute, then an ArvanCloud 429 HTML page).

**`identity/login/prepare` is the send-the-OTP-SMS step.** It texts the user
as soon as the username validates. The plugin never calls it — the password
path doesn't need it.

## `Device-Uuid` — a header, not a body field

`login/password` refused with «فیلد device uuid الزامی است» no matter where
the uuid went in body or query. The fix is the header **`Device-Uuid`** (the
string sits at pp `0x17178`; `addDeviceToUser`'s body field is the same name).
It is mandatory on **login and on `/receive`** — probably every identity /
userprofile call.

**A second login on a known uuid invalidates the first session.** Proven:
logging in from the harness on the phone's own uuid (`bd83a400-…`, from
`prefs.hive`) 401'd the token the app itself had stored — every endpoint,
«توکن معتبر نیست». That is why the plugin generates its uuid **per install**
(random v4, in `config.lua`) and reuses it forever.

## Login, verified

```
POST https://api.fidibo.com/identity/api/v1/auth/login/password
Headers: Device-Uuid: <uuid>   (+ the x-app-*/x-device-* set, Dalvik UA)
Body:    {"username":"98-9991337051","password":"h@medpop1367"}   ← PLAINTEXT
→ 200 data.result[0] = { id, uuid, access_token (RS256 JWT, 7d),
                         refresh_token, token_type, is_latest_user_on_device }
```

The password is **not hashed** anywhere client-side — the Dart
(`AuthenticationRepositoryImpl.loginWithPassword`, 0xc98f54) copies both
strings straight into the body map. Refresh: `identity/auth/refresh-token`
`{refresh_token}`.

## `/receive` — the download, whole

```
GET userprofile/api/client/v1/users/contents/<uuid>/receive   (Bearer + Device-Uuid)
→ data.result[0] = { state: 1, content_type: "ebook",
                     download_password: "71/ViKDJCUKWmsUvbT7fyA==",
                     download_link: "https://api.fidibo.com/userprofile/…/dm/<uuid>.epub?token=<iv-ciphertext>" }
```

The `download_link` 302s (with `Device-Uuid` + UA) to the CDN and serves a
file **byte-identical to the app's own saved epub** (md5
`4cfcded45f545d15a9b0e5cef1311273` for عزاداران بَیَل, same 1 496 230 bytes
as the root-pulled `app_flutter/<uuid>.epub`). `?is_sample=1` on a plan book
answers 422 «این محتوا درحال حاضر در محتواهای فیدی‌پلاس وجود دارد».

## The storefront model (what the plugin's menus use)

- `GET flex/lvl-zero` — the five doors (ebooks, audiobooks, education,
  magazines, podcasts); each `action.url` = `flex/lvl-zero/<slug>/categories`.
- `GET flex/lvl-zero/ebooks/categories` — 25 categories, each with
  `children[]` (two levels seen).
- `GET flex/ebooks/categories/<slug>` — one category's record. **The numeric
  `categoryId` lives only here** (`action.inputs.categoryId`).
- `GET flex/page/MENU_FIDIPLUS_NEW` — the فیدیبو پلاس tab: 16 components
  (`HL_BOOKS_FULL` = curated lists, `MULTIPLE_BANNER_SIMPLE`, FAQ…).
- `GET flex/page/CATEGORY_EBOOKS_STORY` — a category page: the same component
  model (پرفروش‌های/تازه‌های/فیدی‌پلاسی‌های/رایگان …).
- `POST flex/list/book` — `{categoryId:"2", order:"BESTSELLER", page:2}` →
  30 rows, `data.total`. Orders seen: BESTSELLER, NEWEST, RECENT, POPULAR,
  WEEK_BESTSELLER, RECENT_PUBLISH. `proposedListId` works (curated lists).
  **`subscription:true` is silently ignored** server-side — the فیدیبو پلاس
  lists come from the page components instead.
- `GET flex/search/list/content?order=RELEVANT&query=…&offset=` — components;
  books in the `CONTENT_LIST` ones; `<b>` around the match.
- `GET flex/user/library?offset=&limit=&sort=newest[&filter=]` — **full rows**
  (no second call, unlike Taaghche); filters seen: `fidiplus`, `retail`,
  `sample`, `read`, `unread`, `favorite`, `trash`. `result[1] = {items, more_action}`.
- `GET flex/book/item/<id>` — ~3 KB record; **no description** (that lives on
  the web page). Has `uuid`, `badges`, `rate`, `impressions`, `publish_date`.
- `GET flex/user/profile` — `user_info` + `fidiplus_info
  {state, remaining_days, description}` (the پلاس status).

The nav bar itself (`dynamicNavBarItems` in `prefs.hive`): خانه، فیدی‌پلاس،
دسته‌بندی، کتابخانۀ من — webview routes on fidibo.com; the plugin rebuilds
the same four as native screens.

## The Lua port

`harnesses/lua/smoke` runs the plugin's real modules off-device:
`./run.sh --network` does login (or takes `FIDJWT`), every storefront call
above, and the whole chain — receive → unwrap → download (302-following) →
27 sections decrypted → repackaged — with the first section compared
**byte-for-byte** against `fidDecrypt.py`'s output. 52/52 green.

Two Lua gotchas it caught, both classic:

- **Lua patterns have no alternation** — `("b"):match("^(a|b)")` is nil, `|`
  is a literal. (`isEncodedPath` now writes `^OEBPS/` or `^EPUB/`.)
- **`"\x00+$"` as a pattern matches empty** — the literal NUL in a pattern
  doesn't bite; use **`%z`**: `gsub("%z+$", "")`.
- (and the old friend: `token:match` with two captures returns two values —
  `local _, payload = …`, not `local payload = …`.)

## Round three — device registration, refresh, the redirect (2026-12-11 afternoon)

Found while standing the plugin's own identity up on the Kindle Oasis 9
(probe + frida capture `/tmp/fidcap_long.txt` re-read):

1. **The device uuid is server-assigned, never minted locally.**
   `POST identity/device` with body `{serial: "<any stable string>"}` (app
   headers only — the `Device-Uuid` header on this call is irrelevant) creates
   the device row **anonymously** and answers
   `{"created": true, "device_uuid": "<uuidv1>"}`. Same serial → same uuid, so
   it is idempotent. Without the row, *both* `login/password` and `login/otp`
   answer 404 «uuid دستگاه پیدا نشد» no matter what `prepare` said. The
   phone's own uuid (`bd83a400-f543-11f1-…`) is itself a server-assigned v1 —
   the frida capture shows the app posting `identity/device` at startup and
   again between `prepare` and `login/password`.
2. **Fresh-device login recipe (no SMS):** `identity/device {serial}` → keep
   `device_uuid` → `login/password {username, password}` with
   `Device-Uuid: <device_uuid>` → 200 + token/refresh. `prepare` is only the
   OTP gate: rate-limited **1/min per username** (429 «لطفا ۱ دقیقه دیگر»),
   and a second call inside the window answers 200 «کد یک بار مصرف قبلا
   ارسال شده است» without sending anything new. `login/otp` needs 5 digits.
3. **Refresh:** `POST identity/auth/refresh-token`, body `{refresh_token}` —
   but the **current access token must ride in `Authorization: Bearer`**;
   without the header the server answers 422 «فیلد توکن الزامی است» (a field
   error for a field it does not read). Rotates both tokens.
4. **LuaSocket `redirect = true` breaks the CDN hop.** The `download_link`
   302s to `cdn.fidibo.com` (presigned S3, `X-Amz-SignedHeaders=host`);
   LuaSocket's own follow re-issues it in a way the gateway answers with a
   bare `HTTP 400` (~124 B). The same two requests done hop by hop — same
   headers, no LuaSocket redirect — return 200 and the full 1,496,230 B epub,
   from the Mac *and* from the Kindle. The plugin's `Api.downloadTo` now
   follows the redirect by hand.
5. **WAF bursts:** after ~15 rapid api calls the download hop 400s
   intermittently (ArvanCloud/Krakend; `x-ratelimit-remaining` rides on the
   api hop). Storefront endpoints are unaffected. Retry, don't chase.
6. **Plugin identity scheme (0.1.1):** random per-install serial
   (`koreader-<hex16>`, or whatever is seeded in config), registered through
   `identity/device` on first login; the returned uuid is stored as
   `device_uuid` and rides every request. Kindle dev device: serial
   `kindle-oasis9-koreader` → uuid `169f6a10-f54f-11f1-8a15-6f9df4a8e79a`.
   `login` retries once through a re-registration on 404, so a uuid the user
   deleted upstream heals itself.

### The download CDN is eventually consistent (2026-12-16, new account)

The user logged in with a second account on the device and every download
failed: `HTTP 400` ×4, `HTTP 302`, `HTTP 404 — محتوا برای کاربر یافت نشد`.
Traced hop by hop against the live API:

1. `receive` answers `download_link` = `…/contents/dm/<uuid>.epub?token=<CryptID>`;
   hop 1 302s to `cdn.fidibo.com/phoenixprv/content/<uuid>/<fileid>_encrypted.epub`
   — a **presigned S3/SeaweedFS url** (`X-Amz-SignedHeaders=host`,
   `X-Amz-Expires=3600`) that **the api caches per content for an hour**:
   a fresh `receive` keeps handing back the same `X-Amz-Date`, query
   cache-busters and all.
2. Right after a book is first received — or a login rotates the session —
   the not-yet-propagated backends answer hop 2 with a bare
   `400 {"Code":"InvalidArgument","HostId":"…-default"}` (SeaweedFS). The
   **same url** then downloads fine: five books were watched flip from 400
   to 200 over half an hour with nothing but time passing. curl, urllib and
   LuaSocket all fail and all succeed at different moments — it is the
   backend, not the client, and the WAF in front needs the Dalvik UA
   (no UA → 403 with a 10.8 KB HTML page).
3. The api hop is flaky the same way right after a login: a 404
   «محتوا برای کاربر یافت نشد» that answers 302 on the next try.
4. Plugin fixes (0.1.1): `downloadTo` runs both hops three times (3 s,
   12 s apart) and keeps real error sentences — the `"Code"` out of the
   hop-2 error page, the envelope's Persian message out of a non-3xx hop 1
   (the old fallthrough re-requested a 404 as if it were the final hop →
   the nonsense `HTTP 302`). `ensureAuth(timeout, force)` for the caller
   that just ate a 401 — a dead-but-un-expired token (single-session
   invalidation!) would otherwise be returned forever.
5. Harness lesson: the probe preferred the pushed `.fid_session` token
   over the plugin config's, so after the UI login it 401'd **and
   overwrote the config** with its stale file token. Config first now.

### How the APK downloads (static, from the decompiled export)

`ContentOpenBook._downloadAndOpenContent` (0xb46a8c): `LibraryRepository.getContentInfo`
→ `EpubRepositoryImpl.receive` (0xb82abc, httpGet — the same receive the plugin
uses) → `ContentOpenHelpers.handleErrorStatesOfReceive` /
`handleWarningOfRemainingCapacity` → `DownloadServiceCustomImpl.download`
(0x892a40) → the **`download_manager` package** — the app's **own**
downloader, not Android's system DownloadManager despite the class name
(`DownloadManager.addToDownloadQueue` + `startExecution` → `_execute` →
`_downloadFresh` → **`DioForNative.download`** at 0x893a84 — the dart:io
stack, with resume support) → the file lands in
`getApplicationDocumentsDirectory` → `ContentOpenReader._openBook`.  So the
app fetches the **same** receive `download_link`, through dio — a different
HTTP stack from `HttpHelper` (which is why the Dart-level hooks never saw a
file fetch).  No alternate URL exists: the web book page's only
`userprofile` call is `…/quotes`; `…/download` and `…/download_link` 502;
`is_sample=1` 422s.

### The two stubborn books, closed (2026-12-16 ~20:25 UTC)

آدم‌کش and زندگی in پیش‌رو 400'd for **five hours across four re-minted
signatures and both accounts** — then flipped: آدم‌کش went 200 on every
client (curl h2/h1.1, urllib); زندگی went 200 on curl while urllib still
400'd **on the same second** — the per-content object replicates to the
SeaweedFS backends at different speeds and each request lands on a random
backend, so a partially-synced object fails in client-shaped bursts.  The
plugin's own chain on the device downloaded both minutes later (753,549 B
and 1,391,655 B).  Retries are the right medicine for the roulette window.

### Cold signatures — the shape of the 400 window (2026-12-16, 20:53→21:18 UTC)

The api caches the signed url per content for an hour; when that cache dies,
the next receive mints a **fresh** signature — and the fresh one is **cold**:
a battery on خانه‌ای at 20:53 showed 400 from **every** cell (mac curl
full/UA-only, Kindle curl full/UA-only, the plugin's LuaSocket chain) while
the same object under the **previous** signature (same fileid!) had answered
200×40+ from both ends six minutes earlier.

Polling the cold signature every 75 s (20:54→21:18):

| UTC | UA-only | with Authorization |
|---|---|---|
| 20:54–21:06 | 400 | 400 |
| **21:08** | **200** (intermittently) | 400 |
| 21:18:52 | 200 | **200** — warm after 25 m 48 s |

**The `Authorization` header on hop2 is the difference**: it sends the CDN
request down the gateway's authenticated path, which warms ~10-15 min later
than the unauthenticated one.  The signed url *is* the credential — carrying
the api's Bearer token on the CDN hop only buys the slower route.  **Fix:**
hop2 sends `headers_for(nil)` (no Authorization), hop1 keeps everything.
Retries stay at four/30 s — a safety net for the roulette inside the window,
not the fix for it.

This is also (almost certainly) why the app wins: it receives the link when
the book page opens — the warm-up starts before the tap — and its own fetch
runs through dio, not LuaSocket carrying the full api header set.

**The plugin's answer (0.1.1)**: **`fetchAndDecrypt` prepares the link
before fetching it** — receive → hop1 → `Api.probeCDN` (one byte, the
download's own shape) every 20 s until the CDN answers 200/206, up to
45 min, the cancellable child keeping the log honest.  A warm signature
passes in one probe; a cold one **waits inside the download** instead of
failing it, so one tap always lands.  (A details-open early receive was
tried first — the app-parity reasoning — and removed: a «آماده‌سازی لینک
دانلود…» toast over the description every time a book opened, while the
tap already handles the cold window.  Opening a book opens it.)

One more race the night left behind: the **first** receive of a fresh
content answers fine, but its link's hop1 can be a bare **404** for a
moment (the download link resource materialises asynchronously); the next
receive — the app does two, page-open and tap — mints a working one.  The
plugin never notices: the tap's own receive is always the second.
