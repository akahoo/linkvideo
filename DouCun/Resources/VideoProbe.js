(() => {
  'use strict';
  // User-triggered evaluation only: no observers, network hooks or requests.
  const MAX_VIDEOS = 30, MAX_IMAGES = 50, MAX_TOTAL = 60, MAX_ALTERNATIVES = 10;
  const normalize = key => String(key).toLowerCase().replaceAll('_', '');
  const pageURL = new URL(location.href);
  const expectedID = location.pathname.match(/\/(?:video|note|slides)\/(\d{10,})(?:\/|$)/)?.[1]
    || pageURL.searchParams.get('modal_id');
  const photoPage = /\/(?:note|slides)\//.test(location.pathname);
  const videoDomains = ['douyin.com', 'iesdouyin.com', 'douyinvod.com', 'bytecdn.com', 'ibytedtos.com', 'ixigua.com', 'snssdk.com', 'amemv.com', 'pstatp.com', 'toutiaovod.com', 'volccdn.com', 'bytedance.com', 'zcidclink.com', '365yg.com'];
  const imageDomains = [...videoDomains.filter(domain => domain !== '365yg.com'), 'douyinpic.com', 'douyincdn.com', 'byteimg.com'];
  const onDomain = (host, domains) => domains.some(domain => host === domain || host.endsWith('.' + domain));
  const ignored = new Set(['commonlabels', 'staticlabel', 'music', 'audio', 'originalaudio', 'originalsound', 'audiotrack', 'author', 'cover', 'origincover', 'dynamiccover', 'avatar', 'avatarthumb', 'avatarmedium', 'avatarlarge', 'user', 'comments', 'commentlist']);
  const addresses = new Set(['playaddr', 'playaddrh264', 'playaddrbytevc1', 'downloadaddr', 'playurl', 'downloadurl']);
  const recommendationKey = key => /recommend|related|suggest/.test(normalize(key));
  const found = [], videoSeen = new Set(), albums = [];
  let hasBlob = false, workTitle = '', walkedNodes = 0;

  function safeURL(raw, kind, xhs = false) {
    if (typeof raw !== 'string' || raw !== raw.trim() || raw.length > 16384) return null;
    try {
      const url = new URL(raw);
      if (url.protocol !== 'https:' || url.username || url.password || (url.port && url.port !== '443')) return null;
      if (xhs ? !url.hostname.endsWith('.xhscdn.com') : !onDomain(url.hostname.toLowerCase(), kind === 'image' ? imageDomains : videoDomains)) return null;
      if (/\.(?:m3u8|mpd|m4s|ts|mp3|m4a|aac|wav|flac|ogg|opus|html?|json|js|css)$/i.test(url.pathname)) return null;
      if (!xhs && kind === 'image' && /\/aweme-client-static-resource\//i.test(url.pathname)) return null;
      if (kind === 'image' && /\.(?:mp4|mov|webm|m4v|mkv|avi)$/i.test(url.pathname)) return null;
      if (kind === 'video' && /\.(?:jpe?g|png|gif|webp|heic|heif|avif|bmp|svg|ico)$/i.test(url.pathname)) return null;
      for (const [key, value] of url.searchParams) {
        if (!['mimetype', 'mime', 'contenttype', 'format', 'imagefmt'].includes(normalize(key))) continue;
        const typed = value.toLowerCase();
        if (/^audio|mpegurl|dash\+xml/.test(typed)) return null;
        if (kind === 'video' && /^(?:image|jpg$|jpeg$|png$|gif$|webp$|heic$|heif$|avif$)/.test(typed)) return null;
        if (kind === 'image' && /^(?:video|mp4$|mov$|m4v$|webm$)/.test(typed)) return null;
      }
      return raw; // Preserve source watermark transformations and signed query strings verbatim.
    } catch (_) { return null; }
  }
  // Only the current mobile note owns media. Never walk the recommendation feed.
  if (['xhslink.com', 'www.xiaohongshu.com', 'xiaohongshu.com'].includes(pageURL.hostname)) {
    const result = {page: location.href, title: document.title, candidates: [], hasBlob: false,
      hasStructuredAlbum: false, hasStructuredImages: false, workResponsePending: false, hasCapturedWorkResponse: false};
    const id = pageURL.pathname.match(/^\/(?:discovery\/item|explore)\/([a-f0-9]{24})\/?$/)?.[1];
    const note = window.__INITIAL_STATE__?.noteData?.data?.noteData;
    if (!id || note?.noteId !== id) return {...result, diagnostic: '未读取到对应的小红书笔记，请重新复制公开分享链接'};
    result.title = note.title || document.title;
    function cdn(raw, kind) {
      if (typeof raw !== 'string') return null;
      const secure = raw.replace(/^http:\/\//i, 'https://');
      return safeURL(secure, kind, true);
    }
    function clips(stream) {
      const urls = new Set();
      for (const codec of ['h265', 'h264']) {
        const list = stream?.[codec];
        if (!Array.isArray(list)) continue;
        for (const track of list.slice(0, 12).sort((a,b) => b?.width - a?.width)) {
          const mirrors = Array.isArray(track?.backupUrls) ? track.backupUrls.slice(0, 3) : [];
          for (const raw of [track?.masterUrl, ...mirrors]) {
            const url = cdn(raw, 'video');
            if (url) urls.add(url);
          }
        }
      }
      return [...urls].slice(0, MAX_ALTERNATIVES + 1);
    }
    // A video-labelled note may also contain a full live album and a rendered slideshow.
    // A normal video cover alone must never replace its playable stream.
    const images = Array.isArray(note.imageList) ? note.imageList : [];
    const videoNote = note.type === 'video';
    if (note.type === 'normal' || (videoNote && images.length > 1)) {
      result.hasStructuredImages = result.hasStructuredAlbum = true;
      for (const [index, image] of images.slice(0, MAX_IMAGES).entries()) {
        const detail = Array.isArray(image?.infoList) && image.infoList.find(x => x?.imageScene === 'H5_DTL');
        const detailURL = cdn(detail?.url, 'image') || cdn(image?.url, 'image');
        // H5 detail images can have a logo baked into the centre. Only use
        // original keys that match this exact note image, never arbitrary paths.
        const key = image?.traceId || image?.fileId;
        const original = detailURL && typeof key === 'string' &&
          /^(?:[a-zA-Z0-9_-]{1,64}\/){0,3}[a-zA-Z0-9_-]{16,128}$/.test(key) &&
          new URL(detailURL).pathname.split('!')[0].endsWith('/' + key);
        const url = original ? 'https://sns-img-qc.xhscdn.com/' + key : detailURL;
        const alternativeURLs = original ? ['https://sns-img-qn.xhscdn.com/' + key] : [];
        if (!url) continue;
        const pairedVideoURLs = image.livePhoto === true ? clips(image.stream) : [];
        if (image.livePhoto && !pairedVideoURLs.length) result.diagnostic = '部分实况仅提供静态图片';
        result.candidates.push({kind:'image', url, alternativeURLs, imageIndex:index+1, pairedVideoURLs, source:'小红书图片'});
      }
      if (result.candidates.length !== images.length) result.diagnostic = '笔记中部分图片不可用或超过数量上限';
    }
    if (videoNote && !result.candidates.some(item => item.pairedVideoURLs.length > 0)) {
      result.hasStructuredImages = result.hasStructuredAlbum = false;
      result.candidates = [];
      delete result.diagnostic;
      const [url, ...alternativeURLs] = clips(note.video?.media?.stream);
      if (url) result.candidates.push({kind:'video', url, alternativeURLs, source:'小红书视频'});
      if (images.length > 1 && images.some(item => item?.livePhoto === true)) {
        result.diagnostic = '未取得逐张实况片段，仅提供合集视频';
      }
    }
    if (!result.candidates.length) result.diagnostic = '小红书未提供可保存的媒体，请检查笔记是否公开';
    return result;
  }


  function addVideo(raw, source) {
    if (typeof raw !== 'string') return;
    if (raw.startsWith('blob:')) { hasBlob = true; return; }
    const url = safeURL(raw, 'video');
    if (!url || videoSeen.has(url) || found.length >= MAX_VIDEOS) return;
    videoSeen.add(url);
    found.push({url, source, kind: 'video'});
  }
  function attribute(element, name) {
    return element && typeof element.getAttribute === 'function' ? element.getAttribute(name) : null;
  }
  function closest(element, selector) {
    return element && typeof element.closest === 'function' ? element.closest(selector) : null;
  }
  function belongsToTarget(element) {
    if (closest(element, '[data-e2e*="recommend"], [class*="recommend"], [data-e2e*="related"], [class*="related"], aside')) return false;
    const work = closest(element, '[data-aweme-id], [data-item-id]');
    const id = attribute(work, 'data-aweme-id') || attribute(work, 'data-item-id');
    return !expectedID || !id || id === expectedID;
  }


  function addressURLs(value, kind, depth = 0, result = []) {
    if (depth > 12 || value == null || result.length >= MAX_ALTERNATIVES + 1) return result;
    if (typeof value === 'string') {
      if (kind === 'video' && value.startsWith('blob:')) hasBlob = true;
      const url = safeURL(value, kind);
      if (url && !result.includes(url)) result.push(url);
    } else if (Array.isArray(value)) {
      for (const item of value.slice(0, 100)) addressURLs(item, kind, depth + 1, result);
    } else if (typeof value === 'object') {
      // Explicit address fields only; never walk into cover, author or video here.
      const order = kind === 'image'
        ? ['displayimage', 'originimage', 'image', 'imageurl', 'watermarkimage', 'downloadimage', 'urllist', 'downloadurllist', 'url', 'src', 'mainurl']
        : ['urllist', 'url', 'src', 'mainurl'];
      const keys = Object.keys(value);
      for (const normalized of order) {
        for (const key of keys) if (normalize(key) === normalized) addressURLs(value[key], kind, depth + 1, result);
      }
    }
    return result;
  }
  const pairedRoots = ['video', 'livephoto', 'motionphoto', 'pairedvideo', 'livephotovideo', 'livephotovideos', 'motionvideo', 'dynamicvideo', 'clipvideo', 'videourl', 'videourllist', 'motionurl'];
  const pairedAddresses = ['playaddr', 'bitrate', 'bitratelist', 'playaddrh264', 'playaddrbytevc1', 'downloadaddr', 'playurl', 'downloadurl', 'urllist', 'downloadurllist', 'url', 'src', 'mainurl'];
  function pairedURLs(image) {
    const urls = [], visited = new WeakSet();
    let remaining = 256;
    function collect(value, depth = 0) {
      if (depth > 10 || value == null || remaining-- <= 0 || urls.length >= 8) return;
      if (typeof value === 'string') {
        const url = safeURL(value, 'video');
        if (url && !urls.includes(url)) urls.push(url);
      } else if (typeof value === 'object' && !visited.has(value)) {
        visited.add(value);
        if (Array.isArray(value)) value.slice(0, 32).forEach(child => collect(child, depth + 1));
        else {
          const keys = Object.keys(value);
          for (const name of [...pairedAddresses, ...pairedRoots]) {
            for (const key of keys) if (normalize(key) === name) collect(value[key], depth + 1);
          }
        }
      }
    }
    if (image && typeof image === 'object' && !Array.isArray(image)) {
      const keys = Object.keys(image);
      for (const name of pairedRoots) for (const key of keys) if (normalize(key) === name) collect(image[key]);
    }
    return urls;
  }
  function imageCandidate(urls, index, source, paired = []) {
    const candidate = {url: urls[0], source, kind: 'image', imageIndex: index};
    if (urls.length > 1) candidate.alternativeURLs = urls.slice(1, MAX_ALTERNATIVES + 1);
    if (paired.length) candidate.pairedVideoURLs = paired.slice(0, 8);
    return candidate;
  }
  function clipTypeOf(item) {
    if (!item || typeof item !== 'object' || Array.isArray(item)) return null;
    const key = Object.keys(item).slice(0, 256).find(key => normalize(key) === 'cliptype');
    const value = key == null ? null : item[key];
    return typeof value === 'number' && Number.isInteger(value) ? value
      : typeof value === 'string' && /^\d+$/.test(value) ? Number(value) : null;
  }
  function videoCandidate(urls, index, source) {
    const candidate = {url: urls[0], source, kind: 'video', albumIndex: index};
    if (urls.length > 1) candidate.alternativeURLs = urls.slice(1, MAX_ALTERNATIVES + 1);
    return candidate;
  }
  function readAlbum(items, score, ownerID, capturedResponse = false) {
    if (!Array.isArray(items)) return;
    const images = [], missing = [], missingLive = [];
    items.slice(0, MAX_IMAGES).forEach((item, index) => {
      const type = clipTypeOf(item), position = index + 1;
      const motion = pairedURLs(item);
      // Public route enum: VideoClip=1, ImageClip=2, LivePhotoClip=3, DefaultClip=4.
      // Default-with-video retains its full real clip; it is not an explicit Live marker.
      if (type === 1 || type === 4) {
        if (motion.length) images.push(videoCandidate(motion, position,
          type === 1 ? '作品视频 · 第 ' + position + ' 项' : '默认轮播项 · 第 ' + position + ' 项，按完整视频保留'));
        else missing.push(position);
        return; // Never substitute this video's poster for the missing clip.
      }
      const urls = addressURLs(item, 'image');
      // Slot identity is position, not URL: an author may intentionally repeat a photo.
      if (urls.length) {
        images.push(imageCandidate(urls, position, '页面图集 · 第 ' + position + ' 张', type == null || type === 3 ? motion : []));
        if (type === 3 && !motion.length) missingLive.push(position);
      }
    });
    if (images.length || missing.length) albums.push({images, missing, missingLive, slotCount: Math.min(items.length, MAX_IMAGES), score, ownerID, capturedResponse});
  }
  function workID(value) {
    for (const key of ['aweme_id', 'awemeId', 'item_id', 'itemId']) {
      if (value[key] != null) return String(value[key]);
    }
    if ((value.video || value.images || value.image_post_info || value.imagePostInfo) && /^\d{10,}$/.test(String(value.id ?? ''))) return String(value.id);
    return null;
  }
  const visited = new WeakSet();
  function walk(value, context = {}, depth = 0) {
    if (depth > 35 || !value || typeof value !== 'object' || visited.has(value) || ++walkedNodes > 12000) return;
    visited.add(value);
    if (Array.isArray(value)) {
      value.slice(0, 300).forEach(item => walk(item, context, depth + 1));
      return;
    }
    const ownID = workID(value);
    if (expectedID && ownID && ownID !== expectedID) return;
    const ownerID = ownID || context.ownerID;
    const typedWork = !!ownID || value.aweme_type === 2 || value.aweme_type === 68 || value.awemeType === 2 || value.awemeType === 68;
    const workContext = context.workContext || typedWork;
    if ((typedWork || value.video || value.image_post_info || value.imagePostInfo) && (ownerID === expectedID || !workTitle)) {
      const title = value.desc || value.title;
      if (typeof title === 'string' && title.trim()) workTitle = title.slice(0, 200);
    }
    const addressOrder = ['playaddr', 'playaddrh264', 'playaddrbytevc1', 'playurl', 'downloadaddr', 'downloadurl'];
    const rank = key => { const index = addressOrder.indexOf(normalize(key)); return index < 0 ? addressOrder.length : index; };
    for (const key of Object.keys(value).sort((a, b) => rank(a) - rank(b))) {
      const normalized = normalize(key);
      if (ignored.has(normalized) || recommendationKey(key)) continue;
      const child = value[key];
      if (addresses.has(normalized)) {
        for (const url of addressURLs(child, 'video')) addVideo(url, normalized.includes('download') ? '页面下载地址' : '页面播放地址');
      } else if (normalized === 'imagepostinfo' || normalized === 'imagepost') {
        walk(child, {ownerID, workContext: true, albumContext: true, capturedResponse: context.capturedResponse}, depth + 1);
      } else if (normalized === 'images' || normalized === 'imagelist') {
        if (!context.insideVideo && (workContext || context.albumContext || (photoPage && depth === 0))) {
          readAlbum(child, (ownerID && ownerID === expectedID ? 100 : 0) + (context.albumContext ? 20 : 0) + (workContext ? 10 : 0), ownerID, context.capturedResponse);
        }
      } else {
        walk(child, {ownerID, workContext, insideVideo: context.insideVideo || normalized === 'video', capturedResponse: context.capturedResponse}, depth + 1);
      }
    }
  }
  // This array contains only minimized current-work records from MediaCapture.js.
  // Captured page responses are preferred, but still go through normal work-ID and URL checks.
  const captured = Array.isArray(window.__douCunMediaResponseData) ? window.__douCunMediaResponseData.slice(0, 2) : [];
  for (const value of captured) {
    if (expectedID && value && String(workID(value)) === expectedID) walk(value, {capturedResponse: true});
  }
  [window._ROUTER_DATA, window.__INITIAL_STATE__, window._SSR_DATA].forEach(value => walk(value));
  const render = document.getElementById('RENDER_DATA');
  if (render) {
    const raw = render.textContent || '';
    // Try plain JSON first so literal '%' tokens in signed URLs survive.
    try { walk(JSON.parse(raw)); }
    catch (_) { try { walk(JSON.parse(decodeURIComponent(raw))); } catch (_) { /* Changed data format. */ } }
  }

  // Streamed note data is not necessarily present in the mobile router snapshot.
  if (expectedID && Array.isArray(window.__pace_f)) {
    let stream = '', budget = 20000;
    const visit = (value, depth = 0) => {
      if (!value || typeof value !== 'object' || depth > 36 || --budget < 0) return;
      const owner = workID(value);
      if (owner) {
        if (owner === expectedID && Array.isArray(value.images)) readAlbum(value.images, 110, owner);
        return;
      }
      for (const key of Object.keys(value).slice(0, 500)) {
        if (!ignored.has(normalize(key)) && !recommendationKey(key)) visit(value[key], depth + 1);
      }
    };
    for (const packet of window.__pace_f.slice(0, 1024)) {
      if (!Array.isArray(packet) || packet[0] !== 1 || typeof packet[1] !== 'string') continue;
      if (stream.length + packet[1].length > 6000000) break;
      stream += packet[1];
    }
    for (const row of stream.split('\n')) {
      if (!row.includes(expectedID) || !/^[0-9a-f]+:/i.test(row)) continue;
      try { visit(JSON.parse(row.slice(row.indexOf(':') + 1))); } catch (_) { /* incomplete row */ }
    }
  }

  // Prefer structured playback over the share player DOM.
  document.querySelectorAll('video').forEach(video => {
    if (!belongsToTarget(video)) return;
    addVideo(video.currentSrc, '正在播放的视频');
    addVideo(video.src, '网页视频元素');
    video.querySelectorAll('source').forEach(source => addVideo(source.src, '网页视频源'));
  });

  let photos = [], missingVideoSlots = [], missingLiveSlots = [];
  if (albums.length) {
    // Prefer the complete main album; equal-size response records keep the explicit clip type.
    albums.sort((a, b) => b.score - a.score || b.slotCount - a.slotCount || Number(b.capturedResponse) - Number(a.capturedResponse) || b.images.length - a.images.length);
    const selected = albums[0];
    photos = selected.images;
    missingVideoSlots = [...selected.missing];
    missingLiveSlots = [...selected.missingLive];
    if (expectedID && selected.ownerID === expectedID) {
      // Hydration may repeat a work with only some motion fields populated.
      // Merge by original slot AND kind, never attach an unrelated album video to a still.
      photos = photos.map(photo => {
        const position = photo.albumIndex ?? photo.imageIndex;
        const pairs = [...(photo.pairedVideoURLs || [])];
        const mirrors = [photo.url, ...(photo.alternativeURLs || [])];
        for (const album of albums.slice(1)) {
          if (album.ownerID !== expectedID) continue;
          const slot = album.images.find(item => item.kind === photo.kind && (item.albumIndex ?? item.imageIndex) === position);
          if (!slot) continue;
          if (photo.kind === 'video') for (const url of [slot.url, ...(slot.alternativeURLs || [])]) if (!mirrors.includes(url)) mirrors.push(url);
          for (const url of slot.pairedVideoURLs || []) if (!pairs.includes(url) && pairs.length < 8) pairs.push(url);
        }
        return photo.kind === 'video' ? videoCandidate(mirrors, position, photo.source)
          : imageCandidate(mirrors, position, photo.source, pairs);
      });
      for (const position of missingVideoSlots) {
        const recovered = albums.slice(1).filter(album => album.ownerID === expectedID)
          .flatMap(album => album.images).find(item => item.kind === 'video' && item.albumIndex === position);
        if (recovered && !photos.some(item => item.kind === 'video' && item.albumIndex === position)) photos.push(recovered);
      }
      photos.sort((a, b) => (a.albumIndex ?? a.imageIndex) - (b.albumIndex ?? b.imageIndex));
      missingVideoSlots = missingVideoSlots.filter(position => !photos.some(item => item.kind === 'video' && item.albumIndex === position));
    }
  } else {
    const explicitSelectors = [
      '[data-e2e="note-images"] img', '[data-e2e="image-gallery"] img', '[data-e2e="photo-gallery"] img',
      '[data-e2e="slides"] img', '[data-e2e="slides-item"] img', '[data-e2e="image-item"] img',
      'img[data-e2e="note-image"]', 'img[data-e2e="photo-image"]', 'img[data-photo-index]',
      '.gallery-container img.gallery-container__carousel__image'
    ];
    if (photoPage) explicitSelectors.push('.photo-gallery img', '.image-gallery img', '.swiper-slide img');
    const slots = new Map(), unindexedURLs = new Set();
    let nextIndex = 1;
    document.querySelectorAll(explicitSelectors.join(', ')).forEach(image => {
      if (slots.size >= MAX_IMAGES || !belongsToTarget(image)) return;
      if (closest(image, '[class*="avatar"], [data-e2e*="avatar"], [class*="cover"], [data-e2e*="cover"]')) return;
      const urls = [];
      for (const raw of [image.currentSrc, image.src, attribute(image, 'data-src'), attribute(image, 'data-original')]) {
        const url = safeURL(raw, 'image');
        if (url && !urls.includes(url)) urls.push(url);
      }
      if (!urls.length) return;
      const slide = closest(image, '[data-swiper-slide-index], [data-photo-index], [data-image-index], [aria-posinset]') || image;
      const isWorkCarousel = String(attribute(image, 'class') || '').split(/\s+/).includes('gallery-container__carousel__image');
      const carouselIndex = isWorkCarousel ? String(attribute(image, 'alt') || '').match(/图片_(\d+)$/)?.[1] : null;
      const zeroBased = attribute(slide, 'data-swiper-slide-index') ?? attribute(slide, 'data-photo-index') ?? attribute(slide, 'data-image-index') ?? carouselIndex;
      const oneBased = attribute(slide, 'aria-posinset');
      const index = zeroBased != null && /^\d+$/.test(zeroBased) ? Number(zeroBased) + 1
        : oneBased != null && /^[1-9]\d*$/.test(oneBased) ? Number(oneBased) : null;
      if (index != null && (!Number.isSafeInteger(index) || index > MAX_IMAGES)) return;
      if (index == null && urls.some(url => unindexedURLs.has(url))) return;
      if (index == null) urls.forEach(url => unindexedURLs.add(url));
      while (slots.has(nextIndex)) nextIndex++;
      const slot = index ?? nextIndex++;
      if (slots.has(slot)) {
        const prior = slots.get(slot);
        const merged = [...new Set([prior.url, ...(prior.alternativeURLs || []), ...urls])];
        slots.set(slot, imageCandidate(merged, slot, prior.source));
      } else slots.set(slot, imageCandidate(urls, slot, '网页图集 · 第 ' + slot + ' 张'));
    });
    photos = [...slots.values()].sort((a, b) => a.imageIndex - b.imageIndex);
  }
  // Reserve the result budget for album slots; mirror video URLs must not displace photos.
  const unindexedVideos = photos.some(item => item.kind === 'video' && item.albumIndex != null) || missingVideoSlots.length ? [] : found;
  const candidates = [...unindexedVideos.slice(0, Math.max(0, MAX_TOTAL - photos.length)), ...photos].slice(0, MAX_TOTAL);
  // Only visible body text can establish a visible failure, never script/JSON content.
  const visible = typeof document.body?.innerText === 'string' ? document.body.innerText.slice(0, 200000) : '';
  const visibleMessages = ['抱歉出错了', '请尝试在抖音内观看', '请尝试在抖音中打开', '该作品已删除', '作品已删除', '作品不存在', '视频已删除', '暂时无法观看', '暂无权限观看', '请完成安全验证', '请完成验证码'];
  const observed = visibleMessages.filter(message => visible.includes(message));
  let diagnostic;
  missingLiveSlots = missingLiveSlots.filter(position => !photos.some(item => item.kind === 'image' && item.imageIndex === position && item.pairedVideoURLs?.length));
  const partialMessages = missingVideoSlots.map(position => '第' + position + '项视频未取得，未把封面当成视频保存。')
    .concat(missingLiveSlots.map(position => '第' + position + '项实况动态未取得，本次仅有静态图。'));
  if (partialMessages.length) diagnostic = partialMessages.join(' ');
  else if (!candidates.length && observed.length) diagnostic = '页面当前显示：“' + observed.join('”；“') + '”。未检测到媒体地址；仅凭此提示无法判断具体原因。';
  else if (!candidates.length && hasBlob) diagnostic = '检测到 blob 视频播放，但没有独立视频或图集地址；此版本不支持该视频分片。';
  else if (!candidates.length) diagnostic = '未检测到可保存的视频或图集地址。请先打开目标作品并播放视频或查看图片，再手动检测。';
  let workResponsePending = false, hasCapturedWorkResponse = false;
  try {
    const state = window.__douCunMediaCaptureStatus;
    if (expectedID && state && String(state.workID) === expectedID) {
      workResponsePending = Number.isFinite(state.pending) && state.pending > 0;
      hasCapturedWorkResponse = Number.isFinite(state.completed) && state.completed > 0;
    }
  } catch (_) { /* A page-defined getter must not break detection. */ }
  const result = {candidates, title: workTitle || document.title, page: location.href, hasBlob,
    hasStructuredImages: photos.some(item => item.kind === 'image') && albums.length > 0,
    hasStructuredAlbum: albums.length > 0,
    workResponsePending, hasCapturedWorkResponse};
  if (diagnostic) result.diagnostic = diagnostic;
  return result;
})()
