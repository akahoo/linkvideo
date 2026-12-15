(html, page, detect) => {
  // Only parse serialized state. Never insert the fetched HTML into a live page.
  const state = {};
  const data = html.match(/<script\b[^>]*\bid\s*=\s*["']RENDER_DATA["'][^>]*>([\s\S]*?)<\/script>/i);
  const doc = {title:'',body:null,querySelectorAll:()=>[],
    getElementById:id=>id==='RENDER_DATA'&&data?{textContent:data[1].trim()}:null};
  for (const match of html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)) {
    const m = match[1].match(/^\s*(?:window\.)?(_ROUTER_DATA|__INITIAL_STATE__|_SSR_DATA)\s*=\s*(\{[\s\S]*\})\s*;?\s*$/);
    if (!m) continue;
    try { state[m[1]]=JSON.parse(m[2].replace(/("(?:aweme_id|awemeId|item_id|itemId)"\s*:\s*)(\d{16,})(?=\s*[,}])/g,'$1"$2"')); }
    catch (_) {}
  }
  return detect(state,doc,new URL(page));
}
