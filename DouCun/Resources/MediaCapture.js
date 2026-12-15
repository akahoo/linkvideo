(() => {
  'use strict';
  // Observe only responses to requests the public page itself made. This script never
  // starts/replays a request, changes credentials, sends data or stores raw responses.
  const pageHosts = new Set(['www.douyin.com', 'm.douyin.com', 'www.iesdouyin.com', 'm.iesdouyin.com', 'iesdouyin.com']);
  const endpoints = new Set(['/web/api/v2/aweme/slidesinfo', '/aweme/v1/web/aweme/detail']);
  const MAX_BYTES = 2 * 1024 * 1024, MAX_IMAGES = 50, MAX_RECORDS = 2, MAX_URL_LENGTH = 16384;
  const normalize = value => String(value).toLowerCase().replaceAll('_', '');
  const imageDomains = ['douyinpic.com', 'byteimg.com', 'ibytedtos.com', 'bytecdn.com', 'pstatp.com', 'douyin.com', 'iesdouyin.com', 'snssdk.com', 'amemv.com', 'bytedance.com'];
  const videoDomains = ['douyin.com', 'iesdouyin.com', 'douyinvod.com', 'bytecdn.com', 'ibytedtos.com', 'ixigua.com', 'snssdk.com', 'amemv.com', 'pstatp.com', 'toutiaovod.com', 'volccdn.com', 'bytedance.com', 'zcidclink.com', '365yg.com'];
  const stillFields = ['displayimage', 'originimage', 'image', 'imageurl', 'watermarkimage', 'downloadimage', 'urllist', 'downloadurllist', 'url', 'src', 'mainurl'];
  const motionRoots = ['video', 'livephoto', 'motionphoto', 'pairedvideo', 'livephotovideo', 'livephotovideos', 'motionvideo', 'dynamicvideo', 'clipvideo', 'videourl', 'videourllist', 'motionurl'];
  const motionFields = ['playaddr', 'playaddrh264', 'playaddrbytevc1', 'downloadaddr', 'playurl', 'downloadurl', 'urllist', 'downloadurllist', 'url', 'src', 'mainurl', ...motionRoots];
  const ownState = Object.prototype.hasOwnProperty.call(window, '__douCunMediaResponseData');
  if (ownState) return; // One installation per page; page navigation creates a new document.
  let initialPage;
  try { initialPage = new URL(location.href); } catch (_) { return; }
  if (initialPage.protocol !== 'https:' || !pageHosts.has(initialPage.hostname.toLowerCase())) return;

  function targetID() {
    try {
      const page = new URL(location.href);
      if (page.protocol !== 'https:' || !pageHosts.has(page.hostname.toLowerCase())) return null;
      const modal = page.searchParams.getAll('modal_id');
      if (modal.length) return modal.every(value => /^\d{10,32}$/.test(value) && value === modal[0]) ? modal[0] : null;
      return page.pathname.match(/^\/(?:share\/)?(?:video|note|slides)\/(\d{10,32})\/?$/)?.[1] || null;
    } catch (_) { return null; }
  }
  // A short link or feed without a work ID is not enough to capture anything.
  if (!targetID()) return;
  const captured = [];
  Object.defineProperty(window, '__douCunMediaResponseData', {value: captured, configurable: true});
  const MAX_PENDING = 32, MAX_COMPLETED = 1000;
  let currentStatus = {workID: targetID(), pending: 0, completed: 0};
  function statusForCurrentWork() {
    const id = targetID();
    if (id !== currentStatus.workID) {
      // A different object is also an epoch token: a late A request cannot affect
      // a new A after the page has been observed navigating through work B.
      currentStatus = {workID: id, pending: 0, completed: 0};
      captured.length = 0;
    }
    return currentStatus;
  }
  Object.defineProperty(window, '__douCunMediaCaptureStatus', {configurable: true, get() {
    const state = statusForCurrentWork();
    return {workID: state.workID, pending: state.pending, completed: state.completed};
  }});
  function beginRequest() {
    const state = statusForCurrentWork();
    if (!state.workID || state.pending >= MAX_PENDING) return null;
    state.pending++;
    return {state, target: state.workID, settled: false};
  }
  function isCurrentRequest(request) {
    return !!request && !request.settled && request.state === statusForCurrentWork();
  }
  function settleRequest(request, recognized = false) {
    if (!request || request.settled) return;
    const state = statusForCurrentWork();
    request.settled = true;
    const cleanup = request.cleanup;
    request.cleanup = null;
    try { cleanup?.(); } catch (_) { /* Do not affect the page's event dispatch. */ }
    if (request.state !== state) return;
    state.pending = Math.max(0, state.pending - 1);
    if (recognized) state.completed = Math.min(MAX_COMPLETED, state.completed + 1);
  }

  function allowedResponseURL(raw) {
    if (typeof raw !== 'string' || raw.length > MAX_URL_LENGTH) return false;
    try {
      const url = new URL(raw, location.href);
      return url.protocol === 'https:' && !url.username && !url.password && (!url.port || url.port === '443')
        && pageHosts.has(url.hostname.toLowerCase()) && endpoints.has(url.pathname.replace(/\/$/, ''));
    } catch (_) { return false; }
  }
  function mediaURL(raw, image) {
    if (typeof raw !== 'string' || raw !== raw.trim() || raw.length > MAX_URL_LENGTH) return null;
    try {
      const url = new URL(raw), host = url.hostname.toLowerCase();
      if (url.protocol !== 'https:' || url.username || url.password || (url.port && url.port !== '443')) return null;
      if (!(image ? imageDomains : videoDomains).some(domain => host === domain || host.endsWith('.' + domain))) return null;
      if (/\.(?:m3u8|mpd|m4s|ts|mp3|m4a|aac|wav|flac|ogg|opus|html?|json|js|css)$/i.test(url.pathname)) return null;
      if (image && /\.(?:mp4|mov|webm|m4v|mkv|avi)$/i.test(url.pathname)) return null;
      if (!image && /\.(?:jpe?g|png|gif|webp|heic|heif|avif|bmp|svg|ico)$/i.test(url.pathname)) return null;
      for (const [key, value] of url.searchParams) {
        if (!['mimetype', 'mime', 'contenttype', 'format', 'imagefmt'].includes(normalize(key))) continue;
        const type = value.toLowerCase();
        if (/^audio|mpegurl|dash\+xml/.test(type)) return null;
        if (!image && /^(?:image|jpg$|jpeg$|png$|gif$|webp$|heic$|heif$|avif$)/.test(type)) return null;
        if (image && /^(?:video|mp4$|mov$|m4v$|webm$)/.test(type)) return null;
      }
      return raw; // Signed URL and watermark variant are preserved exactly.
    } catch (_) { return null; }
  }
  function field(object, name) {
    if (!object || typeof object !== 'object' || Array.isArray(object)) return undefined;
    for (const key of Object.keys(object).slice(0, 256)) if (normalize(key) === name) return object[key];
    return undefined;
  }
  function addresses(root, image, fields, cap) {
    const result = [], seen = new WeakSet();
    let budget = 256;
    function visit(value, depth = 0) {
      if (value == null || depth > 10 || budget-- <= 0 || result.length >= cap) return;
      if (typeof value === 'string') {
        const url = mediaURL(value, image);
        if (url && !result.includes(url)) result.push(url);
      } else if (typeof value === 'object' && !seen.has(value)) {
        seen.add(value);
        if (Array.isArray(value)) value.slice(0, 32).forEach(item => visit(item, depth + 1));
        else for (const name of fields) visit(field(value, name), depth + 1);
      }
    }
    visit(root);
    return result;
  }
  function photoRecord(image) {
    if (!image || typeof image !== 'object' || Array.isArray(image)) return {};
    const rawType = field(image, 'cliptype');
    const clipType = typeof rawType === 'number' && Number.isInteger(rawType) ? rawType
      : typeof rawType === 'string' && /^\d+$/.test(rawType) ? Number(rawType) : null;
    const result = clipType == null ? {} : {clip_type: clipType};
    const still = addresses(image, true, stillFields, 11);
    if (still.length) result.url_list = still;
    // Preserve explicit Video/Default slots even when only the video, or no video URL yet, exists.
    if (!still.length && clipType !== 1 && clipType !== 4) return result;
    const paired = [];
    if (clipType == null || clipType === 1 || clipType === 3 || clipType === 4) {
      for (const key of motionRoots) {
        const raw = field(image, key);
        if (raw == null) continue;
        for (const url of addresses(raw, false, motionFields, 8)) if (!paired.includes(url) && paired.length < 8) paired.push(url);
      }
    }
    if (paired.length) result.video = {play_addr: {url_list: paired}};
    return result;
  }
  function audioURL(raw) {
    if (typeof raw !== 'string' || raw !== raw.trim() || raw.length > 16384) return null;
    try {
      const url = new URL(raw), host = url.hostname.toLowerCase();
      const domains = ['douyinstatic.com', 'douyinvod.com', 'douyin.com', 'iesdouyin.com', 'bytecdn.com', 'ibytedtos.com', 'snssdk.com', 'amemv.com', 'pstatp.com', 'toutiaovod.com', 'volccdn.com', 'bytedance.com'];
      if (url.protocol !== 'https:' || url.username || url.password || (url.port && url.port !== '443') || !domains.some(d => host === d || host.endsWith('.' + d))) return null;
      if (/\.(?:jpe?g|png|gif|webp|heic|heif|avif|svg|ico|m3u8|mpd|m4s|ts|html?|json|js|css)$/i.test(url.pathname)) return null;
      for (const [key, value] of url.searchParams) if (['mime', 'mimetype', 'contenttype', 'format'].includes(normalize(key)) && (/^image|mpegurl|dash\+xml/i.test(value))) return null;
      return raw;
    } catch (_) { return null; }
  }
  function workAudio(value) {
    const get = (object, key) => {
      if (!object || typeof object !== 'object' || Array.isArray(object)) return undefined;
      const found = Object.keys(object).slice(0, 256).find(k => normalize(k) === key);
      return found === undefined ? undefined : object[found];
    };
    const prior = get(value, 'audiotrack');
    if (prior && Array.isArray(prior.urls)) {
      const urls = [...new Set(prior.urls.slice(0, 8).map(audioURL).filter(Boolean))];
      const start = prior.startSeconds ?? 0, duration = prior.durationSeconds;
      if (urls.length && Number.isFinite(start) && start >= 0 && start <= 3600 && (duration == null || (Number.isFinite(duration) && duration > 0 && duration <= 600))) {
        return {urls, source: prior.source === 'original' ? 'original' : 'music', startSeconds: start, ...(duration != null ? {durationSeconds: duration} : {})};
      }
    }
    for (const name of ['originalaudio', 'originalsound', 'audio', 'music']) {
      const root = get(value, name), urls = [];
      let budget = 128;
      function visit(item, depth = 0) {
        if (depth >= 6 || budget-- <= 0 || urls.length >= 8) return;
        if (typeof item === 'string') { const safe = audioURL(item); if (safe && !urls.includes(safe)) urls.push(safe); }
        else if (Array.isArray(item)) item.slice(0, 16).forEach(v => visit(v, depth + 1));
        else if (item && typeof item === 'object') for (const key of ['urllist', 'url', 'src']) visit(get(item, key), depth + 1);
      }
      for (const key of ['playurl', 'playaddr', 'audioaddr', 'audiourl']) visit(get(root, key));
      if (urls.length) return {urls, source: name === 'music' ? 'music' : 'original', startSeconds: 0};
    }
    return null;
  }
  function minimizeWork(value, id) {
    if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
    const ownID = field(value, 'awemeid') ?? field(value, 'itemid');
    if (ownID == null || String(ownID) !== id) return null;
    let images = field(value, 'images');
    if (!Array.isArray(images) || !images.length) {
      const post = field(value, 'imagepostinfo') ?? field(value, 'imagepost');
      images = field(post, 'images') ?? field(post, 'imagelist');
    }
    const result = {aweme_id: id};
    const title = field(value, 'desc') ?? field(value, 'title');
    if (typeof title === 'string') result.desc = title.slice(0, 200);
    if (Array.isArray(images) && images.length) {
      if (images.length > 1) {
        const track = workAudio(value);
        if (track) result.audio_track = track;
        result.albumSize = images.length;
      }
      result.images = images.slice(0, MAX_IMAGES).map(photoRecord);
      if (!result.images.some(image => image.url_list?.length || image.clip_type === 1 || image.clip_type === 4)) return null;
    } else {
      const urls = addresses(field(value, 'video'), false, motionFields, 8);
      if (!urls.length) return null;
      result.video = {play_addr: {url_list: urls}};
    }
    return result;
  }
  function remember(object, request) {
    if (!isCurrentRequest(request)) return false;
    const id = request.target;
    let recognized = false;
    // Only recognized work containers are searched; never generic recommendation/user trees.
    const containers = ['awemedetails', 'awemedetail', 'itemlist', 'iteminfo', 'itemstruct', 'data', 'result'];
    let budget = 300;
    const visited = new WeakSet();
    function walk(value, depth = 0) {
      if (!value || typeof value !== 'object' || depth > 8 || budget-- <= 0 || visited.has(value)) return;
      visited.add(value);
      if (Array.isArray(value)) { value.slice(0, 50).forEach(item => walk(item, depth + 1)); return; }
      const work = minimizeWork(value, id);
      if (work) {
        recognized = true;
        for (let index = captured.length - 1; index >= 0; index--) if (captured[index].aweme_id !== id) captured.splice(index, 1);
        const serialized = JSON.stringify(work);
        if (!captured.some(prior => JSON.stringify(prior) === serialized)) {
          if (captured.length >= MAX_RECORDS) captured.shift();
          captured.push(work);
        }
        return;
      }
      for (const key of containers) walk(field(value, key), depth + 1);
    }
    walk(object);
    return recognized;
  }
  function acceptText(text, request) {
    if (!isCurrentRequest(request) || typeof text !== 'string' || !text || text.length > MAX_BYTES) return false;
    // A char-length check alone is not a byte bound for UTF-8.
    if (new TextEncoder().encode(text).byteLength > MAX_BYTES) return false;
    try { return remember(JSON.parse(text), request); } catch (_) { return false; }
  }
  async function captureFetch(response, request) {
    let reader;
    try {
      const size = Number(response.headers?.get('content-length'));
      if (Number.isFinite(size) && size > MAX_BYTES) return;
      const type = response.headers?.get('content-type') || '';
      if (type && !/json|text\/plain/i.test(type)) return;
      // Never use unbounded response.text() on a response of unknown length.
      if (!response.body || typeof response.body.getReader !== 'function') return;
      reader = response.body.getReader();
      const decoder = new TextDecoder();
      let count = 0, text = '';
      while (true) {
        const chunk = await reader.read();
        if (chunk.done) break;
        count += chunk.value.byteLength;
        if (count > MAX_BYTES) { await reader.cancel(); return; }
        text += decoder.decode(chunk.value, {stream: true});
      }
      text += decoder.decode();
      return acceptText(text, request);
    } catch (_) { return false; }
    finally { try { reader?.releaseLock(); } catch (_) {} }
  }

  // Request state is per XHR instance and is discarded after completion/reuse.
  const xhrStates = new WeakMap();
  const prototype = typeof XMLHttpRequest === 'function' ? XMLHttpRequest.prototype : null;
  if (prototype && typeof prototype.open === 'function' && typeof prototype.send === 'function') {
    const open = prototype.open, send = prototype.send;
    prototype.open = function(method, rawURL) {
      settleRequest(xhrStates.get(this)?.request);
      xhrStates.delete(this);
      const result = open.apply(this, arguments);
      if (String(method).toUpperCase() === 'GET' && typeof rawURL === 'string' && allowedResponseURL(rawURL)) {
        xhrStates.set(this, {attached: false, request: null});
      }
      return result;
    };
    prototype.send = function() {
      const state = xhrStates.get(this);
      if (state && !state.attached) {
        state.attached = true;
        state.request = beginRequest();
        if (state.request) {
          const request = state.request;
          const handlers = [];
          const listen = (name, handler) => {
            handlers.push([name, handler]);
            this.addEventListener(name, handler, {once: true});
          };
          request.cleanup = () => {
            for (const [name, handler] of handlers) this.removeEventListener?.(name, handler);
            handlers.length = 0;
          };
          listen('load', () => {
            let recognized = false;
            try {
              if (xhrStates.get(this) !== state || !isCurrentRequest(request)) return;
              if (this.status < 200 || this.status >= 300 || !allowedResponseURL(this.responseURL || '')) return;
              const size = Number(this.getResponseHeader?.('content-length'));
              if (Number.isFinite(size) && size > MAX_BYTES) return;
              const type = this.getResponseHeader?.('content-type') || '';
              if (type && !/json|text\/plain/i.test(type)) return;
              if (this.responseType === 'json') {
                const text = JSON.stringify(this.response);
                recognized = acceptText(text, request);
              } else if (this.responseType === '' || this.responseType === 'text') {
                recognized = acceptText(this.responseText, request);
              }
            } catch (_) { /* Cross-origin/type getters may throw. */ }
            finally { settleRequest(request, recognized); }
          });
          // loadend is a safety net; a successful load already settled exactly once.
          for (const event of ['error', 'abort', 'timeout', 'loadend']) {
            listen(event, () => settleRequest(request));
          }
        }
      }
      try { return send.apply(this, arguments); }
      catch (error) { settleRequest(state?.request); throw error; }
    };
  }
  if (typeof window.fetch === 'function') {
    const originalFetch = window.fetch;
    window.fetch = function(input, init) {
      let eligible = false;
      try {
        const raw = typeof input === 'string' ? input : input instanceof URL ? input.href : input?.url;
        const method = init?.method || input?.method || 'GET';
        eligible = String(method).toUpperCase() === 'GET' && allowedResponseURL(raw);
      } catch (_) { /* Do not affect the original fetch invocation. */ }
      const request = eligible ? beginRequest() : null;
      let pending;
      try { pending = originalFetch.apply(this, arguments); }
      catch (error) { settleRequest(request); throw error; }
      if (!request) return pending;
      return pending.then(response => {
        let readingClone = false;
        try {
          if (isCurrentRequest(request) && response.status >= 200 && response.status < 300 && allowedResponseURL(response.url || '')) {
            // Pending includes reading the clone: headers alone do not mean media is ready.
            const clone = response.clone();
            readingClone = true;
            void captureFetch(clone, request).then(
              recognized => settleRequest(request, !!recognized),
              () => settleRequest(request)
            );
          }
        } catch (_) { /* Preserve the page's successful response. */ }
        if (!readingClone) settleRequest(request);
        return response;
      }, error => {
        settleRequest(request);
        throw error;
      });
    };
  }
})()
