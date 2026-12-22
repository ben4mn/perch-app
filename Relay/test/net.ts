// Network fixtures for the clip tests. Nothing here reaches the network: an address without a fixture throws.
import { readFileSync } from "node:fs";
import path from "node:path";

/** Relay/test/fixtures, from dist/test. */
export const fixtures = path.resolve(import.meta.dirname, "../../test/fixtures");
export const fixture = (name: string) => readFileSync(path.join(fixtures, name));

export interface Route {
  status?: number;
  type: string;
  body: string | Buffer;
  headers?: Record<string, string>;
  /** What a link-preview crawler's user agent gets instead, when it differs. */
  crawler?: Route;
}

export const THREADS_URL = "https://www.threads.com/@example/post/ABC123xyz";
export const ARTICLE_URL = "https://news.example.com/2026/small-context";
/** The og:image of threads-post-image.html, as the page gives it once its entities are decoded. */
export const POST_IMAGE_URL =
  "https://scontent-xx.cdn.example.net/v/t51.2885-15/000000002_n.jpg?_nc_cat=1&ccb=7-5&efg=eyJ2ZW5jb2RlX3RhZyI6ImZlZWRfaW1hZ2UuMTQ0MC5DMyJ9&oh=00_TEST&oe=6B0BE5EB";
/** The og:image of threads-post.html: the author's profile picture. */
export const PROFILE_IMAGE_URL =
  "https://scontent-xx.cdn.example.net/v/t51.82787-19/000000001_n.jpg?_nc_cat=1&ccb=7-5&efg=eyJ2ZW5jb2RlX3RhZyI6InByb2ZpbGVfcGljLnd3dy4xMDgwLkMzIn0%3D&oh=00_TEST&oe=6B0BE5EB";
/** sha256 of the four bytes "test", as in the shared envelope fixture. */
export const TEST_SHA = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08";
/** What the fixture CDN serves for the post's picture: not a real image, only bytes to store. */
export const POST_IMAGE_BYTES = Buffer.from("post image bytes");

/** The pages the end-to-end Relay may fetch: a Threads post with its own picture, and an article. */
export function standardRoutes(): Record<string, Route> {
  return {
    [THREADS_URL]: { type: "text/html; charset=utf-8", body: fixture("threads-post-image.html") },
    [POST_IMAGE_URL]: { type: "image/jpeg", body: POST_IMAGE_BYTES },
    [ARTICLE_URL]: { type: "text/html; charset=utf-8", body: fixture("article.html") },
  };
}

/** A fetch that answers from fixtures and records each call. */
export function fixtureFetch(routes: Record<string, Route>) {
  const calls: { url: string; userAgent?: string }[] = [];
  const impl = async (input: string | URL | Request, init?: RequestInit) => {
    const url = typeof input === "string" ? input : input instanceof URL ? input.href : input.url;
    calls.push({ url, userAgent: new Headers(init?.headers).get("user-agent") ?? undefined });
    const userAgent = new Headers(init?.headers).get("user-agent") ?? "";
    const listed = routes[url];
    const route = listed?.crawler && userAgent.startsWith("facebookexternalhit") ? listed.crawler : listed;
    if (!route) throw new TypeError(`No network in tests: ${url}`);
    return new Response(route.body, { status: route.status ?? 200, headers: { "content-type": route.type, ...route.headers } });
  };
  return { fetch: impl as typeof fetch, calls };
}

/** A name lookup that never asks DNS: every host is a public documentation address. */
export const publicLookup = async (_host: string) => [{ address: "203.0.113.10", family: 4 }];
