// SPDX-License-Identifier: AGPL-3.0-only
//
// Checks the pages `next build` prerendered for what search engines' site
// scans complain about: a title too long to show in full, a missing
// description or main heading, and pictures without a text alternative.
// Run after `npm run build`; the workflow does (web.yml).
//
// It reads the built HTML rather than the sources, so a new page, a new
// translation or a new component is held to the same rules without anybody
// remembering to add it here.
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join, relative } from 'node:path';

/**
 * Bing warns above 70 characters; Google cuts off at about the same width.
 * `MAX_TITLE` in `src/site/seo.ts` is the same number.
 */
export const MAX_TITLE = 70;
const ROOT = join(import.meta.dirname, '..', '.next', 'server', 'app');

/**
 * Next's own error shells, the empty shell it keeps per dynamic route
 * (`[locale]/blog/[slug].html`) and the share pages under `/s/`, which are
 * `noindex`: no crawler is sent to any of them.
 */
const SKIPPED = /^(_not-found|_global-error)\.html$|\[|^s\//;

const ENTITIES = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: '\u00a0' };

function decode(text) {
  return text.replace(/&(#x[0-9a-f]+|#\d+|[a-z]+);/gi, (whole, name) => {
    if (name[0] !== '#') return ENTITIES[name.toLowerCase()] ?? whole;
    const code = name[1].toLowerCase() === 'x' ? parseInt(name.slice(2), 16) : parseInt(name.slice(1), 10);
    return String.fromCodePoint(code);
  });
}

function attribute(tag, name) {
  const match = new RegExp(`\\s${name}="([^"]*)"`, 'i').exec(tag);
  return match ? decode(match[1]) : null;
}

/** What is wrong with one page's HTML, as sentences; empty when nothing is. */
export function pageProblems(html) {
  const problems = [];
  const title = /<title[^>]*>([\s\S]*?)<\/title>/i.exec(html);
  const titleText = title ? decode(title[1]).trim() : '';
  if (!titleText) problems.push('has no <title>');
  else if ([...titleText].length > MAX_TITLE) {
    problems.push(`title is ${[...titleText].length} characters, over ${MAX_TITLE}: "${titleText}"`);
  }

  const description = /<meta\s[^>]*name="description"[^>]*>/i.exec(html);
  const descriptionText = description ? (attribute(description[0], 'content') ?? '').trim() : '';
  if (!descriptionText) problems.push('has no meta description');

  const headings = html.match(/<h1[\s>]/gi) ?? [];
  if (headings.length !== 1) problems.push(`has ${headings.length} <h1> headings, not one`);

  for (const tag of html.match(/<img\b[^>]*>/gi) ?? []) {
    if (!(attribute(tag, 'alt') ?? '').trim()) {
      problems.push(`picture without alt text: ${attribute(tag, 'src') ?? tag}`);
    }
  }
  return problems;
}

function htmlFiles(dir) {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return htmlFiles(path);
    return name.endsWith('.html') ? [path] : [];
  });
}

function main() {
  let files;
  try {
    files = htmlFiles(ROOT).filter((file) => !SKIPPED.test(relative(ROOT, file)));
  } catch {
    console.error(`check:pages: no build in ${ROOT}; run \`npm run build\` first`);
    process.exit(1);
  }
  if (files.length === 0) {
    console.error('check:pages: the build prerendered no pages, which cannot be right');
    process.exit(1);
  }
  let failed = 0;
  for (const file of files.sort()) {
    const problems = pageProblems(readFileSync(file, 'utf8'));
    if (problems.length === 0) continue;
    failed += 1;
    console.error(`/${relative(ROOT, file).replace(/\.html$/, '')}`);
    for (const problem of problems) console.error(`  ${problem}`);
  }
  if (failed > 0) {
    console.error(`check:pages: ${failed} of ${files.length} pages need a fix`);
    process.exit(1);
  }
  console.log(`check:pages: ${files.length} pages, titles, descriptions, headings and alt texts in order`);
}

if (import.meta.url === `file://${process.argv[1]}`) main();
