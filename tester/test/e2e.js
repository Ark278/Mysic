// Drives the built Mysic tester the way a person would. Needs Playwright.
//   node tester/test/e2e.js http://localhost:8080/ [folder for screenshots]
const { chromium } = require(process.env.PLAYWRIGHT || 'playwright');
const assert = require('node:assert');

const [url = 'http://localhost:8080/', shots] = process.argv.slice(2);

(async () => {
  const browser = await chromium.launch({ args: ['--autoplay-policy=document-user-activation-required'] });
  const page = await browser.newPage({ viewport: { width: 1280, height: 1100 } });
  await page.addInitScript(() => { window.VLAN_SEMANTICS = true; });
  const step = async (name, f) => {
    try { await f(); console.log('ok   ' + name); } catch (e) {
      console.log('FAIL ' + name); for (const n of [1, 2]) console.log(`--- screen ${n}\n` + await screen(n));
      await page.screenshot({ path: (shots || '.') + '/failure.png' });
      for (const n of [1, 2]) console.log(`--- log of phone ${n}\n` + (await log(n)).slice(-2500));
      throw e;
    } finally { if (shots) await page.screenshot({ path: `${shots}/${name.replace(/\W+/g, '-')}.png` }); }
  };
  const root = (n) => page.locator(`article[aria-label="Phone ${n}"]`);
  const phone = (n) => root(n).frameLocator('iframe');
  const log = (n) => root(n).locator('pre.lines').evaluate((e) => [...e.children].map((d) => d.textContent).join('\n'));
  const button = (n, name) => phone(n).getByRole('button', { name }).first();
  const wifi = (n, name) => root(n).getByRole('radio', { name, exact: true }).check({ force: true });
  const ready = async (n) => {
    await button(n, 'Join Room').waitFor();
  };
  const tap = (n, name) => button(n, name).click({ force: true }); // the app marks some working buttons as disabled
  const until = async (f, what, ms = 15000) => {
    for (const end = Date.now() + ms; Date.now() < end; await page.waitForTimeout(100)) if (await f()) return;
    throw new Error('Timed out: ' + what);
  };
  const screen = (n) => phone(n).locator('flt-semantics-host').evaluate((e) => e.innerText + ' ' + [...e.querySelectorAll('[aria-label]')].map((x) => x.getAttribute('aria-label')).join(' '));
  const shows = (n, re, ms) => until(async () => re.test(await screen(n)), `phone ${n} shows ${re}`, ms);
  const logs = (n, re, ms) => until(async () => re.test(await log(n)), `phone ${n} logs ${re}`, ms);

  await page.goto(url);
  await step('start', async () => { await ready(1); await ready(2); });
  await step('create a room', async () => {
    await tap(1, 'Create Room');
    await page.waitForTimeout(600); // the screen slides in
    await phone(1).getByRole('textbox').click();
    await page.keyboard.type('Garage', { delay: 30 });
    await tap(1, 'Enter Room');
    await shows(1, /Garage/);
  });
  await step('find it from the other phone and join', async () => {
    await tap(2, 'Join Room');
    await phone(2).getByRole('button', { name: /Garage/ }).click();
    await shows(2, /Share an MP3 File/);
    await shows(1, /You/);
  });
  await step('send an MP3', async () => {
    await tap(1, 'Share an MP3 File');
    await tap(1, /Tap to choose/);
    await phone(1).getByRole('dialog').getByRole('button', { name: /Beat every second/ }).click();
    await shows(1, /235\.1 KB/);
    await page.waitForTimeout(300);
    await tap(1, 'Send to Room');
    await shows(1, /1 \/ 1 users/);
    await shows(2, /Beat every second\.mp3/);
    await root(1).getByRole('button', { name: 'Back' }).click();
    await shows(1, /Garage/);
  });
  await step('play it on both', async () => {
    await tap(1, /^Play/);
    await shows(1, /0:0[2-9]/);
    await shows(2, /0:0[2-9]/);
    await tap(1, /^Pause/);
  });
  await step('leave: the room closes for everyone', async () => {
    await tap(1, 'Leave Room');
    await shows(2, /Tap to set save folder/);
  });
  await step('settings and files belong to one phone and survive a restart', async () => {
    const enter = async (n) => { await tap(n, 'Create Room'); await shows(n, /Enter Room/); await page.waitForTimeout(600); await tap(n, 'Enter Room'); await shows(n, /Sync offset/); };
    await enter(1);
    await tap(1, '+10 ms');
    await shows(1, /\+10 ms\s+\+10 ms/);
    for (const n of [1, 2]) { await root(n).getByRole('button', { name: 'Restart' }).click(); await page.waitForTimeout(500); await ready(n); }
    for (const n of [1, 2]) await enter(n);
    await shows(1, /\+10 ms\s+\+10 ms/);
    await shows(2, /^0 ms$/m);
    for (const n of [1, 2]) await tap(n, 'Leave Room');
    await root(1).getByRole('button', { name: 'Erase app data' }).click();
    await page.waitForTimeout(500);
    await ready(1);
  });
  await step('no Wi-Fi: nothing to join', async () => {
    await wifi(1, 'Wi-Fi off');
    await tap(1, 'Create Room');
    await tap(1, 'Enter Room');
    await tap(2, 'Join Room');
    await shows(2, /No rooms found/);
  });
  await step('Wi-Fi back: the room appears', async () => {
    await wifi(1, 'Home');
    await tap(2, /Scan Again/);
    await shows(2, /192\.168\.1\.21/);
  });
  await browser.close();
})().catch((e) => { console.error(e.message); process.exit(1); });
