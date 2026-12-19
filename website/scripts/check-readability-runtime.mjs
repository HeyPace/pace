import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { onRequest } from '../functions/_middleware.ts';
import { checkCtaNavigation } from './check-cta-navigation.mjs';

const dist = fileURLToPath(new URL('../dist/', import.meta.url));
const origin = 'https://heypace.app';
const requests = [];
const assets = {
  async fetch(request) {
    requests.push(request);
    const path = new URL(request.url).pathname;
    const files =
      path === '/' ? ['index.html'] : [path.slice(1), `${path.slice(1)}/index.html`, ...(path === '/api/ai' ? ['api-ai.json'] : [])];
    for (const file of files) {
      try {
        const body = await readFile(`${dist}${file}`);
        const type = file.endsWith('.md')
          ? 'text/markdown'
          : file.endsWith('.html')
            ? 'text/html'
            : file.startsWith('api/')
              ? 'application/json'
              : 'text/plain';
        return new Response(request.method === 'HEAD' ? null : body, {
          headers: { 'Content-Type': type },
        });
      } catch (error) {
        if (!['ENOENT', 'EISDIR'].includes(error.code)) throw error;
      }
    }
    return new Response('<h1>Not found</h1>', {
      status: 404,
      headers: { 'Content-Type': 'text/html' },
    });
  },
};
async function request(path, options = {}) {
  const req = new Request(origin + path, options);
  return onRequest({
    request: req,
    env: { ASSETS: assets },
    next: () => assets.fetch(req),
  });
}
const body = await (await request('/pricing.md')).text();
for (const [path, headers] of [
  ['/pricing.md', {}],
  ['/api/md/pricing', {}],
  ['/pricing', { Accept: 'text/markdown' }],
]) {
  const response = await request(path, { headers });
  assert.equal(response.status, 200);
  assert.match(response.headers.get('Content-Type'), /text\/markdown/);
  assert.equal(response.headers.get('Content-Location'), `${origin}/pricing/`);
  assert.equal(response.headers.get('X-Robots-Tag'), 'noindex, follow');
  assert.equal(response.headers.get('Access-Control-Allow-Origin'), '*');
  assert.equal(
    Number(response.headers.get('X-Markdown-Tokens')),
    Math.ceil(body.length / 4)
  );
  assert.equal(await response.text(), body);
  const head = await request(path, { method: 'HEAD', headers });
  assert.equal(head.body, null);
  assert.equal(
    head.headers.get('Content-Type'),
    response.headers.get('Content-Type')
  );
}
for (const accept of [
  '',
  '*/*',
  'text/markdown;q=0',
  'text/markdown;q=0.5,text/html;q=1',
  'text/markdown,text/html',
]) {
  const response = await request('/pricing', { headers: { Accept: accept } });
  assert.match(response.headers.get('Content-Type'), /text\/html/);
  assert.match(response.headers.get('Link'), /llms-full.txt/);
}
for (const path of [
  '/missing.md',
  '/api/md/admin',
  '/api/md/dashboard',
  '/api/md/not-published',
]) {
  const response = await request(path);
  assert.equal(response.status, 404);
  assert.match(response.headers.get('Content-Type'), /text\/markdown/);
}
assert.equal(
  (await request('/api/md/pricing', { method: 'OPTIONS' })).status,
  204
);
await request('/pricing?preview=secret', {
  headers: {
    Accept: 'text/markdown',
    Cookie: 'session=fixture',
    Authorization: 'Bearer fixture',
  },
});
assert.ok(
  requests.every(
    (req) =>
      !req.headers.has('Cookie') &&
      !req.headers.has('Authorization') &&
      !new URL(req.url).search
  )
);
for (const path of [
  '/llms.txt',
  '/llms-full.txt',
  '/ai.txt',
  '/api/md/_catalog',
])
  assert.equal((await request(path)).status, 200);
console.log(
  'PASS actual Pages middleware with emitted assets: suffix/direct/negotiation, quality, HEAD/CORS, private misses, credential stripping, discovery.'
);

// Copying is optional. Only the first successful copy counts, never the prompt itself.
const { firstPromptHandler } = await import('../src/lib/first-prompt.mjs');
const download = await (await request('/download/')).text();
await checkCtaNavigation(download);
const textContent = download.match(/<p id="pace-example"[^>]*>([^<]+)<\/p>/)?.[1].trim();
assert.ok(textContent);
const downloadMarkdown = await (await request('/download.md')).text();
assert.ok(downloadMarkdown.includes(textContent));
const releaseLinks = (text) =>
  [...text.matchAll(/https:\/\/github\.com\/[^/\s"]+\/pace\/releases\/download\/[^"\s)]+/gi)].map(([url]) => url);
const installers = releaseLinks(download);
assert.ok(installers.length > 1, 'Expected a primary download and release history');
assert.equal(installers.length, download.match(/<a\b[^>]*\bdata-pace-release-download\b/g)?.length);
assert.deepEqual(releaseLinks(downloadMarkdown), installers);
for (const url of installers) {
  assert.ok(url.startsWith('https://github.com/HeyPace/pace/releases/download/'), url);
}
assert.match(downloadMarkdown, /https:\/\/heypace\.app\/download\/#first-prompt/);
assert.equal(download.match(/id="first-prompt"/g)?.length, 1);
const promptLink = download.indexOf('href="#first-prompt"');
assert.ok(download.includes('data-pace-release-download') && promptLink > download.indexOf('data-pace-release-download'));
assert.ok(promptLink < download.indexOf('href="/pricing"', promptLink));
for (const text of [download, downloadMarkdown]) {
  const normalized = text.replace(/<[^>]+>/g, '').replaceAll('**', '').replace(/\s+/g, ' ');
  for (const instruction of ['Continue for now', 'Run request', 'Allow mic', 'Allow speech',
    'Finish recording', 'Right Option also requires Accessibility']) {
    assert.ok(normalized.includes(instruction), instruction);
  }
}
const events = [];
const button = {};
const clipboard = { async writeText() { throw new Error('denied'); } };
const copy = firstPromptHandler({ textContent }, button, {
  navigator: { clipboard },
  appHealth: { track: (...args) => events.push(args) },
});
await copy();
assert.match(button.textContent, /Select and copy/);
assert.equal(events.length, 0);
const copies = [];
clipboard.writeText = async (text) => copies.push(text);
await copy();
await copy();
assert.deepEqual(copies, [textContent, textContent]);
assert.deepEqual(events, [['pace_first_prompt_copied']]);

// Without clipboard access the keyboard user can still use the system Copy command.
const sample = { textContent };
let selected;
const selection = {
  selectAllChildren(node) { selected = node; },
  toString() { return selected.textContent; },
};
for (const navigator of [{}, { clipboard: { async writeText() { throw new Error('denied'); } } }]) {
  selected = undefined;
  await firstPromptHandler(sample, button, {
    navigator, getSelection: () => selection,
    appHealth: { track() { assert.fail('Selection is not a successful clipboard write'); } },
  })();
  assert.equal(selected, sample);
  assert.match(button.textContent, /Selected/);
}
