// SPDX-License-Identifier: AGPL-3.0-only
import { describe, expect, it, vi } from 'vitest';
import { NextRequest, NextResponse } from 'next/server';
import {
  getRedirectUrl,
  getRewrittenUrl,
  isRewrite,
  unstable_doesMiddlewareMatch,
} from 'next/experimental/testing/server';
import proxy, { config as proxyConfig } from '@/proxy';
import { SHARE_TTL_MS, ShareStore } from '@/share/store';
import { errOf, sampleGpx, withEnv } from './helpers';

/**
 * next-intl's middleware is published as ESM whose `next/server` import only
 * resolves inside a bundler, so it cannot be loaded here - which is why
 * `proxy.ts` imports it lazily in the first place. The locale branch is
 * exercised against a stand-in that answers the way next-intl does, `Vary`
 * header included, so what is asserted is the proxy's own contribution.
 */
const intl = vi.hoisted(() => ({
  /** Swapped per test; `null` is the pass-through every other test wants. */
  answer: null as null | ((request: NextRequest) => NextResponse),
}));

vi.mock('next-intl/middleware', () => ({
  default: () =>
    (request: NextRequest): NextResponse => {
      if (intl.answer !== null) return intl.answer(request);
      const response = NextResponse.next();
      response.headers.set('vary', 'accept-language');
      return response;
    },
}));

/** Run `body` with next-intl standing in as `answer`, and restore afterwards. */
async function withIntl(
  answer: (request: NextRequest) => NextResponse,
  body: () => Promise<void>,
): Promise<void> {
  intl.answer = answer;
  try {
    await body();
  } finally {
    intl.answer = null;
  }
}

/**
 * Next 16.3.5 still names the matcher helper `unstable_doesMiddlewareMatch`;
 * `proxy.ts` is the renamed middleware and uses the same `config.matcher`
 * shape, so the helper applies unchanged.
 */
function matches(url: string): boolean {
  return unstable_doesMiddlewareMatch({ config: proxyConfig, url });
}

function request(
  url: string,
  init: { method?: string; headers?: Record<string, string> } = {},
): NextRequest {
  const { host } = new URL(url);
  return new NextRequest(url, {
    method: init.method ?? 'GET',
    headers: { host, ...init.headers },
  });
}

const API = 'https://api.velorki.com';
const SITE = 'https://velorki.com';

/** A store holding exactly one live share, plus that share's id. */
function storeWithShare(): { store: ShareStore; id: string } {
  const store = new ShareStore(':memory:');
  const { id } = store.create({
    kind: 'route',
    name: 'Uetliberg loop',
    gpx: sampleGpx(3),
    summary: { distance_km: 42.4 },
  });
  return { store, id };
}

describe('config.matcher', () => {
  it('skips Next internals and static files but keeps .gpx', () => {
    expect(matches('/')).toBe(true);
    expect(matches('/health')).toBe(true);
    expect(matches('/de/docs/getting-started')).toBe(true);
    expect(matches('/s/AbCdEf0123')).toBe(true);
    expect(matches('/s/AbCdEf0123.gpx')).toBe(true);

    expect(matches('/_next/static/chunks/main.js')).toBe(false);
    expect(matches('/_next/image')).toBe(false);
    expect(matches('/favicon.ico')).toBe(false);
    expect(matches('/screenshots/dark/library.webp')).toBe(false);
    // Named explicitly: the app-linking files are routes of ours, extension
    // and all, so they have to pass the host gate.
    expect(matches('/.well-known/assetlinks.json')).toBe(true);
    expect(matches('/.well-known/apple-app-site-association')).toBe(true);
  });
});

describe('host gate', () => {
  it('404s a Host that is neither the api nor the site', async () => {
    await withEnv({}, async () => {
      const res = await proxy(request(`${API}/health`, { headers: { host: 'evil.example.com' } }));
      expect(res.status).toBe(404);
      expect(res.headers.get('cache-control')).toBe('no-store');
      expect((await errOf(res)).code).toBe('not_found');
    });
  });

  it('lets an api route through without touching its cache policy', async () => {
    await withEnv({}, async () => {
      const res = await proxy(request(`${API}/health`));
      expect(res.status).toBe(200);
      expect(isRewrite(res)).toBe(false);
      // The proxy must not stamp one here: it would overwrite the handler's,
      // and `POST /ai/plan` needs `no-cache, no-transform` to survive.
      // `withApi` is what marks a handler answer `no-store`.
      expect(res.headers.get('cache-control')).toBeNull();
    });
  });

  it('answers the Fastify JSON 404 for an unknown method or path', async () => {
    await withEnv({}, async () => {
      const cases: [string, string, string][] = [
        ['GET', `${API}/`, 'No route for GET /.'],
        ['GET', `${API}/nope`, 'No route for GET /nope.'],
        ['GET', `${API}/share`, 'No route for GET /share.'],
        ['POST', `${API}/health`, 'No route for POST /health.'],
        ['GET', `${API}/nope?a=1&b=2`, 'No route for GET /nope?a=1&b=2.'],
      ];
      for (const [method, url, message] of cases) {
        const res = await proxy(request(url, { method }));
        expect(res.status, url).toBe(404);
        const body = await errOf(res);
        expect(body.code).toBe('not_found');
        expect(body.message).toBe(message);
      }
    });
  });

  it('accepts every documented api route', async () => {
    await withEnv({}, async () => {
      const routes: [string, string][] = [
        ['GET', '/health'],
        ['HEAD', '/health'],
        ['POST', '/oauth/strava/token'],
        ['POST', '/oauth/strava/refresh'],
        ['POST', '/oauth/rwgps/token'],
        ['POST', '/oauth/rwgps/refresh'],
        ['GET', '/proxy/strava/api/v3/uploads/1'],
        ['POST', '/proxy/strava/api/v3/uploads'],
        ['GET', '/proxy/rwgps/api/v1/routes.json'],
        ['POST', '/proxy/rwgps/api/v1/trips.json'],
        ['POST', '/ai/plan'],
        ['POST', '/share'],
      ];
      for (const [method, path] of routes) {
        const res = await proxy(request(`${API}${path}`, { method }));
        expect(res.status, `${method} ${path}`).toBe(200);
      }
    });
  });

  it('404s the pass-through prefix on its own and with another method', async () => {
    await withEnv({}, async () => {
      for (const [method, path] of [
        ['GET', '/proxy/strava'],
        ['GET', '/proxy/strava/'],
        ['DELETE', '/proxy/strava/api/v3/uploads/1'],
        ['GET', '/proxy/komoot/x'],
      ] as const) {
        const res = await proxy(request(`${API}${path}`, { method }));
        expect(res.status, `${method} ${path}`).toBe(404);
      }
    });
  });

  it('treats a loopback Host as the api role so the health probe works', async () => {
    await withEnv({}, async () => {
      for (const host of ['localhost:8080', '127.0.0.1:8080', '[::1]:8080']) {
        const res = await proxy(request(`${API}/health`, { headers: { host } }));
        expect(res.status, host).toBe(200);
        expect(res.headers.get('cache-control'), host).toBeNull();
      }

      const root = await proxy(request(`${API}/`, { headers: { host: 'localhost:8080' } }));
      expect(root.status).toBe(404);
      expect((await errOf(root)).message).toBe('No route for GET /.');
    });
  });

  it('redirects old api-host share links to the site host', async () => {
    await withEnv({}, async () => {
      const res = await proxy(request(`${API}/s/AbCdEf0123?utm=x`));
      expect(res.status).toBe(308);
      expect(getRedirectUrl(res)).toBe('https://velorki.com/s/AbCdEf0123?utm=x');
      // A response the proxy produces itself does carry the policy.
      expect(res.headers.get('cache-control')).toBe('no-store');
    });
  });
});

describe('DEV_HOSTS', () => {
  it('reaches the api role through the prefix, the header and api.localhost', async () => {
    await withEnv({ DEV_HOSTS: '1' }, async () => {
      const prefixed = await proxy(request('http://localhost:3000/__api/health'));
      expect(prefixed.status).toBe(200);
      expect(isRewrite(prefixed)).toBe(true);
      expect(getRewrittenUrl(prefixed)).toBe('http://localhost:3000/health');
      expect(prefixed.headers.get('cache-control')).toBeNull();

      const header = await proxy(
        request('http://localhost:3000/health', { headers: { 'x-velorki-host': 'api' } }),
      );
      expect(header.status).toBe(200);
      expect(header.headers.get('cache-control')).toBeNull();

      const subdomain = await proxy(request('http://api.localhost:3000/health'));
      expect(subdomain.status).toBe(200);
      expect(subdomain.headers.get('cache-control')).toBeNull();
    });
  });

  it('serves the site role on plain localhost', async () => {
    const { store, id } = storeWithShare();
    await withEnv(
      { DEV_HOSTS: '1' },
      async () => {
        const res = await proxy(request(`http://localhost:3000/s/${id}`));
        expect(res.status).toBe(200);
        expect(res.headers.get('cache-control')).toBe('public, max-age=300');
      },
      { store },
    );
    store.close();
  });

  it('still 404s an unknown host in development', async () => {
    await withEnv({ DEV_HOSTS: '1' }, async () => {
      const res = await proxy(request('http://elsewhere.test/'));
      expect(res.status).toBe(404);
    });
  });
});

describe('share paths on the site host', () => {
  it('lets a live id through and caches the page for 300 s', async () => {
    const { store, id } = storeWithShare();
    await withEnv(
      {},
      async () => {
        const res = await proxy(request(`${SITE}/s/${id}`));
        expect(res.status).toBe(200);
        expect(isRewrite(res)).toBe(false);
        expect(res.headers.get('cache-control')).toBe('public, max-age=300');
      },
      { store },
    );
    store.close();
  });

  /**
   * The status of an expired link has to be settled before the page renders:
   * under `cacheComponents` the page streams a shell first, so its own
   * `notFound()` could only ever produce a soft 404.
   */
  it('rewrites a well-formed but unknown id to the not-found route', async () => {
    const { store, id } = storeWithShare();
    await withEnv(
      {},
      async () => {
        const res = await proxy(request(`${SITE}/s/ZZZZZZZZZZ`));
        expect(isRewrite(res)).toBe(true);
        expect(getRewrittenUrl(res)).toBe('https://velorki.com/s/gone');
        expect(res.headers.get('cache-control')).toBe('no-store');

        // And the live one is still not rewritten.
        expect(isRewrite(await proxy(request(`${SITE}/s/${id}`)))).toBe(false);
      },
      { store },
    );
    store.close();
  });

  it('sends an expired id to the not-found route too', async () => {
    let now = Date.UTC(2026, 0, 1);
    const store = new ShareStore(':memory:', () => now);
    const { id } = store.create({
      kind: 'ride',
      name: 'Old ride',
      gpx: sampleGpx(3),
      summary: { distance_km: 3 },
    });
    await withEnv(
      {},
      async () => {
        expect(isRewrite(await proxy(request(`${SITE}/s/${id}`)))).toBe(false);
        now += SHARE_TTL_MS + 1;
        const res = await proxy(request(`${SITE}/s/${id}`));
        expect(getRewrittenUrl(res)).toBe('https://velorki.com/s/gone');
      },
      { store },
    );
    store.close();
  });

  it('rewrites .gpx to the gpx route without consulting the store', async () => {
    await withEnv({}, async () => {
      // The gpx route answers its own 404, so an unknown id still gets here.
      const res = await proxy(request(`${SITE}/s/AbCdEf0123.gpx`));
      expect(isRewrite(res)).toBe(true);
      expect(getRewrittenUrl(res)).toBe('https://velorki.com/s/AbCdEf0123/gpx');
    });
  });

  it('404s a malformed id before it reaches the page or the database', async () => {
    await withEnv({}, async () => {
      for (const path of [
        '/s/short',
        '/s/way-too-long-id',
        '/s/bad!chars',
        '/s/nope.gpx',
        '/s/',
        '/s/AbCdEf012.gpx',
      ]) {
        const res = await proxy(request(`${SITE}${path}`));
        expect(res.status, path).toBe(404);
        expect((await errOf(res)).message).toBe('No such share.');
      }
    });
  });

  it('passes /.well-known through untouched', async () => {
    await withEnv({}, async () => {
      for (const path of ['/.well-known/apple-app-site-association', '/.well-known/assetlinks.json']) {
        expect(matches(path), path).toBe(true);
        const res = await proxy(request(`${SITE}${path}`));
        expect(res.status, path).toBe(200);
        expect(isRewrite(res), path).toBe(false);
      }
    });
  });
});

/**
 * An unknown docs URL is settled here, not in the page: under
 * `cacheComponents` a `notFound()` in the catch-all lands after the 200.
 */
describe('docs slugs', () => {
  const MISSING = '/_missing';

  it('rewrites an unknown slug to a path no route matches, in the right locale', async () => {
    await withEnv({}, async () => {
      for (const [path, target] of [
        ['/docs/nope', `/en${MISSING}`],
        ['/docs/a/b', `/en${MISSING}`],
        ['/de/docs/nope', `/de${MISSING}`],
        ['/de/docs/getting-started/extra', `/de${MISSING}`],
      ] as const) {
        const res = await proxy(request(`${SITE}${path}`));
        expect(isRewrite(res), path).toBe(true);
        expect(getRewrittenUrl(res), path).toBe(`${SITE}${target}`);
        expect(res.headers.get('cache-control'), path).toBe('no-store');
      }
    });
  });

  it('leaves the index and a real page alone', async () => {
    await withEnv({}, async () => {
      for (const path of ['/docs', '/de/docs', '/docs/getting-started', '/de/docs/getting-started']) {
        const res = await proxy(request(`${SITE}${path}`));
        expect(isRewrite(res), path).toBe(false);
      }
    });
  });

  it('does not apply on the api host', async () => {
    await withEnv({}, async () => {
      const res = await proxy(request(`${API}/docs/nope`));
      expect(res.status).toBe(404);
      expect((await errOf(res)).code).toBe('not_found');
    });
  });
});

/**
 * robots.txt and friends carry a file extension, which the main matcher
 * excludes. They are routes of ours, so they are named explicitly: without
 * that they would skip the host gate and answer 200 on the api host.
 */
const SITE_FILES = ['/robots.txt', '/sitemap.xml', '/llms.txt', '/llms-full.txt', '/manifest.webmanifest'];

describe('generated site files', () => {
  it('runs them through the proxy', () => {
    for (const path of SITE_FILES) expect(matches(path), path).toBe(true);
  });

  it('serves them on the site host without locale negotiation', async () => {
    await withEnv({}, async () => {
      for (const path of SITE_FILES) {
        const res = await proxy(
          request(`${SITE}${path}`, { headers: { 'accept-language': 'de-DE,de;q=0.9' } }),
        );
        expect(res.status, path).toBe(200);
        expect(isRewrite(res), path).toBe(false);
        expect(res.headers.get('location'), path).toBeNull();
        expect(res.headers.get('x-request-id'), path).toBeTruthy();
      }
    });
  });

  it('404s them on the api host like any other unknown route', async () => {
    await withEnv({}, async () => {
      for (const path of SITE_FILES.filter((p) => p !== '/robots.txt')) {
        const res = await proxy(request(`${API}${path}`));
        expect(res.status, path).toBe(404);
        const body = await errOf(res);
        expect(body.code).toBe('not_found');
        expect(body.message).toBe(`No route for GET ${path}.`);
      }
    });
  });

  it('tells crawlers on the api host there is nothing to index', async () => {
    await withEnv({}, async () => {
      const res = await proxy(request(`${API}/robots.txt`));
      expect(res.status).toBe(200);
      expect(res.headers.get('content-type')).toBe('text/plain; charset=utf-8');
      expect(await res.text()).toBe('User-agent: *\nDisallow: /\n');
      expect(res.headers.get('x-request-id')).toBeTruthy();
      // Only a GET is a crawler's question; anything else is an unknown route.
      const post = await proxy(request(`${API}/robots.txt`, { method: 'POST' }));
      expect(post.status).toBe(404);
    });
  });
});

/** Where the browser error capture posts: the site's, and only the site's. */
describe('browser error reports', () => {
  const PATH = '/orkify/errors';

  it('reach the route on the site host without locale negotiation', async () => {
    expect(matches(PATH)).toBe(true);
    // next-intl would move an unprefixed path under a locale, where no route is.
    const prefix = (req: NextRequest) =>
      NextResponse.rewrite(new URL(`/de${req.nextUrl.pathname}`, req.url));
    await withIntl(prefix, async () => {
      await withEnv({}, async () => {
        const res = await proxy(
          request(`${SITE}${PATH}`, {
            method: 'POST',
            headers: { 'accept-language': 'de-DE,de;q=0.9', origin: SITE },
          }),
        );
        expect(res.status).toBe(200);
        expect(isRewrite(res)).toBe(false);
        expect(res.headers.get('location')).toBeNull();
        expect(res.headers.get('vary')).toBeNull();
        expect(res.headers.get('x-request-id')).toBeTruthy();
      });
    });
  });

  it('404 on the api host', async () => {
    await withEnv({}, async () => {
      const res = await proxy(request(`${API}${PATH}`, { method: 'POST' }));
      expect(res.status).toBe(404);
      const body = await errOf(res);
      expect(body.code).toBe('not_found');
      expect(body.message).toBe(`No route for POST ${PATH}.`);
    });
  });
});

describe('locale negotiation', () => {
  /** `Vary` as a lower-cased set, so order and casing do not matter. */
  function vary(res: Response): Set<string> {
    const raw = res.headers.get('vary');
    if (raw === null) return new Set();
    return new Set(raw.split(',').map((v) => v.trim().toLowerCase()).filter((v) => v !== ''));
  }

  it('varies an HTML page by Accept-Language and Cookie', async () => {
    await withEnv({}, async () => {
      for (const path of ['/', '/download', '/de/docs/getting-started']) {
        const res = await proxy(
          request(`${SITE}${path}`, { headers: { 'accept-language': 'de-DE,de;q=0.9' } }),
        );
        expect(vary(res), path).toContain('accept-language');
        expect(vary(res), path).toContain('cookie');
      }
    });
  });

  it('keeps a Vary entry next-intl has already set', async () => {
    await withEnv({}, async () => {
      const res = await proxy(request(`${SITE}/`, { headers: { cookie: 'NEXT_LOCALE=de' } }));
      const entries = [...vary(res)];
      // No duplicates, whatever next-intl contributed.
      expect(entries.length).toBe(new Set(entries).size);
      expect(entries).toContain('accept-language');
    });
  });

  /**
   * What the locale switcher rides on. `/en` is the link every switcher entry
   * points at: next-intl answers it with a 307 to the unprefixed English page
   * and a `Set-Cookie` that resets NEXT_LOCALE - but only for a document
   * request, which is why the switcher uses plain `<a>` links rather than
   * `next/link`. The proxy must hand that redirect through untouched: a
   * swallowed `Set-Cookie` sends the reader straight back to `/de`, and a
   * missing `Vary` lets a shared cache serve the German redirect to an English
   * reader.
   */
  it('hands a locale switch redirect through with its cookie and Vary intact', async () => {
    const switchToEnglish = (): NextResponse => {
      const response = NextResponse.redirect(new URL(`${SITE}/`), 307);
      response.cookies.set('NEXT_LOCALE', 'en', { path: '/', maxAge: 60 * 60 * 24 * 365 });
      return response;
    };
    await withIntl(switchToEnglish, async () => {
      await withEnv({}, async () => {
        const res = await proxy(
          request(`${SITE}/en`, {
            headers: {
              cookie: 'NEXT_LOCALE=de',
              'accept-language': 'de-DE,de;q=0.9',
              referer: `${SITE}/de`,
            },
          }),
        );
        expect(res.status).toBe(307);
        expect(res.headers.get('location')).toBe(`${SITE}/`);
        expect(res.headers.get('set-cookie')).toContain('NEXT_LOCALE=en');
        expect(vary(res)).toContain('accept-language');
        expect(vary(res)).toContain('cookie');
        expect(res.headers.get('x-request-id')).toMatch(/^[0-9a-f-]{36}$/);
      });
    });
  });

  /** The privacy policy: the cookie "is only set when you make that choice". */
  it('sets the language cookie only for a switch on the site itself', async () => {
    const withCookie = (): NextResponse => {
      const response = NextResponse.next();
      response.cookies.set('NEXT_LOCALE', 'fr', { path: '/' });
      return response;
    };
    const cases: [string, Record<string, string>, boolean][] = [
      ['/fr', { referer: `${SITE}/de` }, true],
      ['/fr/docs', { referer: `${SITE}/docs` }, true],
      ['/fr', { 'sec-fetch-site': 'same-origin' }, true],
      ['/fr', {}, false],
      ['/fr', { 'sec-fetch-site': 'cross-site' }, false],
      ['/fr', { referer: 'https://www.reddit.com/' }, false],
      ['/fr', { referer: 'https://velorki.com.example/de' }, false],
      ['/fr', { referer: 'nonsense' }, false],
      ['/fr/docs', { referer: `${SITE}/fr` }, false],
      ['/', { referer: `${SITE}/de` }, false],
    ];
    await withIntl(withCookie, async () => {
      await withEnv({}, async () => {
        for (const [path, headers, kept] of cases) {
          const res = await proxy(request(`${SITE}${path}`, { headers }));
          const label = `${path} ${JSON.stringify(headers)}`;
          expect(res.headers.has('set-cookie'), label).toBe(kept);
          expect(res.headers.has('x-middleware-set-cookie'), label).toBe(kept);
        }
      });
    });
  });

  it('leaves the generated files and the share page unvaried', async () => {
    await withEnv({}, async () => {
      for (const path of [...SITE_FILES, '/s/AbCdEf0123', '/.well-known/assetlinks.json']) {
        const res = await proxy(
          request(`${SITE}${path}`, { headers: { 'accept-language': 'de-DE,de;q=0.9' } }),
        );
        expect(res.headers.get('vary'), path).toBeNull();
      }
    });
  });
});

describe('request id', () => {
  it('echoes a sane id and mints one otherwise, on every answer', async () => {
    await withEnv({}, async () => {
      const echoed = await proxy(request(`${SITE}/s/AbCdEf0123`, { headers: { 'x-request-id': 'trace-1' } }));
      expect(echoed.headers.get('x-request-id')).toBe('trace-1');

      const minted = await proxy(request(`${SITE}/s/AbCdEf0123`, { headers: { 'x-request-id': 'bad id' } }));
      expect(minted.headers.get('x-request-id')).toMatch(/^[0-9a-f-]{36}$/);

      const on404 = await proxy(request(`${API}/nope`, { headers: { 'x-request-id': 'trace-2' } }));
      expect(on404.headers.get('x-request-id')).toBe('trace-2');

      const onRedirect = await proxy(request(`${API}/s/AbCdEf0123`, { headers: { 'x-request-id': 'trace-3' } }));
      expect(onRedirect.headers.get('x-request-id')).toBe('trace-3');
    });
  });

  it('forwards the settled id to the handler', async () => {
    await withEnv({}, async () => {
      const res = await proxy(request(`${API}/health`, { headers: { 'x-request-id': 'trace-4' } }));
      expect(res.headers.get('x-middleware-override-headers')).toContain('x-request-id');
      expect(res.headers.get('x-middleware-request-x-request-id')).toBe('trace-4');
    });
  });
});

/**
 * Next settles whether a rewrite is internal or a request to another origin by
 * comparing the origin of `x-middleware-rewrite` with the origin it built the
 * request URL from, which on the standalone server is
 * `http://<HOSTNAME>:<PORT>`. `request.nextUrl` is a `NextURL`, and a
 * `NextURL` rewrites every loopback hostname to the literal `localhost`, so a
 * rewrite resolved against it leaves that origin as soon as the deployment
 * binds `HOSTNAME=127.0.0.1` - and Next then re-issues the whole request over
 * loopback HTTP with `Host: localhost:<PORT>`, which the host gate above reads
 * as the api role and answers with the api host's JSON 404. `request.url` is
 * the string Next wrote, which is what `skipProxyUrlNormalize` in
 * next.config.ts keeps intact; these assertions are what hold the rewrites to
 * it.
 */
describe('rewrite origins', () => {
  const LOOPBACK = 'http://127.0.0.1:3100';

  /** A request as the standalone server makes it: loopback URL, public Host. */
  function asServed(path: string): NextRequest {
    return request(`${LOOPBACK}${path}`, { headers: { host: 'velorki.com' } });
  }

  it('is built on the un-normalized request URL', async () => {
    // Half of the fix lives in next.config.ts: without the flag Next hands the
    // proxy a `NextURL`-normalized `request.url` too, and resolving against it
    // is no different from resolving against `nextUrl`.
    const config = (await import('../next.config')) as { default: Record<string, unknown> };
    expect(config.default.skipProxyUrlNormalize).toBe(true);
  });

  it('keeps every rewrite on the origin Next built the request URL from', async () => {
    const previous = process.env.__NEXT_NO_MIDDLEWARE_URL_NORMALIZE;
    process.env.__NEXT_NO_MIDDLEWARE_URL_NORMALIZE = '1';
    try {
      const { store } = storeWithShare();
      await withEnv(
        {},
        async () => {
          // The premise: the two URLs on the request disagree about the host.
          const probe = asServed('/s/ZZZZZZZZZZ');
          expect(new URL(probe.url).host).toBe('127.0.0.1:3100');
          expect(probe.nextUrl.host).toBe('localhost:3100');

          const cases: [string, string][] = [
            ['/s/ZZZZZZZZZZ', `${LOOPBACK}/s/gone`],
            ['/s/AbCdEf0123.gpx', `${LOOPBACK}/s/AbCdEf0123/gpx`],
            ['/docs/no-such-page', `${LOOPBACK}/en/_missing`],
          ];
          for (const [path, target] of cases) {
            const res = await proxy(asServed(path));
            expect(isRewrite(res), path).toBe(true);
            expect(getRewrittenUrl(res), path).toBe(target);
          }
        },
        { store },
      );
      store.close();
    } finally {
      if (previous === undefined) delete process.env.__NEXT_NO_MIDDLEWARE_URL_NORMALIZE;
      else process.env.__NEXT_NO_MIDDLEWARE_URL_NORMALIZE = previous;
    }
  });
});
