import assert from 'node:assert/strict';
import { runInNewContext } from 'node:vm';

// Exercise the actual inline listener from the built download page, with no network.
export async function checkCtaNavigation(html) {
  const scripts = [...html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/g)]
    .map((match) => match[1]).filter((body) => body.includes('pace_pricing_cta_clicked'));
  assert.equal(scripts.length, 1);
  const pricing = 'https://heypace.app/pricing';
  const release = 'https://github.com/HeyPace/pace/releases/download/test.dmg';
  const click = 'pace_pricing_cta_clicked';

  function run({ handoff = () => true, flush, target, download, modifiers, email, intent, repeat = 1 } = {}) {
    const calls = [];
    const tracker = {
      track(name, ...extra) { assert.equal(extra.length, 0); calls.push(name); },
      flushForNavigation: handoff && function () {
        assert.equal(this, tracker);
        calls.push('beacon');
        return handoff();
      },
      flush() { calls.push('fetch'); return flush?.(); },
    };
    class Anchor {
      href = email || download || pricing;
      dataset = { paceEmail: intent };
      target = target;
      closest() { return this; }
      hasAttribute(name) { return download && ['download', 'data-pace-release-download'].includes(name); }
    }
    class MouseEvent {
      target = new Anchor();
      cancelable = true;
      button = 0;
      preventDefault() { calls.push('prevent'); }
    }
    let listener, deadline;
    runInNewContext(scripts[0], {
      document: { addEventListener(type, fn) { assert.equal(type, 'click'); listener = fn; } },
      window: {
        appHealth: tracker,
        location: Object.assign(new URL('https://heypace.app/download/'), {
          assign(url) { calls.push(url); },
        }),
      },
      URL, MouseEvent, Element: Anchor, HTMLAnchorElement: Anchor,
      setTimeout(fn, ms) {
        assert.equal(ms, 200);
        assert.equal(deadline, undefined);
        deadline = fn;
        return 1;
      },
      clearTimeout(id) { assert.equal(id, 1); deadline = undefined; },
    });
    const done = Promise.all(Array.from({ length: repeat }, () => listener(Object.assign(new MouseEvent(), modifiers))));
    return { done, calls, expire: () => deadline() };
  }

  async function expectCalls(options, expected) {
    const { done, calls } = run(options);
    await done;
    assert.deepEqual(calls, expected);
  }
  // Native mailto handoff stays synchronous. Never track the address or message.
  const email = 'mailto:person@example.test?subject=private';
  await expectCalls({ email, intent: 'purchase', repeat: 3 }, ['pace_purchase_email_clicked']);
  await expectCalls({ email, intent: 'studio', repeat: 2 }, ['pace_studio_email_clicked']);
  await expectCalls({ email }, []);
  await expectCalls({ email, intent: 'unknown' }, []);
  await expectCalls({ email, intent: 'purchase', modifiers: { defaultPrevented: true } }, []);
  await expectCalls({ email: 'https://example.test/pay', intent: 'purchase' }, []);
  // One tracked click and one normal delivery, never both beacon and fetch.
  await expectCalls({ modifiers: { detail: 1 } }, [click, 'prevent', 'beacon', pricing]);
  await expectCalls({ modifiers: { detail: 0 } }, [click, 'prevent', 'beacon', pricing]);
  await expectCalls({ download: release }, ['pace_release_download_clicked', 'prevent', 'fetch', release]);
  await expectCalls({ download: 'https://heypace.app/file.dmg' }, ['pace_release_download_clicked', 'fetch']);
  await expectCalls({ download: release, modifiers: { metaKey: true } }, ['pace_release_download_clicked']);
  await expectCalls({ target: '_blank' }, [click]);
  for (const modifiers of [{ metaKey: true }, { ctrlKey: true }, { shiftKey: true }, { altKey: true }, { button: 1 }])
    await expectCalls({ modifiers }, [click]);
  await expectCalls({ modifiers: { defaultPrevented: true } }, []);
  await expectCalls({ handoff: null }, [click, 'prevent', 'fetch', pricing]);
  const fail = () => { throw new Error('offline'); };
  for (const handoff of [() => false, fail, async () => fail()])
    await expectCalls({ handoff, flush: fail }, [click, 'prevent', 'beacon', 'fetch', pricing]);

  // Both operations share one deadline. Late settlements must not retry or navigate again.
  for (const slow of ['handoff', 'flush']) {
    const { promise, resolve } = Promise.withResolvers();
    const trial = run({ handoff: () => false, [slow]: () => promise });
    await Promise.resolve();
    trial.expire();
    assert.equal(trial.calls.at(-1), pricing);
    resolve(false);
    await trial.done;
    assert.deepEqual(trial.calls, [click, 'prevent', 'beacon', ...(slow === 'flush' ? ['fetch'] : []), pricing]);
  }
}
