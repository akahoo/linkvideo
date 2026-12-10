const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const capture = fs.readFileSync(path.join(__dirname, '../DouCun/Resources/MediaCapture.js'), 'utf8');
const probe = fs.readFileSync(path.join(__dirname, '../DouCun/Resources/VideoProbe.js'), 'utf8');
const id = '7706822829946416271';
const other = '7706822829946416272';
const page = `https://www.iesdouyin.com/share/slides/${id}/`;
const endpoint = `https://www.iesdouyin.com/web/api/v2/aweme/slidesinfo?aweme_ids=${id}`;
const detail = `https://www.douyin.com/aweme/v1/web/aweme/detail/?aweme_id=${id}`;
const image = 'https://p3-sign.douyinpic.com/a~watermark.jpg?token=a%2Fb&x=1';
const motion = 'https://v5-se.zjyd.zcidclink.com/h/video/tos/cn/clip.mov?watermark=1&token=c%2Fd';
const plain = value => JSON.parse(JSON.stringify(value));
const work = (overrides = {}) => ({aweme_id: id, desc: 'current target', images: [{url_list: [image], video: {play_addr: {url_list: [motion]}}}], ...overrides});
const payload = value => JSON.stringify({aweme_details: [value]});
const flush = async () => { await new Promise(setImmediate); await new Promise(setImmediate); };

function setup({href = page, fetchResult} = {}) {
  class XHR {
    constructor() { this.listeners = []; this.responseType = ''; this.headers = {'content-type': 'application/json'}; this.readCount = 0; this.sendCount = 0; }
    open(method, url) { this.method = method; this.requestURL = url; }
    send() { this.sendCount++; if (this.sendError) throw this.sendError; return 'original send result'; }
    addEventListener(name, callback, options) { this.listeners.push({name, callback, once: !!options?.once}); }
    removeEventListener(name, callback) { this.listeners = this.listeners.filter(entry => entry.name !== name || entry.callback !== callback); }
    getResponseHeader(name) { return this.headers[name.toLowerCase()] ?? null; }
    get responseText() { this.readCount++; return this.text; }
    emit({url = this.requestURL, text, object, status = 200, responseType = '', headers = {}} = {}) {
      this.responseURL = new URL(url, href).href;
      this.status = status;
      this.responseType = responseType;
      this.text = text ?? '';
      this.response = object;
      this.headers = {...this.headers, ...headers};
      this.event('load');
      this.event('loadend');
    }
    event(name) {
      for (const entry of this.listeners.slice()) {
        if (entry.name !== name) continue;
        if (entry.once) this.listeners.splice(this.listeners.indexOf(entry), 1);
        entry.callback();
      }
    }
  }
  const calls = [];
  const window = {fetch: function(...args) {
    calls.push(args);
    return typeof fetchResult === 'function' ? fetchResult(...args) : Promise.resolve(fetchResult);
  }};
  const location = {href};
  const context = vm.createContext({window, location, XMLHttpRequest: XHR, URL, Set, WeakSet, Map, TextEncoder, TextDecoder});
  vm.runInContext(capture, context, {timeout: 1000});
  return {window, context, location, calls, XHR,
    records: () => plain(window.__douCunMediaResponseData || []),
    status: () => plain(window.__douCunMediaCaptureStatus || null)};
}
function xhrResponse(environment, value, url = endpoint, options = {}) {
  const xhr = new environment.XHR();
  xhr.open('GET', url);
  assert.equal(xhr.send(), 'original send result');
  xhr.emit({text: typeof value === 'string' ? value : payload(value), ...options});
  return xhr;
}
function response(text, url = endpoint, headers = {}) {
  const result = new Response(text, {status: 200, headers: {'content-type': 'application/json', ...headers}});
  Object.defineProperty(result, 'url', {value: url});
  return result;
}
let passed = 0;
async function test(name, body) { await body(); passed++; console.log('PASS', name); }

(async () => {
  await test('installing capture does not start requests or read cookies', () => {
    const env = setup();
    assert.equal(env.calls.length, 0);
    assert.deepEqual(env.records(), []);
    assert.equal(Object.keys(env.window).includes('__douCunMediaResponseData'), false, 'capture property is not enumerable');
  });
  await test('XHR observes only actual current-work slides response and minimizes fields', () => {
    const env = setup();
    const target = work({author: {secret: 'account'}, comments: ['private'], cookies: 'secret-cookie', recommendations: [work({aweme_id: other})]});
    xhrResponse(env, target);
    const records = env.records();
    assert.equal(records.length, 1);
    assert.deepEqual(Object.keys(records[0]).sort(), ['aweme_id', 'desc', 'images']);
    assert.deepEqual(records[0].images[0], {url_list: [image], video: {play_addr: {url_list: [motion]}}});
    assert.doesNotMatch(JSON.stringify(records), /author|account|comments|cookies|private|secret-cookie|recommend/);
  });
  await test('XHR JSON responseType supports single detail object and camelCase image wrappers', () => {
    const env = setup();
    xhrResponse(env, '', detail, {responseType: 'json', object: {aweme_detail: work({images: [{urlList: [image], livePhoto: {video: {downloadAddr: {urlList: [motion]}}}}]})}});
    assert.equal(env.records()[0].images[0].video.play_addr.url_list[0], motion);
  });
  await test('ordinary work-global slideshow audio or video never becomes per-image motion', () => {
    const env = setup();
    xhrResponse(env, work({video: {play_addr: {url_list: [motion]}}, images: [{url_list: [image], is_live_photo: true}]}));
    assert.deepEqual(env.records()[0].images, [{url_list: [image]}]);
  });
  await test('retains original image slots and only valid media', () => {
    const env = setup();
    xhrResponse(env, work({images: [{url_list: [image]}, {url_list: ['https://evil.example/x.jpg']}, {url_list: [image], paired_video: {play_addr: {url_list: ['https://v3.douyinvod.com/a.mp3', motion]}}}]}));
    assert.equal(env.records()[0].images.length, 3);
    assert.deepEqual(env.records()[0].images[1], {});
    assert.deepEqual(env.records()[0].images[2].video.play_addr.url_list, [motion]);
  });
  await test('never reads response body of unrelated hosts endpoints or non-GET requests', () => {
    for (const url of ['https://evil.example/web/api/v2/aweme/slidesinfo', 'https://www.iesdouyin.com.evil.example/web/api/v2/aweme/slidesinfo', 'https://www.douyin.com/aweme/v1/web/user/profile/', 'https://www.douyin.com/aweme/v1/web/aweme/detail/extra', 'http://www.iesdouyin.com/web/api/v2/aweme/slidesinfo']) {
      const env = setup();
      const xhr = xhrResponse(env, work(), url);
      assert.equal(xhr.readCount, 0, url);
      assert.equal(env.records().length, 0, url);
    }
    const env = setup();
    const xhr = new env.XHR(); xhr.open('POST', endpoint); xhr.send(); xhr.emit({text: payload(work())});
    assert.equal(xhr.readCount, 0);
  });
  await test('requested public endpoint redirecting to unrelated endpoint is not read', () => {
    const env = setup();
    const xhr = xhrResponse(env, work(), endpoint, {url: 'https://evil.example/response'});
    assert.equal(xhr.readCount, 0);
    assert.equal(env.records().length, 0);
  });
  await test('unrelated work and recommendations are discarded', () => {
    const env = setup();
    const body = JSON.stringify({aweme_details: [work({aweme_id: other})], recommendations: [work()]});
    xhrResponse(env, body);
    assert.deepEqual(env.records(), []);
  });
  await test('captures current-work video detail without retaining global user data', () => {
    const env = setup();
    xhrResponse(env, JSON.stringify({aweme_detail: {aweme_id: id, desc: 'video', video: {play_addr: {url_list: [motion]}, cover: {url_list: [image]}}}}), detail);
    assert.deepEqual(env.records(), [{aweme_id: id, desc: 'video', video: {play_addr: {url_list: [motion]}}}]);
  });
  await test('XHR caps payload at two MiB and checks content length before body access', () => {
    const env = setup();
    const xhr = xhrResponse(env, work(), endpoint, {headers: {'content-length': String(2 * 1024 * 1024 + 1)}});
    assert.equal(xhr.readCount, 0);
    xhrResponse(env, ' '.repeat(2 * 1024 * 1024 + 1));
    xhrResponse(env, payload(work({desc: '汉'.repeat(800000)})));
    assert.deepEqual(env.records(), []);
  });
  await test('XHR ignores invalid JSON response type media content and non-success status', () => {
    const env = setup();
    xhrResponse(env, '{broken');
    const blob = xhrResponse(env, work(), endpoint, {responseType: 'blob'});
    assert.equal(blob.readCount, 0);
    const html = xhrResponse(env, work(), endpoint, {headers: {'content-type': 'text/html'}});
    assert.equal(html.readCount, 0);
    const denied = xhrResponse(env, work(), endpoint, {status: 403});
    assert.equal(denied.readCount, 0);
    assert.deepEqual(env.records(), []);
  });
  await test('retains at most two distinct minimal records for the current work', () => {
    const env = setup();
    for (let i = 0; i < 10; i++) xhrResponse(env, work({desc: String(i)}));
    assert.deepEqual(env.records().map(item => item.desc), ['8', '9']);
    xhrResponse(env, work({desc: '9'}));
    assert.equal(env.records().length, 2);
  });
  await test('image and motion mirror counts and image count remain bounded', () => {
    const env = setup();
    const urls = Array.from({length: 40}, (_, i) => `https://p3.douyinpic.com/${i}.jpg`);
    const motions = Array.from({length: 40}, (_, i) => `https://v3.douyinvod.com/${i}.mov`);
    xhrResponse(env, work({images: Array.from({length: 80}, () => ({url_list: urls, video: {play_addr: {url_list: motions}}}))}));
    const images = env.records()[0].images;
    assert.equal(images.length, 50);
    assert.equal(images[0].url_list.length, 11);
    assert.equal(images[0].video.play_addr.url_list.length, 8);
  });
  await test('without exact numeric current work identity capture stays disabled', () => {
    for (const href of ['https://v.douyin.com/abc/', 'https://www.douyin.com/', `https://www.douyin.com/user/${id}`, `https://evil.example/slides/${id}`, `https://www.douyin.com/?modal_id=${id}&modal_id=${other}`]) {
      const env = setup({href});
      xhrResponse(env, work());
      assert.equal(env.window.__douCunMediaResponseData, undefined, href);
    }
  });
  await test('stale in-flight responses after work navigation are discarded', () => {
    const env = setup();
    const xhr = new env.XHR(); xhr.open('GET', endpoint); xhr.send();
    env.location.href = `https://www.iesdouyin.com/share/slides/${other}/`;
    xhr.emit({text: payload(work())});
    assert.deepEqual(env.records(), []);
  });
  await test('XHR reuse only captures latest eligible request', () => {
    const env = setup();
    const xhr = new env.XHR();
    xhr.open('GET', endpoint); xhr.send();
    xhr.open('GET', 'https://www.douyin.com/unrelated'); xhr.send();
    xhr.emit({text: payload(work())});
    assert.deepEqual(env.records(), []);
  });
  await test('fetch reads only a clone and returns the original consumable page response', async () => {
    const original = response(payload(work()));
    const env = setup({fetchResult: original});
    const returned = await env.window.fetch(endpoint);
    assert.equal(returned, original);
    assert.equal(await returned.text(), payload(work()));
    await flush();
    assert.equal(env.calls.length, 1, 'no requests were added by capture');
    assert.equal(env.records()[0].images[0].video.play_addr.url_list[0], motion);
  });
  await test('fetch supports Request-like input and does not read disallowed requests', async () => {
    let clones = 0;
    const fake = {status: 200, url: endpoint, clone() { clones++; return response(payload(work())); }};
    const env = setup({fetchResult: fake});
    assert.equal(await env.window.fetch('https://www.douyin.com/unrelated'), fake);
    await flush(); assert.equal(clones, 0);
    assert.equal(await env.window.fetch({url: endpoint, method: 'GET'}), fake);
    await flush(); assert.equal(clones, 1); assert.equal(env.records().length, 1);
  });
  await test('fetch rejects declared oversize before reading the body', async () => {
    let reads = 0;
    const fake = {status: 200, url: endpoint, clone: () => ({
      headers: {get: name => name === 'content-length' ? String(2 * 1024 * 1024 + 1) : 'application/json'},
      body: {getReader() { reads++; throw new Error('must not read'); }}
    })};
    const env = setup({fetchResult: fake}); await env.window.fetch(endpoint); await flush();
    assert.equal(reads, 0); assert.deepEqual(env.records(), []);
  });
  await test('fetch cancels only clone when streaming actual bytes exceed two MiB', async () => {
    let canceled = 0, released = 0, textCalls = 0;
    const fake = {status: 200, url: endpoint, clone: () => ({
      headers: {get: () => null}, text() { textCalls++; },
      body: {getReader: () => ({read: async () => ({done: false, value: new Uint8Array(2 * 1024 * 1024 + 1)}), cancel: async () => { canceled++; }, releaseLock() { released++; }})}
    })};
    const env = setup({fetchResult: fake}); assert.equal(await env.window.fetch(endpoint), fake); await flush();
    assert.equal(canceled, 1); assert.equal(released, 1); assert.equal(textCalls, 0); assert.deepEqual(env.records(), []);
  });
  await test('fetch never falls back to an unbounded response.text getter', async () => {
    let reads = 0;
    const fake = {status: 200, url: endpoint, clone: () => ({headers: {get: () => null}, body: null, text() { reads++; }})};
    const env = setup({fetchResult: fake}); await env.window.fetch(endpoint); await flush();
    assert.equal(reads, 0); assert.deepEqual(env.records(), []);
  });
  await test('original fetch rejection remains a rejection', async () => {
    const error = new Error('page request failed');
    const env = setup({fetchResult: () => Promise.reject(error)});
    await assert.rejects(env.window.fetch(endpoint), actual => actual === error);
    assert.deepEqual(env.records(), []);
  });
  await test('reinstalling capture does not stack wrappers', () => {
    const env = setup(); const fetch = env.window.fetch; const open = env.XHR.prototype.open;
    vm.runInContext(capture, env.context, {timeout: 1000});
    assert.equal(env.window.fetch, fetch); assert.equal(env.XHR.prototype.open, open);
  });
  await test('captured minimal work flows into normal video probe with per-image motion', () => {
    const env = setup(); xhrResponse(env, work());
    env.context.location.pathname = new URL(page).pathname;
    env.context.document = {title: 'target', body: {innerText: ''}, querySelectorAll: () => [], getElementById: () => null};
    const result = vm.runInContext(probe, env.context, {timeout: 1000});
    assert.equal(result.candidates.length, 1);
    assert.equal(result.candidates[0].imageIndex, 1);
    assert.deepEqual(plain(result.candidates[0].pairedVideoURLs), [motion]);
  });
  await test('capture status exposes only a snapshot of current work counters', () => {
    const env = setup();
    assert.deepEqual(env.status(), {workID: id, pending: 0, completed: 0});
    assert.equal(Object.keys(env.window).includes('__douCunMediaCaptureStatus'), false);
    const copy = env.window.__douCunMediaCaptureStatus; copy.pending = 999;
    assert.equal(env.status().pending, 0);
    assert.equal(env.calls.length, 0);
  });
  await test('XHR pending begins at send and valid media settles exactly once', () => {
    const env = setup(), xhr = new env.XHR();
    xhr.open('GET', endpoint);
    assert.equal(env.status().pending, 0);
    xhr.send();
    assert.deepEqual(env.status(), {workID: id, pending: 1, completed: 0});
    xhr.emit({text: payload(work())});
    assert.deepEqual(env.status(), {workID: id, pending: 0, completed: 1});
    xhr.event('loadend'); xhr.event('error'); xhr.emit({text: payload(work())});
    assert.deepEqual(env.status(), {workID: id, pending: 0, completed: 1});
  });
  await test('XHR errors abort timeout and loadend settle without false completion', () => {
    for (const event of ['error', 'abort', 'timeout', 'loadend']) {
      const env = setup(), xhr = new env.XHR(); xhr.open('GET', endpoint); xhr.send();
      xhr.event(event); xhr.event('loadend');
      assert.deepEqual(env.status(), {workID: id, pending: 0, completed: 0}, event);
      xhr.emit({text: payload(work())});
      assert.equal(xhr.readCount, 0, 'late load after settlement is ignored');
      assert.deepEqual(env.records(), []);
    }
  });
  await test('XHR synchronous send failure settles and preserves the original error', () => {
    const env = setup(), xhr = new env.XHR(), error = new Error('send failed');
    xhr.open('GET', endpoint); xhr.sendError = error;
    assert.throws(() => xhr.send(), actual => actual === error);
    assert.deepEqual(env.status(), {workID: id, pending: 0, completed: 0});
  });
  await test('XHR reuse settles old pending before tracking a new request', () => {
    const env = setup(), xhr = new env.XHR();
    xhr.open('GET', endpoint); xhr.send(); assert.equal(env.status().pending, 1);
    xhr.open('GET', detail); assert.equal(env.status().pending, 0);
    xhr.send(); assert.equal(env.status().pending, 1);
    xhr.emit({text: JSON.stringify({aweme_detail: work()})});
    assert.deepEqual(env.status(), {workID: id, pending: 0, completed: 1});
  });
  await test('reused XHR does not retain listeners after success or failure settlement', () => {
    const env = setup(), xhr = new env.XHR();
    for (let index = 0; index < 60; index++) {
      xhr.open('GET', endpoint); xhr.send();
      if (index % 2) xhr.event('error');
      else xhr.emit({text: payload(work())});
      assert.equal(xhr.listeners.length, 0, 'all safety listeners removed after settling');
    }
    assert.deepEqual(env.status(), {workID: id, pending: 0, completed: 30});
  });
  await test('unrecognized malformed denied and oversize responses never mark media complete', () => {
    const env = setup();
    xhrResponse(env, '{broken');
    xhrResponse(env, JSON.stringify({aweme_details: [work({aweme_id: other})]}));
    xhrResponse(env, JSON.stringify({aweme_details: [work({images: [], video: null})]}));
    xhrResponse(env, work(), endpoint, {status: 403});
    xhrResponse(env, work(), endpoint, {headers: {'content-length': String(2 * 1024 * 1024 + 1)}});
    assert.deepEqual(env.status(), {workID: id, pending: 0, completed: 0});
  });
  await test('fetch headers do not settle pending until its cloned JSON body completes', async () => {
    let provideBody;
    const first = new Promise(resolve => { provideBody = resolve; });
    let reads = 0;
    const fake = {status: 200, url: endpoint, clone: () => ({headers: {get: () => null}, body: {getReader: () => ({
      read: () => reads++ === 0 ? first : Promise.resolve({done: true}), releaseLock() {}
    })}})};
    const env = setup({fetchResult: fake});
    assert.equal(await env.window.fetch(endpoint), fake);
    assert.deepEqual(env.status(), {workID: id, pending: 1, completed: 0});
    provideBody({done: false, value: new TextEncoder().encode(payload(work()))});
    await flush();
    assert.deepEqual(env.status(), {workID: id, pending: 0, completed: 1});
  });
  await test('fetch rejection and synchronous throw both settle while retaining error identity', async () => {
    const error = new Error('original request error');
    const rejected = setup({fetchResult: () => Promise.reject(error)});
    await assert.rejects(rejected.window.fetch(endpoint), actual => actual === error);
    assert.deepEqual(rejected.status(), {workID: id, pending: 0, completed: 0});
    const thrown = setup({fetchResult: () => { throw error; }});
    assert.throws(() => thrown.window.fetch(endpoint), actual => actual === error);
    assert.deepEqual(thrown.status(), {workID: id, pending: 0, completed: 0});
  });
  await test('fetch clone and body errors settle pending without media readiness', async () => {
    for (const fake of [
      {status: 200, url: endpoint, clone() { throw new Error('clone'); }},
      {status: 200, url: endpoint, clone: () => ({headers: {get: () => null}, body: {getReader: () => ({read: async () => { throw new Error('body'); }, releaseLock() {}})}})}
    ]) {
      const env = setup({fetchResult: fake});
      assert.equal(await env.window.fetch(endpoint), fake); await flush();
      assert.deepEqual(env.status(), {workID: id, pending: 0, completed: 0});
    }
  });
  await test('work navigation resets counters and old response cannot settle the new work', () => {
    const env = setup(), old = new env.XHR(); old.open('GET', endpoint); old.send();
    env.location.href = `https://www.iesdouyin.com/share/slides/${other}/`;
    assert.deepEqual(env.status(), {workID: other, pending: 0, completed: 0});
    const next = new env.XHR(); next.open('GET', endpoint.replace(id, other)); next.send();
    old.emit({text: payload(work())});
    assert.deepEqual(env.status(), {workID: other, pending: 1, completed: 0});
    assert.deepEqual(env.records(), []);
    next.emit({text: payload(work({aweme_id: other}))});
    assert.deepEqual(env.status(), {workID: other, pending: 0, completed: 1});
    assert.equal(env.records()[0].aweme_id, other);
  });
  await test('A to B to A navigation does not accept old A response into a new epoch', () => {
    const env = setup(), xhr = new env.XHR(); xhr.open('GET', endpoint); xhr.send();
    env.location.href = `https://www.iesdouyin.com/share/slides/${other}/`; env.status();
    env.location.href = page; env.status();
    xhr.emit({text: payload(work())});
    assert.deepEqual(env.records(), []);
    assert.deepEqual(env.status(), {workID: id, pending: 0, completed: 0});
  });
  await test('pending tracker is capped and all tracked cancellation paths drain to zero', () => {
    const env = setup(), requests = [];
    for (let index = 0; index < 80; index++) {
      const xhr = new env.XHR(); xhr.open('GET', endpoint); xhr.send(); requests.push(xhr);
    }
    assert.equal(env.status().pending, 32);
    for (const xhr of requests) { xhr.event('abort'); xhr.event('loadend'); }
    assert.deepEqual(env.status(), {workID: id, pending: 0, completed: 0});
  });
  await test('recognized completion counter remains bounded across repeated work responses', () => {
    const env = setup();
    for (let index = 0; index < 1005; index++) xhrResponse(env, work());
    assert.deepEqual(env.status(), {workID: id, pending: 0, completed: 1000});
    assert.equal(env.records().length, 1);
  });
  await test('inline static preview remains pending until captured dynamic work response finishes', () => {
    const env = setup(), xhr = new env.XHR();
    env.context.location.pathname = new URL(page).pathname;
    env.context.document = {title: 'target', body: {innerText: ''}, querySelectorAll: () => [], getElementById: () => null};
    env.window._ROUTER_DATA = {aweme_id: id, images: [{url_list: [image]}]};
    xhr.open('GET', endpoint); xhr.send();
    const initial = vm.runInContext(probe, env.context, {timeout: 1000});
    assert.equal(initial.hasStructuredImages, true);
    assert.equal(initial.candidates[0].pairedVideoURLs, undefined);
    assert.deepEqual(env.status(), {workID: id, pending: 1, completed: 0});
    xhr.emit({text: payload(work())});
    const final = vm.runInContext(probe, env.context, {timeout: 1000});
    assert.deepEqual(plain(final.candidates[0].pairedVideoURLs), [motion]);
    assert.deepEqual(env.status(), {workID: id, pending: 0, completed: 1});
  });
  await test('stale pending fetch body cannot populate records after target work changed', async () => {
    let provideBody, reads = 0;
    const chunk = new Promise(resolve => { provideBody = resolve; });
    const fake = {status: 200, url: endpoint, clone: () => ({headers: {get: () => null}, body: {getReader: () => ({
      read: () => reads++ === 0 ? chunk : Promise.resolve({done: true}), releaseLock() {}
    })}})};
    const env = setup({fetchResult: fake}); await env.window.fetch(endpoint);
    env.location.href = `https://www.iesdouyin.com/share/slides/${other}/`; env.status();
    env.location.href = page; env.status();
    provideBody({done: false, value: new TextEncoder().encode(payload(work()))}); await flush();
    assert.deepEqual(env.records(), []);
    assert.deepEqual(env.status(), {workID: id, pending: 0, completed: 0});
  });
  for (const name of ['livephoto-network.json', 'livephoto2-network.json']) {
    const file = path.join(__dirname, '../.validation', name);
    if (!fs.existsSync(file)) continue;
    await test(`existing private capture ${name} exposes 19 images but no motion`, () => {
      const fixture = JSON.parse(fs.readFileSync(file, 'utf8'));
      const entry = fixture.entries.find(item => item.url.includes('/web/api/v2/aweme/slidesinfo'));
      assert.ok(entry);
      const env = setup(); xhrResponse(env, entry.text);
      const records = env.records();
      assert.equal(records.length, 1);
      assert.equal(records[0].images.length, 19);
      assert.equal(records[0].images.filter(item => item.video).length, 0);
      assert.ok(Object.keys(records[0]).every(key => ['aweme_id', 'desc', 'images'].includes(key)));
    });
  }
  await test('mixed clip types survive minimization without forcing them all into Live Photos', () => {
    const env = setup();
    const cdn = 'https://v5-se-ex-mc-default.365yg.com/video/tos/full.mp4?signature=keep%2Fwatermark';
    xhrResponse(env, work({images: [
      {clip_type: 4, url_list: [image], video: {duration: 6000, play_addr: {url_list: [cdn]}}},
      {clip_type: 2, url_list: [image]},
      {clip_type: 3, url_list: [image], video: {play_addr: {url_list: [motion]}}}
    ]}));
    const items = env.records()[0].images;
    assert.deepEqual(items.map(item => item.clip_type), [4, 2, 3]);
    assert.equal(items[0].video.play_addr.url_list[0], cdn);
    env.context.location.pathname = new URL(page).pathname;
    env.context.document = {title: 'mixed', body: {innerText: ''}, getElementById: () => null, querySelectorAll: () => []};
    const detected = plain(vm.runInContext(probe, env.context, {timeout: 1000}));
    assert.equal(detected.candidates[0].kind, 'video');
    assert.equal(detected.candidates[0].albumIndex, 1);
    assert.equal(detected.candidates[2].kind, 'image');
    assert.deepEqual(detected.candidates[2].pairedVideoURLs, [motion]);
  });
  await test('video-only albums retain typed slots even without poster URLs', () => {
    const env = setup();
    xhrResponse(env, work({images: [{clip_type: 1, video: {play_addr: {url_list: [motion]}}}, {clip_type: 4}]}));
    assert.equal(env.records()[0].images.length, 2);
    assert.equal(env.records()[0].images[0].clip_type, 1);
    assert.equal(env.records()[0].images[0].video.play_addr.url_list[0], motion);
    assert.deepEqual(env.records()[0].images[1], {clip_type: 4});
    assert.equal(env.status().completed, 1);
  });
  await test('missing DefaultClip video is not minimized into an ordinary static image', () => {
    const env = setup(); xhrResponse(env, work({images: [{clip_type: 4, url_list: [image]}]}));
    env.context.location.pathname = new URL(page).pathname;
    env.context.document = {title: 'missing clip', body: {innerText: ''}, getElementById: () => null, querySelectorAll: () => []};
    const detected = plain(vm.runInContext(probe, env.context, {timeout: 1000}));
    assert.equal(detected.candidates.length, 0);
    assert.match(detected.diagnostic, /第1项视频未取得/);
  });
  await test('new CDN acceptance remains video-only and rejects spoofed hosts', () => {
    const env = setup();
    xhrResponse(env, work({images: [
      {clip_type: 1, video: {play_addr: {url_list: ['https://v11-default.365yg.com/a.mp4', 'https://365yg.com.evil.example/a.mp4']}}},
      {clip_type: 2, url_list: ['https://v11-default.365yg.com/a.jpg']}
    ]}));
    assert.deepEqual(env.records()[0].images[0].video.play_addr.url_list, ['https://v11-default.365yg.com/a.mp4']);
    assert.equal(env.records()[0].images[1].url_list, undefined);
  });
  const santaPath = path.join(__dirname, '../.validation/santabarbara-network.json');
  if (fs.existsSync(santaPath)) await test('actual private SantaBarbara response retains full two-video ten-image album', () => {
    const raw = JSON.parse(fs.readFileSync(santaPath, 'utf8'));
    const entry = raw.entries.find(item => item.url.includes('/slidesinfo'));
    const targetWork = JSON.parse(entry.text).aweme_details[0];
    const current = String(targetWork.aweme_id);
    const href = `https://www.iesdouyin.com/share/slides/${current}/`;
    const env = setup({href}); xhrResponse(env, entry.text);
    assert.deepEqual(env.records()[0].images.map(item => item.clip_type), [4, 2, 4, 2, 2, 2, 2, 2, 2, 2, 2, 2]);
    env.context.location.pathname = new URL(href).pathname;
    env.context.document = {title: 'Santa Barbara', body: {innerText: ''}, getElementById: () => null, querySelectorAll: () => []};
    const detected = plain(vm.runInContext(probe, env.context, {timeout: 1000}));
    assert.equal(detected.candidates.length, 12);
    assert.deepEqual(detected.candidates.filter(item => item.kind === 'video').map(item => item.albumIndex), [1, 3]);
    assert.equal(detected.candidates.filter(item => item.kind === 'image').length, 10);
    assert.ok(detected.candidates.every(item => !item.pairedVideoURLs));
  });

  await test('single image capture retains minimal validated soundtrack without music profile data', () => {
    const env = setup();
    const voice = 'https://sf3-cdn-tos.douyinstatic.com/obj/ies-music/voice.mp3?token=a%2Fb';
    xhrResponse(env, work({images: [{url_list: [image]}], music: {play_url: {url_list: [voice]}, author: 'not retained', cover_hd: {url_list: [image]}}}));
    assert.equal(env.records()[0].audio_track.urls[0], voice);
    assert.doesNotMatch(JSON.stringify(env.records()), /not retained|cover_hd/);
    env.context.document = {title: 'test', body: {innerText: ''}, querySelectorAll: () => [], getElementById: () => null};
    env.context.location.pathname = new URL(page).pathname;
    const result = plain(vm.runInContext(probe, env.context, {timeout: 1000}));
    assert.equal(result.candidates[0].isSingleImagePost, true);
    assert.equal(result.candidates[0].imageAudio.urls[0], voice);
  });
  await test('multi-image capture omits global music and does not collect recommendations', () => {
    const env = setup();
    xhrResponse(env, work({images: [{url_list: [image]}, {url_list: [image]}], music: {play_url: {url_list: ['https://sf3-cdn-tos.douyinstatic.com/a.mp3']}}}));
    assert.equal(env.records()[0].audio_track, undefined);
  });
  await test('audio capture rejects spoofed hosts and music-cover fallbacks', () => {
    for (const music of [{play_url: {url_list: ['https://douyinstatic.com.evil.example/a.mp3']}}, {cover_hd: {url_list: ['https://sf3-cdn-tos.douyinstatic.com/a.mp3']}}]) {
      const env = setup(); xhrResponse(env, work({images: [{url_list: [image]}], music}));
      assert.equal(env.records()[0].audio_track, undefined);
    }
  });

  console.log(`\n${passed} MediaCapture tests passed. Mock page-issued requests only; no network or WebView.`);
})().catch(error => { console.error(error); process.exitCode = 1; });
