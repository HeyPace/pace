import { descriptionFromMarkdown } from "../src/config/documentation-surfaces.ts";
import assert from "node:assert/strict";
import { readFile, readdir } from "node:fs/promises";
import { resolve, relative } from "node:path";
const root = resolve(import.meta.dirname, "../dist");
const routes = JSON.parse(await readFile(resolve(root, "api/md/_catalog"), "utf8"));
const publicPaths = new Set();
async function visit(directory) {
  for (const entry of await readdir(directory, { withFileTypes: true })) {
    const path = resolve(directory, entry.name);
    if (entry.isDirectory()) { await visit(path); continue; }
    if (!entry.name.endsWith(".html")) continue;
    const html = await readFile(path, "utf8");
    if (/name="robots"[^>]*noindex/.test(html)) continue;
    const canonical = html.match(/rel="canonical"[^>]*href="([^"]+)"/)?.[1];
    assert.ok(canonical, `Missing canonical: ${relative(root,path)}`);
    publicPaths.add(new URL(canonical).pathname);
    assert.match(html, /name="ai-summary"/);
    assert.match(html, /type="text\/markdown"/);
  }
}
await visit(root);
assert.deepEqual(publicPaths, new Set(routes.map((route) => route.path)));
for (const route of routes) {
  const markdown = await readFile(resolve(root, route.assetPath.slice(1)), "utf8");
  assert.match(markdown, /^# /m);
  assert.ok(markdown.includes(`Canonical: ${route.url}`), route.path);
  assert.ok(markdown.length > 100);
}
const sitemap = await readFile(resolve(root,"sitemap.xml"),"utf8");
assert.deepEqual(new Set([...sitemap.matchAll(/<loc>(.*?)<\/loc>/g)].map((match)=>new URL(match[1]).pathname)),publicPaths);
assert.ok((await readFile(resolve(root,"llms-full.txt"),"utf8")).length < 500_000);
for (const crawler of ["GPTBot","ClaudeBot","Google-Extended","Applebot-Extended","CCBot","Bytespider"]) assert.ok((await readFile(resolve(root,"robots.txt"),"utf8")).includes(`User-agent: ${crawler}\nAllow: /`));
console.log(`Public HTML, sitemap and Markdown coverage: ${routes.length}/${publicPaths.size}`);

const robots = await readFile(resolve(root, "robots.txt"), "utf8");
assert.ok(!robots.split("\n").includes("Disallow: /api"), "Do not prefix-block the public /api-ai.json catalog");
assert.ok((await readFile(resolve(root,"llms.txt"),"utf8")).includes("No CLI tool is currently available"));

// The public Product must describe confirmed purchase terms rather than infer inventory.
const pricing = await readFile(resolve(root, "pricing/index.html"), "utf8");
const products = [...pricing.matchAll(/<script\b[^>]*type="application\/ld\+json"[^>]*>([\s\S]*?)<\/script>/g)]
  .map((match) => JSON.parse(match[1]))
  .filter((entry) => entry["@type"] === "Product");
assert.equal(products.length, 1);
const [bundle] = products;
assert.equal(bundle.name, "HeyPace local model bundle");
assert.equal(bundle.offers.price, 29);
assert.equal(bundle.offers.priceCurrency, "USD");
assert.equal(Object.hasOwn(bundle.offers, "availability"), false);
assert.match(bundle.description, /free preview already exposes the MLX planner/);
assert.match(bundle.description, /Bundle contents, delivery, included updates, support and refund terms are confirmed before payment/);
assert.doesNotMatch(bundle.description, /bundled local models for planning, screen reading, and speech/);

assert.equal(descriptionFromMarkdown("<!-- internal -->\n\nRead [PROJECT_STATUS.md](../PROJECT_STATUS.md) and `SETUP_LOCAL.md`.", "Title"), "Read PROJECT_STATUS.md and SETUP_LOCAL.md.");
for (const route of routes) assert.ok(!route.description.includes("<!--"), route.path);

// The manual bundle link should open a question, never a purchase commitment.
if (bundle.description.includes("Opening the email does not place an order")) {
  const links = pricing.match(/<a\b[^>]*data-pace-email="purchase"[^>]*>/g) ?? [];
  assert.equal(links.length, 1);
  const href = links[0].match(/href="([^"]+)"/)[1].replaceAll("&amp;", "&");
  const inquiry = new URL(href);
  assert.equal(inquiry.protocol, "mailto:");
  assert.equal(inquiry.searchParams.get("subject"), "Before I buy Pace ($29)");
  const body = inquiry.searchParams.get("body");
  assert.match(body, /What does the \$29 local model bundle add to the free preview/);
  assert.match(body, /Which files would I receive/);
  assert.match(body, /Mac model/);
  const markdown = await readFile(resolve(root, "pricing.md"), "utf8");
  assert.ok(markdown.includes(`[Ask about the bundle](${href})`));
  assert.match(markdown, /### What to confirm/);
}
