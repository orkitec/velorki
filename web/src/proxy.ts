// SPDX-License-Identifier: AGPL-3.0-only
import { NextResponse, type NextRequest } from 'next/server';
import { routing } from '@/i18n/routing';
import { blogRouteExists, FEED_PATH, MEDIA_PREFIX } from '@/site/blog';
import { docSlugs } from '@/site/content';
import { getConfig, getStore } from '@/server/singletons';
import { requestIdFrom, REQUEST_ID_HEADER } from '@/server/requestid';
import { errorBody } from '@/server/errors';
import { applyCors, preflightHeaders } from '@/server/cors';
import { isApiRoute, parseSharePath, resolveHost, SHARE_ID_RE } from '@/hosts';

/**
 * The single front door for both hosts.
 *
 * Next 16 calls this file's default export for every matched request, in the
 * Node runtime. It does what the route handlers and pages cannot do for
 * themselves: refuse a request whose Host is neither the api nor the site,
 * answer the api host's JSON 404 for an unknown (method, path), turn
 * `/s/<id>.gpx` into the `/s/<id>/gpx` route while rejecting a malformed id,
 * settle whether a share still exists so the 404 is a real one, settle the same
 * way whether a docs slug or a blog post exists, and run next-intl's locale
 * negotiation for the website.
 *
 * `cache-control` is only ever set on a response this file *produces*: the
 * JSON errors, the 308, the share page and the rewrite to `/s/gone`. A
 * response a route handler or a page produces keeps its own policy - `withApi`
 * stamps `no-store` on the api host, and the SSE route sends
 * `no-cache, no-transform`.
 */

/**
 * next-intl's middleware is pulled in on first use rather than at module load:
 * the api host never needs it, and its package is published as ESM that only
 * resolves inside a bundler.
 */
let intl: ((request: NextRequest) => NextResponse) | undefined;

async function localeMiddleware(request: NextRequest): Promise<NextResponse> {
  intl ??= (await import('next-intl/middleware')).default(routing);
  return intl(request);
}

/**
 * Site-wide files that exist at one fixed path in one language. They are served
 * as-is: no locale negotiation (a `Vary`-less redirect of `/robots.txt` to
 * `/de/robots.txt` would be a bug), no share handling. They carry a file
 * extension, so the matcher below names them one by one; without that they
 * would skip the proxy entirely and answer 200 on the api host too.
 */
const SITE_FILES = [
  '/robots.txt',
  '/sitemap.xml',
  '/llms.txt',
  '/llms-full.txt',
  '/manifest.webmanifest',
];

/**
 * Where an unknown or expired `/s/<id>` is rewritten. A static page that only
 * calls `notFound()`, so the answer is a real 404 rather than a streamed soft
 * one. Unreachable from outside: `gone` is not a well-formed share id, so a
 * direct request for it gets the JSON 404 below.
 */
const SHARE_GONE_PATH = '/s/gone';

/**
 * The segment an unknown `/docs/<slug>` is rewritten to, for the same reason as
 * `SHARE_GONE_PATH`: under `cacheComponents` a `notFound()` inside the docs
 * catch-all lands after the 200 has been committed, so every misspelt docs URL
 * answers 200 with a not-found body, a canonical of its own and
 * `robots: index`.
 *
 * `/<locale>/_missing` matches no route at all, so the router answers a real
 * 404 - the same answer any other unknown URL on the site gets. A page of our
 * own that only calls `notFound()` (what `/s/gone` is) cannot do the job here:
 * the `[locale]` layout awaits its params, so the static shell, 200 and all, is
 * committed before any page under it runs. `_missing` is not a well-formed
 * slug or locale (`SEGMENT_RE` in site/content.ts), so nothing can ever claim
 * the path.
 */
const DOCS_MISSING_SEGMENT = '_missing';

/**
 * The English docs slugs, read from the content directory once per process.
 * Module state does not survive a proxy reload in development, so the cache
 * hangs off `globalThis`; the set is a dozen short strings.
 */
function docSlugSet(): ReadonlySet<string> {
  // In development the content directory changes under a running server, so
  // the set is read fresh; the cache is for production, where it never changes.
  if (process.env.NODE_ENV === 'development') return new Set(docSlugs());
  const store = globalThis as typeof globalThis & { __velorkiDocSlugs?: ReadonlySet<string> };
  store.__velorkiDocSlugs ??= new Set(docSlugs());
  return store.__velorkiDocSlugs;
}

/**
 * The rewrite target for a docs URL that is not a page, or null when the path
 * is a real docs page - or not a docs path at all.
 *
 * `/docs`, `/<locale>/docs` and `/<locale>/docs/<known slug>` pass; one unknown
 * slug and anything deeper than one segment do not. The locale prefix is kept,
 * so the request never leaves the language it arrived in.
 */
function docsNotFoundPath(pathname: string): string | null {
  const segments = pathname.split('/').filter((segment) => segment !== '');
  const prefixed = segments[0] !== undefined && (routing.locales as readonly string[]).includes(segments[0]);
  const locale = prefixed ? segments[0]! : routing.defaultLocale;
  const rest = prefixed ? segments.slice(1) : segments;
  if (rest[0] !== 'docs') return null;
  const slug = rest.slice(1);
  if (slug.length === 0) return null;
  if (slug.length === 1 && docSlugSet().has(slug[0]!)) return null;
  return `/${locale}/${DOCS_MISSING_SEGMENT}`;
}

/** A path's locale prefix, if it has one, and the rest. */
function splitLocale(pathname: string): { locale: string; prefixed: boolean; rest: string[] } {
  const segments = pathname.split('/').filter((segment) => segment !== '');
  const prefixed = segments[0] !== undefined && (routing.locales as readonly string[]).includes(segments[0]);
  return {
    locale: prefixed ? segments[0]! : routing.defaultLocale,
    prefixed,
    rest: prefixed ? segments.slice(1) : segments,
  };
}

/**
 * The same for the blog: `/blog/<slug>` is a page only in the language the
 * post was written in (src/site/blog.ts), so `/de/blog/<english-slug>` is
 * rewritten to the missing segment like an unknown docs slug, and so is a
 * category or author that does not exist. Null for every real blog page and
 * for anything outside the blog.
 */
function blogNotFoundPath(pathname: string): string | null {
  const { locale, rest } = splitLocale(pathname);
  if (rest[0] !== 'blog') return null;
  return blogRouteExists(locale, rest.slice(1)) ? null : `/${locale}/${DOCS_MISSING_SEGMENT}`;
}

/**
 * `/blog/<slug>` (and its `og-card`) is an English post at the one address it has (only English
 * goes unprefixed), so it is served as it is, never negotiated: next-intl
 * would send a reader whose cookie or browser says German to
 * `/de/blog/<slug>`, which does not exist, because a post is a page only in
 * the language it was written in. That is exactly the link the other
 * languages' blogs give for an English post. Returns the internal route, or
 * null for anything else; the index, categories and authors exist in every
 * language and keep the negotiation.
 */
function englishPostTarget(pathname: string): string | null {
  const { prefixed, rest } = splitLocale(pathname);
  if (prefixed || rest[0] !== 'blog') return null;
  // The post, or its share image; `category/<x>` and `authors/<x>` are three
  // segments too, but not a post's.
  const post = rest.length === 2 || (rest.length === 3 && rest[2] === 'og-card');
  if (!post || rest[1] === 'category' || rest[1] === 'authors') return null;
  return `/${routing.defaultLocale}/${rest.join('/')}`;
}

/**
 * The blog's feeds carry an extension, so the matcher names them, and the
 * English one is mapped here: `/blog/feed.xml` is always the English feed. A
 * feed reader's Accept-Language must not redirect it to another language's
 * feed, which next-intl's negotiation would. Returns the route to rewrite to,
 * `next` for a prefixed feed that is served as it is, or null.
 */
function feedTarget(pathname: string): string | null {
  if (pathname === FEED_PATH) return `/${routing.defaultLocale}${FEED_PATH}`;
  const { locale, prefixed, rest } = splitLocale(pathname);
  if (prefixed && locale !== routing.defaultLocale && `/${rest.join('/')}` === FEED_PATH) return 'next';
  return null;
}

/**
 * Where `<OrkifyErrorCapture />` posts the browser's errors. A route of the
 * site only: the api host has no pages to report from, and `isApiRoute` does
 * not list it, so there it is the JSON 404 like any other unknown path.
 */
const ERROR_REPORT_PATH = '/orkify/errors';

/** Paths the site serves as-is: no locale prefix, no share handling. */
function isPassThrough(pathname: string): boolean {
  return (
    pathname === '/.well-known' ||
    pathname.startsWith('/.well-known/') ||
    pathname.startsWith('/well-known/') ||
    pathname === ERROR_REPORT_PATH ||
    // A blog post's files; a `.gpx` is the one extension the matcher keeps.
    pathname.startsWith(`${MEDIA_PREFIX}/`) ||
    SITE_FILES.includes(pathname)
  );
}

/**
 * Locale negotiation reads `Accept-Language` and the `NEXT_LOCALE` cookie, so
 * the answer to an unprefixed path varies by both: `/` is the English page for
 * one visitor and a 307 to `/de` for another. Without this a shared cache
 * could hand the German redirect to an English reader. Existing entries are
 * kept - next-intl sets one of its own.
 *
 * This survives on the redirect, which is the response that matters: Next
 * replaces `Vary` wholesale on a rendered page with its own RSC list, and
 * neither a proxy header nor a `headers()` rule in next.config can add to it.
 * That is also why docs/DEPLOY_WEB.md forbids Cloudflare's "Cache Everything"
 * on the site host.
 */
function addVary(response: NextResponse, names: readonly string[]): void {
  const present = (response.headers.get('vary') ?? '')
    .split(',')
    .map((value) => value.trim())
    .filter((value) => value !== '');
  const seen = new Set(present.map((value) => value.toLowerCase()));
  for (const name of names) {
    if (seen.has(name.toLowerCase())) continue;
    present.push(name);
    seen.add(name.toLowerCase());
  }
  response.headers.set('vary', present.join(', '));
}

/**
 * Whether the visitor picked another language in the header, the one thing
 * that may set NEXT_LOCALE: the privacy policy says so, in the words that make
 * the cookie need no consent. next-intl alone also sets it when a page is
 * opened in another language than the browser's, through a link from anywhere.
 *
 * The switcher's links are plain and always prefixed (`switchPath`), so a
 * switch is a prefixed path asked for from a page of ours in another language.
 * A browser that hides the referrer still says `same-origin`; there the
 * languages cannot be compared, and the switch has to keep working.
 */
function isLanguageSwitch(request: NextRequest): boolean {
  const target = splitLocale(request.nextUrl.pathname);
  if (!target.prefixed) return false;
  const referer = request.headers.get('referer');
  if (referer === null) return request.headers.get('sec-fetch-site') === 'same-origin';
  if (!URL.canParse(referer)) return false;
  const from = new URL(referer);
  return from.host === request.headers.get('host') && splitLocale(from.pathname).locale !== target.locale;
}

/** Takes back the cookie next-intl set; its second header is Next's own copy. */
function dropCookies(response: NextResponse): void {
  response.headers.delete('set-cookie');
  response.headers.delete('x-middleware-set-cookie');
}

/**
 * The absolute URL a rewrite of `path` must carry.
 *
 * Next decides whether a proxy rewrite is internal or a request to another
 * origin by comparing the origin of `x-middleware-rewrite` with the origin it
 * built the incoming request URL from - `http://<HOSTNAME>:<PORT>` for the
 * standalone server. `request.nextUrl` is a `NextURL`, and a `NextURL`
 * rewrites every loopback hostname to the literal `localhost`
 * (`REGEX_LOCALHOST_HOSTNAME` in next/dist/server/web/next-url.js), so with
 * `HOSTNAME=127.0.0.1` a rewrite resolved against it comes out as
 * `http://localhost:<PORT>/...` while Next compares against
 * `http://127.0.0.1:<PORT>/...`. The origins differ, Next calls the rewrite
 * external and re-issues the whole request over loopback HTTP with
 * `Host: localhost:<PORT>` - which this file's own host gate then answers with
 * the api host's JSON 404. `request.url` is the string Next built, untouched,
 * which is what `skipProxyUrlNormalize` in next.config.ts is on for.
 */
function rewriteTarget(path: string, request: NextRequest): URL {
  return new URL(path, request.url);
}

function jsonResponse(status: number, body: unknown, requestId: string): NextResponse {
  return new NextResponse(JSON.stringify(body), {
    status,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'cache-control': 'no-store',
      [REQUEST_ID_HEADER]: requestId,
    },
  });
}

/** Forward the settled request id so the handler echoes the same value. */
function forwardHeaders(request: NextRequest, requestId: string): Headers {
  const headers = new Headers(request.headers);
  headers.set(REQUEST_ID_HEADER, requestId);
  return headers;
}

export default async function proxy(request: NextRequest): Promise<NextResponse> {
  const config = getConfig();
  const origin = request.headers.get('origin');
  if (origin !== null && config.CORS_ORIGINS.length > 0) {
    const host = resolveHost(
      config,
      request.headers.get('host'),
      request.nextUrl.pathname,
      request.headers,
    );
    if (host.role === 'api') {
      if (request.method === 'OPTIONS') {
        const allow = preflightHeaders(config.CORS_ORIGINS, host.pathname, origin);
        if (allow !== null) {
          return new NextResponse(null, {
            status: 204,
            headers: {
              ...allow,
              'cache-control': 'no-store',
              [REQUEST_ID_HEADER]: requestIdFrom(request.headers),
            },
          });
        }
      }
      // Every answer on a browser-facing api route, errors included.
      const response = await route(request);
      applyCors(response, config.CORS_ORIGINS, host.pathname, origin);
      return response;
    }
  }
  return route(request);
}

async function route(request: NextRequest): Promise<NextResponse> {
  const config = getConfig();
  const url = request.nextUrl;
  const requestId = requestIdFrom(request.headers);
  const host = resolveHost(config, request.headers.get('host'), url.pathname, request.headers);

  /* ------------------------------------------------------------- unknown */

  if (host.role === 'unknown') {
    return jsonResponse(404, errorBody('not_found', 'Not found.'), requestId);
  }

  /* ----------------------------------------------------------- api host */

  if (host.role === 'api') {
    // Links handed out before the split still point at the api host.
    const share = parseSharePath(host.pathname);
    if (share !== null) {
      const target = new URL(`https://${config.SITE_HOST}${url.pathname}${url.search}`);
      return NextResponse.redirect(target, {
        status: 308,
        headers: { [REQUEST_ID_HEADER]: requestId, 'cache-control': 'no-store' },
      });
    }

    // The relay has nothing to index. A crawler asking is told so in plain
    // text: a JSON 404 here is replaced on the way out by Cloudflare's managed
    // robots.txt, a comments-only file that allows everything.
    if (host.pathname === '/robots.txt' && request.method === 'GET') {
      return new NextResponse('User-agent: *\nDisallow: /\n', {
        status: 200,
        headers: {
          'content-type': 'text/plain; charset=utf-8',
          'cache-control': 'public, max-age=86400',
          [REQUEST_ID_HEADER]: requestId,
        },
      });
    }

    if (!isApiRoute(request.method, host.pathname)) {
      return jsonResponse(
        404,
        errorBody('not_found', `No route for ${request.method} ${host.pathname}${url.search}.`),
        requestId,
      );
    }

    const headers = forwardHeaders(request, requestId);
    const response = host.rewritten
      ? NextResponse.rewrite(rewriteTarget(`${host.pathname}${url.search}`, request), {
          request: { headers },
        })
      : NextResponse.next({ request: { headers } });
    response.headers.set(REQUEST_ID_HEADER, requestId);
    // No `cache-control` here. Setting one on a `next()`/`rewrite()` response
    // overwrites whatever the handler sends, and `POST /ai/plan` must keep its
    // `no-cache, no-transform`. `withApi` already stamps `no-store` on every
    // handler answer that does not bring a policy of its own.
    return response;
  }

  /* ---------------------------------------------------------- site host */

  if (isPassThrough(url.pathname)) {
    const response = NextResponse.next({ request: { headers: forwardHeaders(request, requestId) } });
    response.headers.set(REQUEST_ID_HEADER, requestId);
    return response;
  }

  const share = parseSharePath(url.pathname);
  if (share !== null) {
    if (!SHARE_ID_RE.test(share.id)) {
      // A malformed id never reaches the page or the database.
      return jsonResponse(404, errorBody('not_found', 'No such share.'), requestId);
    }
    const headers = forwardHeaders(request, requestId);
    if (share.gpx) {
      const response = NextResponse.rewrite(rewriteTarget(`/s/${share.id}/gpx`, request), {
        request: { headers },
      });
      response.headers.set(REQUEST_ID_HEADER, requestId);
      return response;
    }
    // Whether the share still exists is decided here, not in the page. Under
    // `cacheComponents` every dynamic route streams a static shell first, so a
    // `notFound()` inside the page lands after the 200 has been committed and
    // an expired link would answer "no longer available" with a 200. Next's
    // own guidance is to run the check in the proxy and rewrite to a not-found
    // route; `SHARE_GONE_PATH` is that route. The probe is a single indexed
    // `SELECT 1` in the same process.
    if (!getStore().has(share.id)) {
      const response = NextResponse.rewrite(rewriteTarget(SHARE_GONE_PATH, request), {
        request: { headers },
      });
      response.headers.set(REQUEST_ID_HEADER, requestId);
      response.headers.set('cache-control', 'no-store');
      return response;
    }
    const response = NextResponse.next({ request: { headers } });
    response.headers.set(REQUEST_ID_HEADER, requestId);
    // Next overrides a page's own cache headers, so the share page's policy
    // has to be set here.
    response.headers.set('cache-control', 'public, max-age=300');
    return response;
  }

  const feed = feedTarget(url.pathname);
  if (feed !== null) {
    const headers = forwardHeaders(request, requestId);
    const response =
      feed === 'next'
        ? NextResponse.next({ request: { headers } })
        : NextResponse.rewrite(rewriteTarget(feed, request), { request: { headers } });
    response.headers.set(REQUEST_ID_HEADER, requestId);
    return response;
  }

  const missing = docsNotFoundPath(url.pathname) ?? blogNotFoundPath(url.pathname);
  if (missing !== null) {
    const response = NextResponse.rewrite(rewriteTarget(missing, request), {
      request: { headers: forwardHeaders(request, requestId) },
    });
    response.headers.set(REQUEST_ID_HEADER, requestId);
    // A page that does not exist today may exist after the next deploy.
    response.headers.set('cache-control', 'no-store');
    return response;
  }

  // After the not-found check, so an unknown slug is still a real 404.
  const englishPost = englishPostTarget(url.pathname);
  if (englishPost !== null) {
    const response = NextResponse.rewrite(rewriteTarget(englishPost, request), {
      request: { headers: forwardHeaders(request, requestId) },
    });
    response.headers.set(REQUEST_ID_HEADER, requestId);
    return response;
  }

  const response = await localeMiddleware(request);
  if (!isLanguageSwitch(request)) dropCookies(response);
  response.headers.set(REQUEST_ID_HEADER, requestId);
  // Only the localised pages: the generated site files are one fixed language
  // and the share page is not localised at all.
  addVary(response, ['Accept-Language', 'Cookie']);
  return response;
}

export const config = {
  /**
   * Everything except Next's own static output and any file with an extension
   * — `.gpx` excepted, because `/s/<id>.gpx` is a route this file rewrites, and
   * the generated site files, which are routes of ours and therefore have to
   * pass the host gate like every other route.
   */
  matcher: [
    '/((?!_next/static|_next/image|.*\\.(?!gpx$)[^./]+$).*)',
    // The app-linking files carry a `.json` extension, and they are routes of
    // ours: without this line they would skip the host gate.
    '/.well-known/:path*',
    '/robots.txt',
    '/sitemap.xml',
    '/llms.txt',
    '/llms-full.txt',
    '/manifest.webmanifest',
    // The blog's feeds, one per locale.
    '/blog/feed.xml',
    '/:locale/blog/feed.xml',
  ],
};
