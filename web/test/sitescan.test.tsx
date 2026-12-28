// SPDX-License-Identifier: AGPL-3.0-only
// What a search engine's site scan warns about, held at three levels: the
// check that reads the built pages (scripts/check-pages.mjs), the titles
// `pageMetadata` writes, and the one component that once left `alt` empty.
import path from 'node:path';
import { renderToStaticMarkup } from 'react-dom/server';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { PostList } from '@/components/BlogList';
import { configureBlog, postsIn } from '@/site/blog';
import { MAX_TITLE as SEO_MAX_TITLE, pageMetadata } from '@/site/seo';
import messages from '../messages/en.json';
import { MAX_TITLE, pageProblems } from '../scripts/check-pages.mjs';

vi.mock('next-intl', () => ({
  useTranslations: (namespace: string) => (key: string) => {
    let node: unknown = messages;
    for (const part of `${namespace}.${key}`.split('.')) node = (node as Record<string, unknown>)[part];
    if (typeof node !== 'string') throw new Error(`no message ${namespace}.${key}`);
    return node;
  },
}));

const page = (head: string, body: string) => `<!DOCTYPE html><html><head>${head}</head><body>${body}</body></html>`;
const HEAD = '<title>Plan a ride · Velorki</title><meta name="description" content="Plan a ride offline."/>';
const BODY = '<h1>Plan a ride</h1><img src="/a.png" alt="A map with a route"/>';

describe('the check over the built pages', () => {
  it('passes a page with a short title, a description, one heading and described pictures', () => {
    expect(pageProblems(page(HEAD, BODY))).toEqual([]);
  });

  it('counts a title in characters, after decoding entities, and allows exactly the limit', () => {
    const fits = `${'é'.repeat(MAX_TITLE - 1)}&amp;`;
    expect(pageProblems(page(HEAD.replace('Plan a ride · Velorki', fits), BODY))).toEqual([]);
    const [problem] = pageProblems(page(HEAD.replace('Plan a ride · Velorki', `${fits}x`), BODY));
    expect(problem).toContain(`title is ${MAX_TITLE + 1} characters`);
  });

  it('reports a missing title and a missing description', () => {
    expect(pageProblems(page('', BODY))).toEqual(['has no <title>', 'has no meta description']);
  });

  it('reports no main heading, and two', () => {
    expect(pageProblems(page(HEAD, '<h2>Plan</h2>'))).toEqual(['has 0 <h1> headings, not one']);
    expect(pageProblems(page(HEAD, '<h1>Plan</h1><h1 class="x">Ride</h1>'))).toEqual(['has 2 <h1> headings, not one']);
  });

  it('reports a picture with no alt, an empty one and a blank one, by its address', () => {
    const body = '<h1>Plan</h1><img src="/none.png"/><img src="/empty.png" alt=""/><img alt=" " src="/blank.png"/>';
    expect(pageProblems(page(HEAD, body))).toEqual([
      'picture without alt text: /none.png',
      'picture without alt text: /empty.png',
      'picture without alt text: /blank.png',
    ]);
  });

  it('does not take another attribute ending in alt for the alt text', () => {
    expect(pageProblems(page(HEAD, '<h1>Plan</h1><img src="/a.png" data-alt="x"/>'))).toEqual([
      'picture without alt text: /a.png',
    ]);
  });
});

describe('page titles', () => {
  const seo = { locale: 'en', path: '/blog/x', description: 'd' };

  it('agree with the check on the limit', () => {
    expect(SEO_MAX_TITLE).toBe(MAX_TITLE);
  });

  it('leave a short title to the layout, which adds the brand', () => {
    expect(pageMetadata({ ...seo, title: 'Privacy' }).title).toBe('Privacy');
  });

  it('drop the brand from a headline that only fits without it', () => {
    const headline = 'Automated App Store and Google Play releases with GitHub Actions';
    const meta = pageMetadata({ ...seo, title: headline });
    expect(meta.title).toEqual({ absolute: headline });
    // The share card is not cut at a width, so it keeps the brand.
    expect(meta.openGraph?.title).toBe(`${headline} · Velorki`);
  });

  it('keep the brand on the longest title it still fits behind', () => {
    const title = 'x'.repeat(MAX_TITLE - ' · Velorki'.length);
    expect(pageMetadata({ ...seo, title }).title).toBe(title);
    expect(pageMetadata({ ...seo, title: `${title}x` }).title).toEqual({ absolute: `${title}x` });
  });
});

describe('every home page title', () => {
  const catalogues = import.meta.glob<{ default: { home: { meta: { title: string } } } }>('../messages/*.json', {
    eager: true,
  });

  it('fits, in every language', () => {
    const titles = Object.entries(catalogues).map(([file, catalogue]) => ({
      file,
      title: catalogue.default.home.meta.title,
    }));
    expect(titles.length).toBeGreaterThan(1);
    expect(titles.filter(({ title }) => [...title].length > MAX_TITLE)).toEqual([]);
  });
});

describe('the list of posts', () => {
  beforeEach(() => configureBlog({ root: path.join(process.cwd(), 'test', 'fixtures', 'blog'), drafts: false }));
  afterEach(() => configureBlog(null));

  it('describes each cover as the post page does', () => {
    const posts = postsIn('en');
    const html = renderToStaticMarkup(<PostList locale="en" posts={posts} />);
    expect(html).toContain('alt="The coast road above Funchal in the morning"');
    expect(pageProblems(page(HEAD, `<h1>Blog</h1>${html}`))).toEqual([]);
  });
});
