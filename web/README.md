# Velorki web

`velorki.com` and `api.velorki.com` in one Next.js app: the public website, the
share pages, and the relay service behind the Velorki bike app.

Velorki is open source, which means its APK cannot hold any secrets. The relay
is the small piece that has to be trusted: it keeps the Strava and Ride with GPS
client secrets, the RevenueCat secret key and the LLM API key, and hands the app
back only what the app is allowed to have. It stores as little as possible - no
accounts, no rides, no tokens; the only thing it persists is a GPX file someone
explicitly chose to share.

- **Stack:** Next.js 16 (App Router, standalone output), TypeScript, zod, pino,
  the Vercel AI SDK with an OpenAI-compatible provider, `node:sqlite`,
  `@orkify/cache` for cross-worker state, next-intl, MapLibre GL.
- **Runtime:** stock Node 22.13+ (`node:sqlite` is unflagged from there). No
  native addons, no compiled dependencies, no packages with install scripts.
  `npm run check:deps` enforces this.
- **Licence:** AGPL-3.0-only, as the whole repository is; see
  [LICENSE](../LICENSE). Every `.ts`/`.tsx` file starts with
  `// SPDX-License-Identifier: AGPL-3.0-only`.

The full HTTP contract lives in [openapi.yaml](./openapi.yaml).

## Two hosts, one process

Host separation is strict and enforced before any handler runs, in
[`src/proxy.ts`](./src/proxy.ts):

| Host | Serves |
| --- | --- |
| `api.velorki.com` (`API_HOST`) | the API routes below, and nothing else |
| `velorki.com` (`SITE_HOST`) | the website, `/s/<id>`, `/s/<id>.gpx`, `/.well-known/*` |
| anything else | 404 `not_found`, so a stray DNS name cannot probe the service |

- An unknown `(method, path)` on the API host answers the Fastify-shaped JSON
  404 `No route for GET /nope?a=1.`
- CORS: `CORS_ORIGINS` (default `https://app.velorki.com`) may call `/health`,
  `/weather*`, `/ai/plan` and `POST /share` from a browser; the preflight is
  answered in `proxy.ts` (`src/server/cors.ts`), `/oauth/*` and `/proxy/*`
  never get it. No credentials, never `*`.
- `api.velorki.com/s/<id>` answers 308 to the site host: links handed out before
  the split keep working.
- A loopback `Host` (`localhost`, `127.0.0.1`, `::1`) is the API role in every
  mode, because Orkify's health probe calls `http://localhost:<port>/health`
  and cannot set a `Host` header. Caddy always forwards the public host and the
  origin only accepts Cloudflare, so nothing else arrives that way.
- Locally, `DEV_HOSTS=1` lets one origin play both roles: the API is at
  `api.localhost:3000`, under `/__api/*`, or with `X-Velorki-Host: api`; plain
  `localhost:3000` is the site.

## The relay

| Route | Purpose |
| --- | --- |
| `GET`/`HEAD` `/health` | Liveness, build version, BRouter reachability, LLM configuration. No auth. |
| `POST /oauth/strava/token` · `/refresh` | Adds the Strava client secret to the token exchange and passes Strava's answer through with the tokens wrapped (below). `/refresh` takes the wrapped refresh token. |
| `POST /oauth/rwgps/token` | Same for Ride with GPS. `/oauth/rwgps/refresh` answers 501: RwGPS tokens do not expire. |
| `GET`/`POST` `/proxy/strava/*` · `/proxy/rwgps/*` | Pass-through to the service: the upstream path follows the prefix, the wrapped token comes in `X-Velorki-Token`, the body streams both ways. Only the calls the app makes (`src/server/passthrough.ts`); everything else is 404. `POST /proxy/rwgps/oauth/revoke.json` is the one call the relay writes the body for, from its client secret and the unwrapped token. |
| `POST /ai/plan` | Server-Sent Events. `step=plan` turns a rider's sentence into structured routing parameters via one forced tool call; `step=describe` streams a short prose description of a computed route. |
| `POST /share` | Stores a GPX plus a summary and returns a public link on the site host. |
| `POST /weather` | Hourly forecasts for up to 150 grid cells from NWS (US), DWD via Bright Sky (Germany and around) or MET Norway (everywhere, and the fallback), cached across the cluster. Providers are one module each in `src/weather/`; `WEATHER_PROVIDERS` orders them. |
| `GET /weather/radar/opera/frames` · `/image` | The EUMETNET OPERA radar composite for the map's Plus rain radar: its frames of the last two hours, and one PNG of a Web Mercator box at a listed frame, in the DWD radar's classes and colours. Each frame is fetched from the open archive once for the cluster, kept as a deflated grid of classes in the shared cache for two and a half hours and drawn per request (`src/weather/opera/`). |
| `GET /weather/radar/dpc/frames` · `/image` | The same for Italy from the Dipartimento della Protezione Civile's Radar-DPC (surface rainfall intensity, CC BY-SA 4.0, drawn from it alone): the frames are the five-minute steps up to the newest its API names; a frame is the GeoTIFF its API links to, the link followed only to that frame's file on the DPC's S3 bucket (`src/weather/dpc/`). Both radars share `src/weather/radar/` (store, classes, drawing, routes) and differ only in their source. |
| `GET /s/<id>` · `/s/<id>.gpx` | The public share page and the raw GPX, on `velorki.com`. No auth. |

Everything under `/ai/*`, `/weather/*`, `POST /share` and `POST /weather` requires
`Authorization: Bearer <revenuecat_app_user_id>` and an active entitlement.
`/oauth/*` and `/proxy/*` are free, since Strava's API Policy does not allow
charging for its functionality (Ride with GPS is treated the same): the token
routes are limited per IP, and `/proxy/*` takes the app's install id as the
bearer, only as a rate-limit key (missing or malformed: 400
`invalid_request`). What authenticates a pass-through call is the wrapped
token, which only this relay can open.

### Wrapped tokens

The phone never holds a Strava or Ride with GPS token in clear. The token
routes encrypt `access_token` and `refresh_token` with AES-256-GCM under
`TOKEN_WRAP_KEYS` before answering (`v1.<kid>.<nonce>.<ciphertext>`, the
service and the token kind as additional data), the phone stores that, and
every service call goes through `/proxy/<service>/…` with the wrapped token in
`X-Velorki-Token`. The relay limits per IP, then per install id, refuses
anything off the allowlist, unwraps in memory, forwards with `Authorization: Bearer`, streams
the answer back and keeps nothing. A token that arrived under an older key is
re-wrapped with the current one and returned in `X-Velorki-Token-Rewrapped`;
the phone replaces what it stored. A call leaves nothing behind but its
per-IP and per-install rate-limit windows; the host's per-route metrics give the totals.

### Conventions

- Errors always look like
  `{"error": {"code": "...", "message": "...", "retry_after_s": 30}}`.
  Codes: `invalid_request` (400), `authorization_revoked` (400, Strava refused
  a refresh token: the rider has to connect again), `not_entitled` (401), `consent_required`
  (403), `not_found` (404), `rate_limited` (429), `upstream_error` (502),
  `unavailable` (503).
- `X-Request-Id` is echoed when it is short and safe (≤128 chars, `[\w.:@/+-]`)
  and generated otherwise; it appears on every response and in every log line
  for that request.
- `X-Velorki-Client` (e.g. `android/1.0.0+1`) is logged when present.
- Every API-host response is `cache-control: no-store`, stamped by `withApi`
  on anything that does not bring its own policy - `POST /ai/plan` keeps the
  `no-cache, no-transform` an event stream needs. The proxy sets a policy only
  on the answers it produces itself. The share page is `public, max-age=300`
  and the GPX `public, max-age=3600`.
- Handler order is the Fastify one, with one addition in front: the per-IP
  rate limit → body → entitlement → consent → per-rider rate limit → handler.
  `POST /share` (60 per hour per IP), `POST /ai/plan` (60 per hour per IP)
  and `POST /weather` (120 per hour per IP) charge that first limit before
  reading up to 3 MB, 1 MB and 64 KB respectively, so an unauthenticated
  caller cannot keep the workers buffering.

### Rate limits are fixed windows

The Fastify relay used per-process token buckets, which two cluster workers
cannot share. The numbers are unchanged; the shape is not. A limit of "10 per
minute" now allows 10 requests inside one wall-clock minute and resets at its
boundary, with no burst credit carried over, and `Retry-After` is the number of
seconds left in the window that rejected the request. The counters live in
`@orkify/cache`, so the 11th request in a minute is refused whichever worker
answers it.

The same `Counters` interface (`incr` / `get` / `set`, see
[`src/server/counters.ts`](./src/server/counters.ts)) carries the entitlement
cache (600 s entitled, 60 s not), the daily LLM spend, the weather forecast
cache and the share-sweep election. Nothing in it has to survive a restart.

### Privacy notes

These are deliberate, and worth keeping that way in a fork:

- `POST /ai/plan` requires `X-AI-Consent: 1` on **every** request. There is no
  server-side memory of consent.
- The prompt sent to the model never contains the `app_user_id`, and start
  coordinates are rounded to two decimals (~1 km) server-side as well as in the
  app.
- `POST /weather` refuses a coordinate finer than three decimals (the app
  sends a 0.025° grid), sends weather services nothing but grid points and our
  User-Agent, and logs counts only, never a cell.
- Share rows carry no link to the rider who created them. The 10-character id
  is the only capability, and rows expire after 365 days.
- The share page is `noindex`, carries no third-party script source at all
  (MapLibre is bundled from npm) and loads only OpenFreeMap tiles.
- Tokens and secrets are never logged; `authorization` and `cookie` are
  redacted in the pino config, and upstream error messages are scrubbed of the
  client secret before being echoed. The pass-through logs the service, the
  operation, the status and the time, never a header, a body or an error
  message.
- Service tokens exist in clear only inside one pass-through request. The
  phone holds them wrapped, so a copy of the phone's storage is useless
  without this relay's key.

## Configuration

All configuration comes from the environment. See [.env.example](./.env.example)
for the complete, documented list.

Missing integrations degrade rather than crash the app:

| Missing | Effect |
| --- | --- |
| `STRAVA_CLIENT_ID` / `STRAVA_CLIENT_SECRET` | `/oauth/strava/*` → 503 `unavailable` |
| `RWGPS_CLIENT_ID` / `RWGPS_CLIENT_SECRET` | `/oauth/rwgps/*` → 503 `unavailable` |
| `TOKEN_WRAP_KEYS` | the token routes and `/proxy/*` → 503 `unavailable` |
| `LLM_BASE_URL` / `LLM_MODEL` | `/ai/plan` → 503, `/health` reports `llm: "unconfigured"` |
| `BROUTER_URL` | `/health` reports `brouter: "unconfigured"` |
| `REVENUECAT_SECRET_KEY` (in live mode) | every authenticated route → 503 `unavailable` |
| `APPLE_TEAM_ID` | `/.well-known/apple-app-site-association` → 404 |
| `ANDROID_CERT_SHA256` | `/.well-known/assetlinks.json` → 404 |

`REVENUECAT_MODE=stub` makes everyone entitled. That is the right setting for a
fork or for local development, and the wrong one for anything public.

## Running it

```sh
npm install
cp .env.example .env.local   # then fill in what you need
npm run dev
```

A useful `.env.local` for development:

```sh
DEV_HOSTS=1
COUNTERS=memory
REVENUECAT_MODE=stub
SHARE_DB_PATH=./data/share.sqlite
PUBLIC_BASE_URL=http://localhost:3000
TOKEN_WRAP_KEYS=dev:<32 random bytes, base64>
```

Then `http://localhost:3000/` is the site, `http://localhost:3000/__api/health`
(or `http://api.localhost:3000/health`) is the relay, and a share created
through `POST /__api/share` is readable at `http://localhost:3000/s/<id>`.

| Script | What it does |
| --- | --- |
| `npm run dev` | `next dev` |
| `npm run build` | `next build` (standalone) plus the asset copy |
| `npm start` | `node .next/standalone/server.js` |
| `npm run start:cluster` | `orkify run` with two workers on port 3100, the same flags the VPS uses, to see the shared counters work |
| `npm run lint` | ESLint (flat config, typescript-eslint, type-checked rules) |
| `npm run typecheck` | `tsc --noEmit` |
| `npm test` | Vitest; upstreams are mocked, nothing touches the network |
| `npm run check:deps` | Fails if any runtime dependency has a `binding.gyp` or an install script |
| `npm run check:pages` | After a build: fails if a prerendered page has a title over 70 characters, a picture without alt text, no description or not exactly one `<h1>` (what a search engine's site scan reports) |
| `npm run locales` | Regenerates `src/i18n/locales.generated.ts` from `messages/*.json`; run it after adding a catalogue |

## Tests

`npm test` runs the whole suite in `test/`. Everything is handler level: a test
imports the route module and calls its exported `GET`/`POST` with a real
`Request`, so what is asserted is the same object the runtime produces.

| File | What it covers |
| --- | --- |
| `helpers.ts` | `withEnv()` installs a whole set of singletons - config from an explicit env map, `MemoryCounters`, a `:memory:` SQLite store, an injected model factory - and tears them down again. Also the mock language models, `parseSse()`, `sampleGpx()`, `revenueCatResponse()`. |
| `health.test.ts` | `/health` body, HEAD, the 60 s BRouter probe cache, request id echo/mint. |
| `oauth.test.ts` | Both providers: passthrough, allowlist, secret scrubbing, upstream failures, 501 for RwGPS refresh. |
| `entitlement.test.ts` | Bearer parsing, stub and live mode, positive/negative cache TTLs, "upstream failure is not cached as not entitled". |
| `ratelimit.test.ts` | The 429 through the HTTP layer, `Retry-After`, `CLIENT_IP_HEADER` keying, `clientIp()`. |
| `counters.test.ts` | `MemoryCounters` TTL semantics and the fixed window across **two** `Counters` consumers on one backend: the 11th call in a minute is denied whichever one makes it. |
| `share.test.ts` | Create, validate, rate limit, the GPX route and its headers, expiry, the store, the page's formatting. |
| `ai.test.ts` | Consent, budget, validation, the `route_request` / `text` / `done` / `error` events, coordinate rounding. |
| `body.test.ts` | `readJsonBody`: content-length, streamed limit with cancel, empty, non-JSON, wrong content type. |
| `sse.test.ts` | Headers, the `: open` preamble, `: ping` every 20 s under fake timers, abort on `request.signal` and on stream cancel. |
| `proxy.test.ts` | The host gate, the JSON 404 message, `/s/` id validation and the `.gpx` rewrite, the 308, request id, cache headers, `config.matcher`, and that every rewrite stays on the origin Next built the request URL from. Uses `next/experimental/testing/server`. |
| `prompts.test.ts` | Both system prompts load from `src/ai/prompts` without their SPDX header. |
| `wellknown.test.ts` | The association files, configured and unconfigured. |
| `contract/sse.test.ts` | Replays the three `text/event-stream` examples from `openapi.yaml` byte for byte. |
| `weather.test.ts` · `weather-parse.test.ts` | `/weather` against stubbed upstreams (`fixtures/weather/`): gate, routing, units, MET interpolation, fallback, cache and `If-Modified-Since`, the MET concurrency cap, logs without coordinates; the parsers on their own. |
| `opera.test.ts` | The OPERA radar: the classes against the app's legend, the projection against EPSG's worked example, decoding a GeoTIFF built at test time in the composite's projection, the clutter filter, a known place on its cell, the store's single fetch across workers through the shared cache, its versioned keys and TTL, the oversize fallback and the failure back-off, and both routes' gate, limits and validation. |
| `dpc.test.ts` | The DPC radar: the projection against EPSG's worked example, decoding a GeoTIFF built at test time with the real files' GeoKeys, a known place on its cell, no clutter filter, the API's answers read and its links checked (host, scheme, key, path), the store's single fetch across workers and its back-off, and both routes' gate, limits apart from OPERA's, and validation. |
| `contract/weather.test.ts` | The `/weather` examples and a real answer against `openapi.yaml`'s schemas, with the keywords the app's checker knows. |
| `sharepage.test.tsx` | The page's markup and escaping, and `loadShare()`: live, unknown, malformed and expired ids. |
| `blog.test.ts` | The blog over `fixtures/blog/`: front-matter checks, drafts, one-language posts, key pairs and hreflang, the indexing rule, feeds, the language switcher's targets, BlogPosting, pictures (alt text, size, media URLs). |
| `blogpages.test.tsx` | The blog's pages' metadata and `notFound`, the switcher's markup, and the proxy: real 404s for a post under another language, the English feed at `/blog/feed.xml`, the GPX pass-through. |

One thing the suite cannot assert is an HTTP status Next owns. After a change
to the share page or to the proxy's share branch, check it by hand against a
build:

```sh
npm run build
HOSTNAME=127.0.0.1 DEV_HOSTS=1 REVENUECAT_MODE=stub COUNTERS=memory npm start
curl -so /dev/null -w '%{http_code}\n' http://127.0.0.1:3000/s/AbCdEf0123   # 404
```

`npm start` reads no `.env` file, so every variable has to be on the line.
`HOSTNAME` belongs there too: it is what the deployment binds (`orkify.yml`),
and Next builds the URL the proxy sees from it. Left out, the server binds
`0.0.0.0` and a rewrite that would be broken in production resolves fine here -
which is how the landing page's 404 got past this check once.

An unknown or expired link has to be **404**, not a 200 carrying the "no longer
available" page: under `cacheComponents` the page streams a static shell before
its own `notFound()` runs, so the proxy settles it first.

## Layout

```
src/
  proxy.ts            host gate, request id, /s/* handling, next-intl
  instrumentation.ts  boot log, cache configure, share-sweep election
  config.ts hosts.ts  zod-validated environment; the API route table
  server/             api (the withApi wrapper), body, sse, counters,
                      ratelimit, entitlement, oauth, errors, log, requestid,
                      singletons
  ai/                 provider (the single getModel switch point), plan,
                      describe, schema, prompts/*.md
  share/              sqlite store, presentation helpers
  weather/            forecast router, one module per provider; radar/, the
                      relay's radars (store, classes, drawing, routes);
                      opera/ and dpc/, their sources (listing, decoding)
  app/(api)/          health, oauth/*, ai/plan, share, weather
  app/(share)/         the share document root, its not-found body, and
  app/(share)/s/[id]/  the share page, its map, and the gpx route
  app/(share)/s/gone/  the 404 the proxy rewrites a dead link to
  app/(site)/         the website, and the .well-known association files
test/                 vitest suites, all upstreams mocked
```

The system prompts are plain Markdown in `src/ai/prompts/`, versioned by
filename (`plan.v1.md`), read at runtime from `process.cwd()` and traced into
the standalone output by `outputFileTracingIncludes`. Editing them needs no code
change.

## Deployment

See `docs/DEPLOY_WEB.md` in the repository root for the VPS, Cloudflare and
Orkify setup, with a choice of reverse proxy: step 4a is Caddy on a box of its
own, step 4b is `deploy/web/velorki.nginx.conf` on a box that already runs nginx
for another site. The parts that matter here:

- Entry point `node .next/standalone/server.js`, configuration from
  `process.env` only, health check `GET /health`.
- `SHARE_DB_PATH` must point at a **persistent volume** outside the release
  tree. On ephemeral storage every deploy silently breaks every share link.
- `TRUST_PROXY=1` and `CLIENT_IP_HEADER=cf-connecting-ip` only when the origin
  is firewalled to the proxy that sets them. `CLIENT_IP_HEADER` is read only
  when `TRUST_PROXY=1`; without it every caller shares the key "unknown".
- Worker `0` runs the daily share sweep; the others do not.
- Merging `main` into the `production` branch runs
  `.github/workflows/web-deploy.yml`, which re-runs this directory's checks and
  then `npx orkify deploy upload .`. That **publishes an artifact and stops**;
  the deploy itself is a Deploy Now in the Orkify dashboard. The agent then
  unpacks, `npm ci`s, builds and rolling-reloads — so the **build happens on
  the server**.

**Keep this app free of native dependencies.** No `node-gyp`, no
`better-sqlite3`, no `sharp`, no packages with install scripts: it must stay a
plain `node server.js` on a stock runtime, which is also what makes it cheap for
someone to self-host a fork. `npm run check:deps` is the guard; run it in CI.

## Website

`velorki.com` itself: a marketing landing page, the end-user guide, the blog,
the three legal pages, and the download page. App Router pages under
`src/app/(site)/[locale]/`, Tailwind 4 for the styling, next-intl for the
locales, and everything the app's own look needs (Barlow Condensed, Manrope,
the five accents) taken from `app/lib/app/theme.dart`.

| Where | What |
| --- | --- |
| `src/app/(site)/[locale]/` | the pages: landing, `plus`, `download`, `docs/[[...slug]]`, `blog` (index, `[slug]`, `category/[category]`, `authors/[author]`, `feed.xml`), `credits`, `privacy`, `terms`, `imprint` |
| `src/app/(site)/blog-media/` | the pictures and GPX files beside a post, served from its folder in `content/` |
| `src/app/fonts/` | the two typefaces, pinned woff2 subsets, with their licences |
| `content/<locale>/` | the Markdown behind `/docs` and the legal pages - see [content/README.md](./content/README.md) |
| `messages/<locale>.json` | the UI strings; `src/i18n/locales.generated.ts` lists the locales that exist |
| `src/components/` | header, footer, docs navigation, the phone frame, the appearance and locale switchers |
| `src/site/` | content loading, the Markdown pipeline, SEO helpers, the screenshot manifest |
| `public/screenshots/<lang>/<mode>-<accent>/` | written by `app/tool/screenshots.sh`; a missing file renders as a labelled placeholder |

**The fonts are in the repository.** `src/app/fonts/` holds the upstream latin
subsets of the two families, as woff2, with the Open Font Licence of each
beside them: Barlow Condensed v13 in semibold and bold, and Manrope v20, one
variable file that serves all three weights the layout asks for. They are the
exact files Google Fonts serves a current browser, fetched once on 2026-09-24
and pinned here, and the layout loads them with `next/font/local`.

Pinned rather than fetched, because `next/font/google` downloads the faces
while the site compiles: a runner that cannot reach `fonts.googleapis.com`
fails the whole build rather than falling back, which is what happened in CI.
Nothing about what the site renders changed - same families, same five
weights, same latin subset the layout asked for before.

To update them, request the CSS with a browser user agent, which is what makes
Google answer with woff2 rather than TrueType:

```
curl -sH 'User-Agent: Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0 Safari/537.36' \
  'https://fonts.googleapis.com/css2?family=Barlow+Condensed:wght@600;700&family=Manrope:wght@400;500;700&display=swap'
```

then download the `latin` block's `src: url(...)` for each face. Only latin:
the two characters the docs use outside it, an arrow and an almost-equal sign,
are in no subset of either family and fall back to the system stack anyway.

**The screenshots follow the site.** A reader on a light page sees the app in
light, one on a dark page sees it dark: `src/site/appearance.ts` resolves the
look from the palette the page is painted in (`data-theme` on `<html>`, else
`prefers-color-scheme`), and `components/Appearance.tsx` reads that through the
same `useSyncExternalStore` the theme switch uses, plus a `MutationObserver`, so
flipping the header switch swaps every phone frame. Picking a side in the
appearance switcher above the feature tour overrules it for that page view and
is not remembered. Which accent chips work is a question about the files: the
landing page reads the looks that exist under `public/screenshots` for its
locale (`src/site/screenshot-files.ts`, English fallback included) and hands
that set to the provider, so a chip is disabled only where the pipeline has
captured nothing, and the chosen accent comes back as soon as a mode has it.
The server has no theme knowledge and renders the app's own default look
(`dark-volt`); the client corrects it during hydration, which costs one frame.

Pages are prerendered per locale. English is unprefixed (`localePrefix:
'as-needed'`), so `/docs` is English and `/de/docs` German; `src/site/paths.ts`
is the single place that knows that rule, and every canonical URL, hreflang and
Open Graph tag is built through it.

**The header** is one row at every width. From `md` it is the wordmark, the
links, the theme switch, the language menu and the Download pill, with the
GitHub word and the language's full name held back until `lg` so the German
labels still fit a 768 px screen. Below `md` the links and the pill move into a
`<details>` menu behind a hamburger, the theme switch becomes one button that
cycles System - Light - Dark, and the language menu is the globe plus the code:
three 44 px controls and the wordmark, which is what a 320 px screen holds. The
disclosure is the browser's own, so the menu opens with JavaScript off; the
panel hangs off the header, which is `overflow-x-clip` as a guard the layout
does not rely on. `components/HeaderMenu.tsx` is the markup, apart from
`SiteHeader.tsx` so a test can render it.

**The docs menu** is one tree, built from the same headings the Markdown
pipeline already collects (`collectHeadings` in `src/site/markdown.ts`): every
page in front-matter order, and under the open page its own `h2`s with the
`h3`s nested a step further, as plain `#anchor` links. From `lg` it is the
sticky left column with its own scroller; below `lg` it is a closed disclosure
above the article, summarised by the page and the section the reader is in.
`components/TocSpy.tsx` is the only script involved and renders nothing: an
IntersectionObserver over the article's headings marks the section in view
(`data-active`, `aria-current="location"`), smooths the jump, and closes the
disclosure once a section has been chosen. The list itself is static markup, so
the page still works with JavaScript off; a page with fewer than two headings
gets no section list at all. `--scroll-offset` in globals.css is the single
place that says how far below the sticky header an anchored heading lands.

**Adding a docs page.** Write `content/en/docs/<slug>.md` with `title`,
`description` and `order` in the front matter, and finish it with a `## Related`
list. Nothing else: the route, the sidebar, the sitemap and the previous/next
links all come from the file. Commit the English file only - German arrives
through Crowdin. The house style and the front-matter reference are in
[content/README.md](./content/README.md).

**SEO artefacts**, all generated, none hand-maintained:

| Route | Source |
| --- | --- |
| `/sitemap.xml` | `src/app/sitemap.ts` - every page in every locale, with hreflang alternates; blog posts in their own language only (`src/site/blog-pages.ts`) |
| `/blog/feed.xml`, `/de/blog/feed.xml` | RSS 2.0 per locale: its own posts, and outside English the English ones |
| `/robots.txt` | `src/app/robots.ts` - `/s/` disallowed, the sitemap announced |
| `/llms.txt`, `/llms-full.txt` | `src/app/llms*.txt/route.ts` - the guide (and the English blog posts) as one plain-text file for assistants |
| `/manifest.webmanifest` | `src/app/manifest.ts` |
| `/og-card`, `/de/og-card` | the Open Graph card, drawn per locale with `next/og` |
| JSON-LD | `src/site/jsonld.ts`: Organization, WebSite, MobileApplication, TechArticle, BlogPosting, BreadcrumbList, FAQPage |

**Running just the site.** `npm run dev` and open `http://localhost:3000/`;
nothing on the site half needs an API key or a database. `next dev` sets
`DEV_HOSTS=1` by itself; a production build (`npm start`) needs it in the
environment to serve the site on localhost.

**The blog** is `content/<locale>/blog/`, read by `src/site/blog.ts`; the
front matter and the rules are in [content/README.md](./content/README.md#blog).
Posts are not translated: each exists in its own language only, and a version
in another language is paired with it by `key` (hreflang, sitemap alternates,
and the language switcher, which on a post links that version or the other
language's blog index; `src/site/blog-switch.ts`). A language's blog index,
category and author pages are `noindex, follow` and out of the sitemap until it
has a published post of its own; English is always indexed. A post without a
cover is shared with the site's card drawn with its title
(`[locale]/blog/[slug]/og-card`). Unknown blog URLs, and a post asked for under
another language, are settled in the proxy like docs slugs.

Translation workflow: [docs/LOCALISATION.md](../docs/LOCALISATION.md).
Deployment: [docs/DEPLOY_WEB.md](../docs/DEPLOY_WEB.md).
