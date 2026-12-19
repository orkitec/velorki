// SPDX-License-Identifier: AGPL-3.0-only
// The end of a post that is being discussed elsewhere: its question to the
// reader and a link to each thread. Only links, never the comments pulled in:
// that would load the other site's script and cookies on ours.

export interface PostDiscussionLink {
  url: string;
  /** The link's text, already translated: "Discuss on r/FlutterDev". */
  label: string;
}

export function PostDiscussion({ ask, links }: { ask: string; links: readonly PostDiscussionLink[] }) {
  if (links.length === 0) return null;
  return (
    <aside aria-labelledby="discussion" className="mt-12 border-t border-line pt-8">
      <p id="discussion" className="text-lg font-semibold text-fg">
        {ask}
      </p>
      <ul className="mt-4 flex flex-wrap gap-3">
        {links.map((link) => (
          <li key={link.url}>
            <a href={link.url} className="btn btn-secondary">
              {link.label}
            </a>
          </li>
        ))}
      </ul>
    </aside>
  );
}
