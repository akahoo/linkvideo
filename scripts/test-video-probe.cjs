const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const probe = fs.readFileSync(path.join(__dirname, '../DouCun/Resources/VideoProbe.js'), 'utf8');
const target = '7702803125757920498';
const other = '7702803125757920499';
const media = 'https://v3.douyinvod.com/current.mp4';
const photo = 'https://p3-sign.douyinpic.com/tos-cn-i-0813/one~tplv-watermark.image?token=a%2Fb&x=1';
const mirror = 'https://p9-sign.douyinpic.com/tos-cn-i-0813/one~tplv-watermark.image?token=c%2Fd&x=2';
const photo2 = 'https://p3-sign.douyinpic.com/tos-cn-i-0813/two.jpg';
const page = 'https://www.douyin.com/video/' + target;
const notePage = 'https://www.iesdouyin.com/share/note/' + target + '/';
const photos = result => result.candidates.filter(candidate => candidate.kind === 'image');
const plain = value => JSON.parse(JSON.stringify(value));

function element(spec) {
  const attrs = spec.attrs || {};
  const node = {
    ...spec,
    getAttribute: name => attrs[name] ?? null,
    querySelectorAll: selector => selector === 'source' ? (spec.sources || []).map(element) : [],
    closest: selector => {
      if (selector.includes('recommend') || selector.includes('related')) return spec.recommended ? node : null;
      if (selector.includes('avatar') || selector.includes('cover')) return spec.coverOrAvatar ? node : null;
      if (selector.includes('data-aweme-id')) {
        return spec.owner ? {getAttribute: name => name === 'data-aweme-id' ? spec.owner : null} : null;
      }
      if (selector.includes('data-swiper-slide-index')) {
        return ['data-swiper-slide-index', 'data-photo-index', 'data-image-index', 'aria-posinset'].some(name => attrs[name] != null) ? node : null;
      }
      return null;
    }
  };
  return node;
}
function run({pace, videos = [], data, initial, ssr, captured, captureStatus, render, href = page, galleryImages = [], ordinaryImages = [], bodyText = '', scriptText = '', title = 'Test work'} = {}) {
  const url = new URL(href);
  return vm.runInNewContext(probe, {
    URL, Set, WeakSet, Map,
    location: {pathname: url.pathname, href},
    window: {__pace_f: pace, _ROUTER_DATA: data, __INITIAL_STATE__: initial, _SSR_DATA: ssr, __douCunMediaResponseData: captured, __douCunMediaCaptureStatus: captureStatus},
    document: {
      title,
      body: {innerText: bodyText, textContent: bodyText + scriptText},
      querySelectorAll: selector => {
        if (selector === 'video') return videos.map(element);
        assert.notEqual(selector, 'img', 'Must not harvest all page images');
        assert.ok(!selector.includes('og:image'), 'OpenGraph poster is not an album');
        if (selector === 'img') return ordinaryImages.map(element);
        return galleryImages.filter(image => image.container !== 'slider' || selector.includes('.swiper-slide img')).map(element);
      },
      getElementById: id => id === 'RENDER_DATA' && render != null ? {textContent: render} : null
    }
  }, {timeout: 1000});
}
let passed = 0;
function test(name, body) { body(); passed++; console.log(`PASS ${name}`); }

test('Douyin static label images cannot turn a video into a gallery', () => {
  const icon = 'https://p3-sign.douyinpic.com/obj/aweme-client-static-resource/selected_dark_icon.png';
  const data = {aweme_id:target, video:{play_addr:{url_list:[media]}},
    common_labels:[{static_label:{containers:[{elements:[{multi_images:{images:[{image:{url_list:[icon,photo]}}]}}]}]}}]};
  for (const record of [data, {...data,images:[{url_list:[icon]}]}]) {
    const r = run({data:record});
    assert.equal(r.hasStructuredAlbum,false);
    assert.deepEqual(plain(r.candidates.map(c=>c.url)),[media]);
  }
  assert.equal(photos(run({data:{...data,images:[{url_list:[photo2]}]}}))[0].url,photo2);
});

test('structured playback precedes a download variant and a watermarked DOM player', () => {
  const marked = 'https://aweme.snssdk.com/aweme/v1/playwm/?video_id=current&ratio=720p&token=a%2Fb';
  const playback = 'https://v3.douyinvod.com/play.mp4?token=c%2Fd';
  const result = run({videos: [{currentSrc: marked}], data: {aweme_id: target,
    video: {download_addr: {url_list: [marked]}, play_addr: {url_list: [playback]}}}});
  assert.equal(result.candidates[0].url, playback);
  assert.ok(result.candidates.some(candidate => candidate.url === marked));
});

test('reads active video, explicitly types video and deduplicates', () => {
  const result = run({videos: [{currentSrc: media, src: media}]});
  assert.equal(result.candidates.length, 1);
  assert.equal(result.candidates[0].url, media);
  assert.equal(result.candidates[0].kind, 'video');
  assert.equal(result.page, page);
});
test('reads video source children', () => {
  assert.equal(run({videos: [{sources: [{src: media}]}]}).candidates[0].url, media);
});
test('reports blob without fabricating direct link', () => {
  const result = run({videos: [{currentSrc: 'blob:https://www.douyin.com/id'}]});
  assert.equal(result.hasBlob, true);
  assert.equal(result.candidates.length, 0);
  assert.match(result.diagnostic, /blob/);
});
test('tracks blob video addresses found in known page JSON', () => {
  const result = run({data: {video: {playAddr: 'blob:https://www.douyin.com/id'}}});
  assert.equal(result.hasBlob, true);
  assert.equal(result.candidates.length, 0);
  assert.match(result.diagnostic, /blob/);
});
test('ignores music, avatars and cover URLs', () => {
  const result = run({data: {video: {play_addr: {url_list: [media]}, cover: {url_list: [photo]}}, music: {play_url: {url_list: ['https://v3.douyinvod.com/music.mp4']}}, author: {images: [{url_list: [photo]}]}}});
  assert.equal(result.candidates.length, 1);
  assert.equal(result.candidates[0].url, media);
});
test('filters other recommended works by work ID', () => {
  const result = run({data: {items: [
    {aweme_id: target, video: {playAddr: media}},
    {aweme_id: other, video: {playAddr: 'https://v3.douyinvod.com/other.mp4'}}
  ]}});
  assert.equal(result.candidates.length, 1);
});
test('reads percent encoded render data', () => {
  const render = encodeURIComponent(JSON.stringify({video: {playAddr: media}}));
  assert.equal(run({render}).candidates[0].url, media);
});
test('reads plain render JSON preserving literal encoded tokens', () => {
  const render = JSON.stringify({aweme_id: target, images: [{url_list: [photo]}]});
  assert.equal(photos(run({render}))[0].url, photo);
});
test('rejects malformed render data', () => {
  assert.equal(run({render: '%7BbadJSON'}).candidates.length, 0);
});
test('handles cyclic page state without hanging', () => {
  const data = {video: {playAddr: media}};
  data.self = data;
  assert.equal(run({data}).candidates.length, 1);
});
test('ignores non HTTPS addresses', () => {
  const result = run({videos: [{src: 'http://v3.douyinvod.com/a.mp4'}, {src: 'file:///tmp/a.mp4'}]});
  assert.equal(result.candidates.length, 0);
});
test('caps video candidate count at thirty', () => {
  const videos = Array.from({length: 100}, (_, i) => ({src: `https://v3.douyinvod.com/${i}.mp4`}));
  assert.equal(run({videos}).candidates.length, 30);
});
test('returns one image per album slot and puts mirrors in alternatives', () => {
  const result = run({data: {aweme_id: target, desc: '本人图集', images: [
    {url_list: [photo, mirror, photo]}, {url_list: [photo2]}
  ]}});
  assert.deepEqual(plain(photos(result).map(p => [p.url, p.imageIndex, p.alternativeURLs])), [[photo, 1, [mirror]], [photo2, 2, null]]);
  assert.equal(result.title, '本人图集');
});
test('does not collapse same photo intentionally repeated in different slots', () => {
  const result = run({data: {aweme_id: target, images: [{url_list: [photo]}, {url_list: [photo]}]}});
  assert.deepEqual(plain(photos(result).map(p => p.imageIndex)), [1, 2]);
});
test('preserves album positions when an invalid slot is skipped', () => {
  const result = run({data: {aweme_id: target, images: [{url_list: [photo]}, {url_list: ['http://bad.local/x.jpg']}, {url_list: [photo2]}]}});
  assert.deepEqual(plain(photos(result).map(p => p.imageIndex)), [1, 3]);
});
test('supports typed image_post_info and camelCase imagePostInfo', () => {
  for (const key of ['image_post_info', 'imagePostInfo']) {
    const result = run({data: {[key]: {images: [{display_image: {url_list: [photo, mirror]}, origin_image: {url_list: [photo2]}}]}}});
    assert.equal(photos(result).length, 1);
    assert.equal(photos(result)[0].url, photo);
    assert.deepEqual(plain(photos(result)[0].alternativeURLs), [mirror, photo2]);
  }
});
test('reads initial and SSR state stores', () => {
  assert.equal(photos(run({initial: {awemeId: target, images: [{urlList: [photo]}]}})).length, 1);
  assert.equal(photos(run({ssr: {item_id: target, image_post_info: {image_list: [{url: photo}]}}})).length, 1);
});
test('chooses one full main-work album across repeated state stores', () => {
  const data = {aweme_id: target, images: [{url_list: [photo]}]};
  const initial = {aweme_id: target, images: [{url_list: [photo]}, {url_list: [photo2]}]};
  assert.equal(photos(run({data, initial})).length, 2);
});
test('recognizes note, share slides and modal_id target IDs', () => {
  for (const href of [notePage, `https://www.iesdouyin.com/share/slides/${target}/`, `https://www.douyin.com/?modal_id=${target}`]) {
    const result = run({href, data: {items: [{aweme_id: other, images: [{url_list: [photo2]}]}, {aweme_id: target, images: [{url_list: [photo]}]}]}});
    assert.deepEqual(plain(photos(result).map(p => p.url)), [photo]);
  }
});
test('ignores recommendation keys even when recommended work lacks an ID', () => {
  const result = run({href: notePage, data: {recommendations: {images: [{url_list: [photo2]}]}, related_items: {images: [{url_list: [photo2]}]}, images: [{url_list: [photo]}]}});
  assert.deepEqual(plain(photos(result).map(p => p.url)), [photo]);
});
test('does not mistake video cover image arrays for a gallery', () => {
  const result = run({href: notePage, data: {video: {images: [{url_list: [photo]}], play_addr: {url_list: [media]}}}});
  assert.equal(photos(result).length, 0);
  assert.equal(result.candidates.length, 1);
});
test('does not accept unrelated generic images on video or photo pages', () => {
  for (const href of [page, notePage]) {
    assert.equal(photos(run({href, data: {navigation: {images: [{url_list: [photo]}]}}})).length, 0);
  }
});
test('validates domains, credentials, ports and known unsupported formats', () => {
  const invalid = ['https://douyinpic.com.evil.com/a.jpg', 'https://evil.com/a.jpg', 'https://127.0.0.1/a.jpg', 'https://u:p@p3.douyinpic.com/a.jpg', 'https://p3.douyinpic.com:8080/a.jpg', 'https://p3.douyinpic.com/a.mp4'];
  const result = run({href: notePage, data: {images: invalid.map(url => ({url_list: [url]}))}, videos: [{src: 'https://v3.douyinvod.com/live.m3u8'}, {src: 'https://evil.com/evil.mp4'}]});
  assert.equal(result.candidates.length, 0);
});
test('actual note schema keeps full main album instead of short bitrate variants', () => {
  const images = Array.from({length: 18}, (_, index) => ({uri: 'photo-' + index, url_list: [`https://p3.douyinpic.com/${index}.jpg`], download_url_list: [`https://p9.douyinpic.com/${index}~watermark.jpg`]}));
  const result = run({href: notePage, data: {loaderData: {'note_(id)/page': {videoInfoRes: {item_list: [{aweme_id: target, desc: '韩潮来袭', images, img_bitrate: [{name: 'small', images: images.slice(0, 5)}, {name: 'large', images: images.slice(0, 5)}]}]}}}}});
  assert.equal(photos(result).length, 18);
  assert.equal(photos(result)[17].imageIndex, 18);
  assert.deepEqual(plain(photos(result)[0].alternativeURLs), ['https://p9.douyinpic.com/0~watermark.jpg']);
});
test('exact real carousel class carries original photo index without collecting other images', () => {
  const result = run({href: notePage, galleryImages: [
    {src: photo2, attrs: {class: 'gallery-container__carousel__image', alt: '韩潮来袭图片_4'}},
    {src: photo, attrs: {class: 'gallery-container__carousel__image', alt: '韩潮来袭图片_0'}},
    {src: mirror, attrs: {class: 'gallery-container__carousel__image', alt: '韩潮来袭图片_0'}}
  ], ordinaryImages: Array.from({length: 82}, () => ({src: photo2}))});
  assert.deepEqual(plain(photos(result).map(p => [p.url, p.imageIndex])), [[photo, 1], [photo2, 5]]);
  assert.deepEqual(plain(photos(result)[0].alternativeURLs), [mirror]);
});
test('preserves watermarked paths and signed query strings exactly', () => {
  const result = run({href: notePage, data: {images: [{url_list: [photo, mirror]}]}});
  assert.equal(photos(result)[0].url, photo);
  assert.equal(photos(result)[0].alternativeURLs[0], mirror);
});
test('DOM explicit gallery fallback keeps photo order and alternatives', () => {
  const result = run({galleryImages: [{currentSrc: photo, src: mirror}, {src: photo2}]});
  assert.deepEqual(plain(photos(result).map(p => [p.url, p.imageIndex])), [[photo, 1], [photo2, 2]]);
  assert.deepEqual(plain(photos(result)[0].alternativeURLs), [mirror]);
});
test('DOM carousel clones collapse by original zero-based index and sort', () => {
  const result = run({href: notePage, galleryImages: [
    {src: photo2, container: 'slider', attrs: {'data-swiper-slide-index': '1'}},
    {src: photo, container: 'slider', attrs: {'data-swiper-slide-index': '0'}},
    {src: mirror, container: 'slider', attrs: {'data-swiper-slide-index': '0'}}
  ]});
  assert.deepEqual(plain(photos(result).map(p => [p.url, p.imageIndex])), [[photo, 1], [photo2, 2]]);
  assert.deepEqual(plain(photos(result)[0].alternativeURLs), [mirror]);
});
test('DOM repeated unindexed nodes are deduplicated without collapsing typed slots', () => {
  assert.equal(photos(run({galleryImages: [{src: photo}, {src: photo}, {src: photo2}]})).length, 2);
});
test('DOM respects one-based aria-posinset', () => {
  const result = run({galleryImages: [{src: photo, attrs: {'aria-posinset': '3'}}]});
  assert.equal(photos(result)[0].imageIndex, 3);
});
test('DOM generic slider is allowed only on photo pages', () => {
  assert.equal(photos(run({galleryImages: [{src: photo, container: 'slider'}]})).length, 0);
  assert.equal(photos(run({href: notePage, galleryImages: [{src: photo, container: 'slider'}]})).length, 1);
});
test('DOM excludes recommendations, wrong work ID, covers and avatars', () => {
  const galleryImages = [{src: photo2, recommended: true}, {src: photo2, owner: other}, {src: photo2, coverOrAvatar: true}, {src: photo, owner: target}];
  assert.deepEqual(plain(photos(run({galleryImages})).map(p => p.url)), [photo]);
  assert.equal(run({videos: [{src: media, owner: other}, {src: media, recommended: true}]}).candidates.length, 0);
});
test('never harvests ordinary logos or og:image-style posters', () => {
  assert.equal(photos(run({href: notePage, ordinaryImages: [{src: photo}, {src: photo2}], bodyText: '抱歉出错了'})).length, 0);
});
test('JSON album takes priority over DOM duplicate representation', () => {
  const result = run({data: {aweme_id: target, images: [{url_list: [photo]}]}, galleryImages: [{src: photo}, {src: photo2}]});
  assert.equal(photos(result).length, 1);
});
test('visible platform error includes actual text without inventing cause', () => {
  const result = run({bodyText: '抱歉出错了\n请尝试在抖音内观看\n打开抖音'});
  assert.match(result.diagnostic, /抱歉出错了/);
  assert.match(result.diagnostic, /请尝试在抖音内观看/);
  assert.match(result.diagnostic, /无法判断具体原因/);
  assert.equal(result.candidates.length, 0);
});
test('hidden script and JSON error strings are not diagnosed as visible failures', () => {
  const result = run({data: {errorStrings: ['抱歉出错了', '作品已删除']}, scriptText: '抱歉出错了', bodyText: '正常作品页面'});
  assert.doesNotMatch(result.diagnostic, /抱歉出错了|作品已删除|页面当前显示/);
});
test('available photos are not treated as a blob video failure', () => {
  const result = run({href: notePage, videos: [{src: 'blob:https://www.douyin.com/id'}], data: {images: [{url_list: [photo]}]}});
  assert.equal(result.hasBlob, true);
  assert.equal(photos(result).length, 1);
  assert.equal(result.diagnostic, undefined);
});
test('bounds image candidates and mirror alternatives', () => {
  const mirrors = Array.from({length: 50}, (_, i) => `https://p${i}.douyinpic.com/one.jpg`);
  const result = run({href: notePage, data: {images: Array.from({length: 100}, () => ({url_list: mirrors}))}});
  assert.equal(photos(result).length, 50);
  assert.equal(photos(result)[0].alternativeURLs.length, 10);
});
test('caps combined result size', () => {
  const result = run({href: notePage, videos: Array.from({length: 40}, (_, i) => ({src: `https://v3.douyinvod.com/${i}.mp4`})), data: {images: Array.from({length: 50}, () => ({url_list: [photo]}))}});
  assert.equal(result.candidates.length, 60);
  assert.equal(photos(result).length, 50, 'Video alternatives must not displace album slots');
});
test('streamed note rows restore motion without accepting another work', () => {
  const row = '2:' + JSON.stringify([{awemeId: other, images: [{urlList:[photo2], video:{playAddr:[media]}}]},
    {awemeId: target, images:[{urlList:[{src:photo}],video:{playAddr:[{src:media}]}}]}]) + '\n';
  const result = run({href:notePage, pace:[[1,row.slice(0,29)], [1,row.slice(29)]]});
  assert.deepEqual(plain(photos(result).map(p => [p.url,p.pairedVideoURLs])), [[photo,[media]]]);
});
test('per-slot bitrate play address does not pair an explicit still', () => {
  const video = {bit_rate:[{play_addr:{url_list:[media]}}]};
  const result = run({data:{aweme_id:target, images:[{url_list:[photo],video},{url_list:[photo2],video,clip_type:2}]}});
  assert.deepEqual(plain(photos(result).map(p => p.pairedVideoURLs || [])), [[media],[]]);
});
test('per-image nested video play_addr and download_addr become paired mirrors', () => {
  const paired = 'https://v5-se.zjyd.zcidclink.com/hash/clip.mov?watermark=1&token=a%2Fb';
  const result = run({href: notePage, data: {aweme_id: target, images: [
    {url_list: [photo], video: {play_addr: {url_list: [media, paired, media]}, download_addr: {url_list: [paired]}}},
    {url_list: [photo2]}
  ]}});
  assert.deepEqual(plain(photos(result)[0].pairedVideoURLs), [media, paired]);
  assert.equal(photos(result)[1].pairedVideoURLs, undefined);
  assert.equal(photos(result)[0].pairedVideoURLs[1], paired);
});
test('supports Live Photo wrapper and camelCase motion paths', () => {
  for (const key of ['live_photo', 'livePhoto', 'motion_photo', 'motionPhoto', 'paired_video', 'pairedVideo']) {
    const result = run({data: {aweme_id: target, images: [{url_list: [photo], [key]: {video: {playAddr: {urlList: [media]}}}}]}});
    assert.deepEqual(plain(photos(result)[0].pairedVideoURLs), [media], key);
  }
});
test('does not attach work-global video, music or recommendations to a photo', () => {
  const result = run({href: notePage, data: {aweme_id: target,
    video: {play_addr: {url_list: [media]}},
    music: {play_url: {url_list: [media]}},
    images: [{url_list: [photo], recommendations: {video: {play_addr: {url_list: [media]}}}}],
    recommendations: {aweme_id: other, images: [{url_list: [photo2], video: {play_addr: {url_list: [media]}}}]}
  }});
  assert.equal(photos(result).length, 1);
  assert.equal(photos(result)[0].pairedVideoURLs, undefined);
});
test('marker alone is never motion and mp3/images/bad hosts are rejected as clips', () => {
  const invalid = [
    'https://v3.douyinvod.com/music.mp3', 'https://v3.douyinvod.com/x?mime_type=audio_mp3',
    'https://v3.douyinvod.com/cover.jpg', 'https://evil.com/a.mov',
    'https://zcidclink.com.evil.com/a.mov', 'http://v3.douyinvod.com/a.mov',
    'https://u:p@v3.douyinvod.com/a.mov', 'https://127.0.0.1/a.mov',
    'https://v3.douyinvod.com/live.m3u8'
  ];
  const result = run({data: {aweme_id: target, images: [{url_list: [photo], is_live_photo: true, video: {play_addr: {url_list: invalid}}}]}});
  assert.equal(photos(result)[0].pairedVideoURLs, undefined);
});
test('paired clips remain within their original photo positions', () => {
  const second = 'https://v3.douyinvod.com/second.mp4';
  const result = run({data: {aweme_id: target, images: [
    {url_list: [photo], video: {play_addr: {url_list: [media]}}},
    {url_list: [photo], paired_video: {download_addr: {url_list: [second]}}}
  ]}});
  assert.deepEqual(plain(photos(result).map(image => [image.imageIndex, image.pairedVideoURLs])), [[1, [media]], [2, [second]]]);
});
test('bounded paired extraction handles cycles and keeps at most eight URLs', () => {
  const video = {play_addr: {url_list: Array.from({length: 40}, (_, i) => `https://v3.douyinvod.com/${i}.mp4`)}};
  video.video = video;
  const result = run({data: {aweme_id: target, images: [{url_list: [photo], video}]}});
  assert.equal(photos(result)[0].pairedVideoURLs.length, 8);
});
test('minimized response records are preferred and unrelated work records ignored', () => {
  const result = run({href: notePage, captured: [
    {aweme_id: other, desc: 'wrong work', images: [{url_list: [photo2], video: {play_addr: {url_list: [media]}}}]},
    {aweme_id: target, desc: 'captured target', images: [{url_list: [photo], video: {play_addr: {url_list: [media]}}}]}
  ], data: {aweme_id: target, images: [{url_list: [photo]}]}});
  assert.equal(result.title, 'captured target');
  assert.equal(photos(result).length, 1);
  assert.deepEqual(plain(photos(result)[0].pairedVideoURLs), [media]);
});
test('duplicate verified work slots merge paired fields without affecting static slots', () => {
  const result = run({data: {aweme_id: target, images: [{url_list: [photo]}, {url_list: [photo2]}]},
    initial: {aweme_id: target, images: [{url_list: [photo], video: {play_addr: {url_list: [media]}}}, {url_list: [photo2]}]}});
  assert.equal(photos(result).length, 2);
  assert.deepEqual(plain(photos(result)[0].pairedVideoURLs), [media]);
  assert.equal(photos(result)[1].pairedVideoURLs, undefined);
});
test('DOM-only previews do not claim complete structured image data', () => {
  const result = run({href: notePage, galleryImages: [{src: photo, attrs: {'data-photo-index': '0'}}]});
  assert.equal(photos(result).length, 1);
  assert.equal(result.hasStructuredImages, false);
});
test('structured work images mark the album data available', () => {
  const result = run({data: {aweme_id: target, images: [{url_list: [photo]}]}});
  assert.equal(result.hasStructuredImages, true);
});
test('hydration from preview to captured motion does not lose paired clip', () => {
  const preview = run({href: notePage, galleryImages: [{src: photo, attrs: {'data-photo-index': '0'}}]});
  const hydrated = run({href: notePage, captured: [{aweme_id: target, images: [{url_list: [photo], video: {play_addr: {url_list: [media]}}}]}]});
  assert.equal(preview.hasStructuredImages, false);
  assert.equal(hydrated.hasStructuredImages, true);
  assert.deepEqual(plain(photos(hydrated)[0].pairedVideoURLs), [media]);
});
test('inline static album reports its current-work motion response still pending', () => {
  const result = run({data: {aweme_id: target, images: [{url_list: [photo]}]}, captureStatus: {workID: target, pending: 1, completed: 0}});
  assert.equal(result.hasStructuredImages, true);
  assert.equal(result.workResponsePending, true);
  assert.equal(result.hasCapturedWorkResponse, false);
});
test('completed target response exposes motion and clears pending readiness', () => {
  const result = run({captured: [{aweme_id: target, images: [{url_list: [photo], video: {play_addr: {url_list: [media]}}}]}], captureStatus: {workID: target, pending: 0, completed: 1}});
  assert.equal(result.workResponsePending, false);
  assert.equal(result.hasCapturedWorkResponse, true);
  assert.deepEqual(plain(photos(result)[0].pairedVideoURLs), [media]);
});
test('capture status for another work cannot affect target readiness', () => {
  const result = run({data: {aweme_id: target, images: [{url_list: [photo]}]}, captureStatus: {workID: other, pending: 1, completed: 1}});
  assert.equal(result.workResponsePending, false);
  assert.equal(result.hasCapturedWorkResponse, false);
});
test('mixed twelve-slot album keeps two full videos and ten stills in original order', () => {
  const cdn = 'https://v5-se-ex-mc-default.365yg.com/video/tos/clip.mp4?signature=unchanged%2Fwatermark';
  const images = Array.from({length: 12}, () => ({clip_type: 2, url_list: [photo]}));
  images[0] = {clip_type: 4, url_list: [photo], video: {duration: 6000, play_addr: {url_list: [cdn]}}};
  images[2] = {clip_type: 4, url_list: [photo2], video: {duration: 5767, play_addr: {url_list: [cdn]}}};
  const result = run({href: notePage, captured: [{aweme_id: target, images}], videos: [{src: cdn}]});
  assert.equal(result.candidates.length, 12);
  assert.deepEqual(plain(result.candidates.filter(item => item.kind === 'video').map(item => item.albumIndex)), [1, 3]);
  assert.equal(photos(result).length, 10);
  assert.equal(result.candidates[0].url, cdn);
  assert.equal(result.candidates[0].pairedVideoURLs, undefined);
  assert.equal(result.candidates[0].imageIndex, undefined);
  assert.equal(result.hasStructuredAlbum, true);
});
test('explicit VideoClip without a cover is still a full indexed video', () => {
  const result = run({data: {aweme_id: target, images: [{clip_type: 1, video: {play_addr: {url_list: [media]}}}]}});
  assert.equal(result.candidates[0].kind, 'video');
  assert.equal(result.candidates[0].albumIndex, 1);
  assert.equal(result.candidates[0].imageIndex, undefined);
});
test('all-video structured albums do not falsely require structured images', () => {
  const result = run({data: {aweme_id: target, images: [
    {clip_type: 1, video: {play_addr: {url_list: [media]}}},
    {clip_type: 4, video: {play_addr: {url_list: [media]}}}
  ]}});
  assert.equal(result.candidates.length, 2);
  assert.equal(result.hasStructuredAlbum, true);
  assert.equal(result.hasStructuredImages, false);
});
test('LivePhotoClip stays paired while ImageClip stays static', () => {
  const result = run({data: {aweme_id: target, images: [
    {clip_type: 3, url_list: [photo], video: {play_addr: {url_list: [media]}}},
    {clip_type: 2, url_list: [photo2], video: {play_addr: {url_list: [media]}}}
  ]}});
  assert.equal(result.candidates[0].kind, 'image');
  assert.deepEqual(plain(result.candidates[0].pairedVideoURLs), [media]);
  assert.equal(result.candidates[1].kind, 'image');
  assert.equal(result.candidates[1].pairedVideoURLs, undefined);
});
test('missing standalone video is diagnosed even when a still was recovered', () => {
  const result = run({data: {aweme_id: target, images: [{clip_type: 4, url_list: [photo]}, {clip_type: 2, url_list: [photo2]}]}});
  assert.equal(result.candidates.length, 1);
  assert.equal(result.candidates[0].imageIndex, 2);
  assert.match(result.diagnostic, /第1项视频未取得/);
});
test('all missing typed clips do not substitute an unindexed DOM video or a poster', () => {
  const result = run({videos: [{src: media}], data: {aweme_id: target, images: [{clip_type: 1, url_list: [photo]}]}});
  assert.equal(result.candidates.length, 0);
  assert.match(result.diagnostic, /未把封面当成视频保存/);
});
test('captured explicit mixed types beat equal-sized untyped SSR poster data', () => {
  const result = run({data: {aweme_id: target, images: [{url_list: [photo]}]},
    captured: [{aweme_id: target, images: [{clip_type: 4, video: {play_addr: {url_list: [media]}}}]}]});
  assert.equal(result.candidates[0].kind, 'video');
  assert.equal(result.candidates[0].albumIndex, 1);
});
const santaCapture = path.join(__dirname, '../.validation/santabarbara-network.json');
if (fs.existsSync(santaCapture)) test('actual private SantaBarbara capture yields two indexed videos and ten images', () => {
  const capture = JSON.parse(fs.readFileSync(santaCapture, 'utf8'));
  const response = capture.entries.find(entry => entry.url.includes('/slidesinfo'));
  const works = JSON.parse(response.text).aweme_details;
  const result = run({href: 'https://www.iesdouyin.com/share/slides/7716015052012271695/', captured: works});
  assert.equal(result.candidates.length, 12);
  assert.deepEqual(plain(result.candidates.filter(item => item.kind === 'video').map(item => item.albumIndex)), [1, 3]);
  assert.equal(photos(result).length, 10);
  assert.ok(photos(result).every(item => !item.pairedVideoURLs));
});
test('explicit LivePhotoClip without motion retains static image and warns', () => {
  const result = run({data: {aweme_id: target, images: [{clip_type: 3, url_list: [photo]}]}});
  assert.equal(result.candidates.length, 1);
  assert.equal(result.candidates[0].kind, 'image');
  assert.equal(result.candidates[0].pairedVideoURLs, undefined);
  assert.match(result.diagnostic, /实况动态未取得/);
});
test('single static photo ignores available soundtrack and preserves image-only metadata', () => {
  const result = run({data: {aweme_id: target, images: [{url_list: [photo]}], music: {play_url: {url_list: ['https://sf3-cdn-tos.douyinstatic.com/music.mp3']}}}});
  const item = photos(result)[0];
  assert.equal(item.url, photo);
  assert.equal(item.kind, 'image');
  assert.equal(item.isSingleImagePost, undefined);
  assert.equal(item.imageAudio, undefined);
});
test('retired captured soundtrack metadata cannot change a single photo into a movie', () => {
  const result = run({captured: [{aweme_id: target, images: [{url_list: [photo]}], audio_track: {urls: ['https://sf3-cdn-tos.douyinstatic.com/voice.mp3']}}]});
  assert.equal(photos(result).length, 1);
  assert.equal(photos(result)[0].imageAudio, undefined);
  assert.equal(photos(result)[0].isSingleImagePost, undefined);
});

test('retired original-audio metadata is never collected as an extra work video', () => {
  const result = run({data: {aweme_id: target, images: [{url_list: [photo]}],
    original_audio: {play_addr: {url_list: ['https://v3.douyinvod.com/voice.mp4']}}}});
  assert.equal(result.candidates.length, 1);
  assert.equal(result.candidates[0].kind, 'image');
});


const noteId = 'abcdef0123456789abcdef01';
function xhs(data) {
  const location = new URL('https://www.xiaohongshu.com/discovery/item/' + noteId);
  const window = {__INITIAL_STATE__:{noteData:{data:{noteData:{noteId,...data}}}}};
  return plain(vm.runInNewContext(probe,{window,location,URL,document:{title:'note'}}));
}
const stream = {h264:[{masterUrl:'https://cdn.xhscdn.com/v.mp4'}],
  h265:[{masterUrl:'http://cdn.xhscdn.com/h.mp4?x=a%2Fb',backupUrls:['https://cdn.xhscdn.com.evil.org/x']}]};
test('XHS prefers HEVC and preserves signed paths with a compatible fallback', () => {
  const result=xhs({type:'video', video:{media:{stream}}});
  assert.equal(result.candidates[0].url,'https://cdn.xhscdn.com/h.mp4?x=a%2Fb');
  assert.deepEqual(result.candidates[0].alternativeURLs,['https://cdn.xhscdn.com/v.mp4']);
});
test('XHS rejects mismatched notes and unrelated images, preserves motion slots', () => {
  const imageList=[{url:photo},{url:'https://img.xhscdn.com/a.jpg',livePhoto:true,stream},
    {url:'https://img.xhscdn.com/b.jpg',stream}];
  assert.equal(xhs({noteId:other,type:'normal',imageList}).candidates.length,0);
  const r=xhs({type:'normal',imageList});
  assert.deepEqual(r.candidates.map(c=>[c.imageIndex,c.pairedVideoURLs.length]),[[2,2],[3,0]]);
  assert.ok(r.diagnostic);
});

test('XHS video-labelled live album keeps six ordered pairs without its slideshow', () => {
  const imageList = Array.from({length:6}, (_,i) => ({
    url:'https://img.xhscdn.com/'+i+'.jpg', livePhoto:true,
    stream:{h264:[{masterUrl:'https://cdn.xhscdn.com/'+i+'.mp4'}]}
  }));
  const result = xhs({type:'video', video:{media:{stream}}, imageList});
  assert.ok(result.hasStructuredAlbum && result.hasStructuredImages);
  assert.equal(result.candidates.length,6);
  result.candidates.forEach((item,i) => {
    assert.equal(item.kind,'image');
    assert.equal(item.imageIndex,i+1);
    assert.equal(item.url,imageList[i].url);
    assert.deepEqual(item.pairedVideoURLs,[imageList[i].stream.h264[0].masterUrl]);
  });
  imageList[1].livePhoto = false;
  const mixed = xhs({type:'video', video:{media:{stream}}, imageList});
  assert.deepEqual(mixed.candidates.map(c=>c.pairedVideoURLs.length),[1,0,1,1,1,1]);
});
test('XHS ordinary video covers and unavailable motion cannot displace the video', () => {
  const cover={url:'https://img.xhscdn.com/cover.jpg',livePhoto:false};
  for (const imageList of [[cover],[cover,cover],[cover,{...cover,livePhoto:true,stream:{}}]]) {
    const r=xhs({type:'video',video:{media:{stream}},imageList});
    assert.equal(r.hasStructuredAlbum,false);
    assert.deepEqual(r.candidates.map(c=>c.kind),['video']);
  }
});

test('XHS original image must match its own detail URL', () => {
  const traceId = 'notes_pre_post/abcdefghijklmnop';
  const url = 'https://sns-webpic-qc.xhscdn.com/path/' + traceId + '!h5_1080jpg';
  const result = xhs({type:'normal', imageList:[{url,fileId:traceId},{url,traceId:'../' + traceId},{url,traceId:traceId+'x'}]});
  assert.equal(result.candidates[0].url, 'https://sns-img-qc.xhscdn.com/' + traceId);
  assert.equal(result.candidates[0].alternativeURLs[0], 'https://sns-img-qn.xhscdn.com/' + traceId);
  assert.equal(result.candidates[1].url, url);
  assert.equal(result.candidates[2].url, url);
});
console.log(`\n${passed} JavaScript detection tests passed. Mock DOM only; no network or real WebView used.`);
