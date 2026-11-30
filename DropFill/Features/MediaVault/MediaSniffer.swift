import Foundation
import WebKit

/// 브라우저에서 찾은 영상 후보
struct DetectedMedia: Identifiable, Hashable {
    enum Kind: String { case file, hls, blob }
    /// 어떻게 찾았는지 (1: JS 후킹, 2: 응답 헤더, 3: DOM 재검색)
    enum Source: String { case script, response, dom }

    var url: URL
    var kind: Kind
    var pageTitle: String
    var source: Source = .script
    var mime: String = ""
    var width = 0
    var height = 0
    /// 페이지 <video poster> 이미지 (작은 썸네일로 씀)
    var poster: URL?
    /// 처음 찾은 시각 (새로 찾은 영상을 위로)
    var detectedAt = Date()
    var id: String { url.absoluteString }

    /// 목록에 보일 이름: 주소의 파일 이름(한글 등 풀어서), 없으면 페이지 제목
    var displayName: String {
        let last = (url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent)
        let generic = ["", "/", "index.m3u8", "master.m3u8", "playlist.m3u8", "video.mp4", "media"]
        if generic.contains(last.lowercased()) || kind == .blob { return pageTitle.isEmpty ? (url.host ?? "영상") : pageTitle }
        return last
    }

    /// 모든 종류를 저장 시도한다 (blob은 4단계 브라우저 내부 추출)
    var canSave: Bool { true }

    var formatLabel: String {
        switch kind {
        case .hls: return "HLS (.m3u8)"
        case .blob: return "blob (브라우저 내부)"
        case .file:
            let ext = url.pathExtension.lowercased()
            if !ext.isEmpty && ext.count <= 4 { return "." + ext }
            if mime.contains("webm") { return ".webm" }
            return mime.isEmpty ? "영상 파일" : mime
        }
    }

    var resolutionLabel: String? { width > 0 && height > 0 ? "\(width)×\(height)" : nil }

    static func classify(_ url: URL, mime: String) -> Kind {
        let lower = url.absoluteString.lowercased()
        let m = mime.lowercased()
        if url.scheme == "blob" { return .blob }
        if lower.contains(".m3u8") || m.contains("mpegurl") { return .hls }
        return .file
    }
}

/// 영상 주소 4중 감지 중 JS 부분 (모든 프레임, 문서 시작 시 주입)
///  - fetch / XMLHttpRequest 요청 주소 + 응답 Content-Type
///  - HTMLMediaElement·HTMLSourceElement src 세터, setAttribute('src')
///  - PerformanceObserver(resource)
///  - <video>/<source>/data-src + Shadow DOM 재검색 (다운로드 버튼을 누를 때 window.__dfRescan)
enum MediaSniffer {
    static let handlerName = "dfMedia"

    static let script = """
    (function(){
      if (window.__dfSniff) return; window.__dfSniff = true;
      var sent = {};
      var MEDIA = /\\.(m3u8|mp4|m4v|mov|webm|mkv)(\\?|#|$)/i;
      var SEG = /\\.(ts|m4s|aac|key|vtt)(\\?|#|$)/i;
      function abs(u){ try { return new URL(String(u), location.href).href; } catch(e){ return null; } }
      function cand(u, s, m, w, h, p){
        var a = abs(u); if (!a || a.indexOf('data:') === 0 || a.indexOf('about:') === 0) return null;
        return {u: a, s: s, m: m || '', w: w || 0, h: h || 0, p: p ? (abs(p) || '') : ''};
      }
      function post(list, force){
        var out = [];
        (list || []).forEach(function(c){
          if (!c) return;
          var k = c.u + '|' + c.w;
          if (sent[k] && !force) return;
          sent[k] = 1; out.push(c);
        });
        if (out.length) try {
          window.webkit.messageHandlers.dfMedia.postMessage({items: out, page: location.href, title: document.title || ''});
        } catch(e) {}
      }
      function isMediaURL(u){ u = String(u || ''); return MEDIA.test(u) && !SEG.test(u); }
      function isMediaType(ct){ ct = String(ct || '').toLowerCase(); return ct.indexOf('video/') === 0 || ct.indexOf('mpegurl') >= 0; }

      var of = window.fetch;
      if (of) window.fetch = function(i, o){
        var u = null;
        try { u = (typeof i === 'string') ? i : (i && i.url); if (u && isMediaURL(u)) post([cand(u, 'fetch')]); } catch(e) {}
        var p = of.apply(this, arguments);
        try { p.then(function(r){ try { var ct = r.headers.get('content-type'); if (isMediaType(ct)) post([cand(r.url || u, 'fetch', ct)]); } catch(e) {} }, function(){}); } catch(e) {}
        return p;
      };

      var oo = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(m, u){
        try {
          var x = this, url = u;
          if (url && isMediaURL(url)) post([cand(url, 'xhr')]);
          x.addEventListener('load', function(){
            try { var ct = x.getResponseHeader('content-type'); if (isMediaType(ct)) post([cand(x.responseURL || url, 'xhr', ct)]); } catch(e) {}
          });
        } catch(e) {}
        return oo.apply(this, arguments);
      };

      function hookSrc(proto){
        try {
          var d = Object.getOwnPropertyDescriptor(proto, 'src');
          if (!d || !d.set) return;
          Object.defineProperty(proto, 'src', {
            configurable: true, enumerable: d.enumerable, get: d.get,
            set: function(v){ try { post([cand(v, 'src')]); } catch(e) {} return d.set.call(this, v); }
          });
        } catch(e) {}
      }
      hookSrc(HTMLMediaElement.prototype);
      hookSrc(HTMLSourceElement.prototype);
      try {
        var sa = Element.prototype.setAttribute;
        Element.prototype.setAttribute = function(n, v){
          try { if ((this instanceof HTMLMediaElement || this instanceof HTMLSourceElement) && String(n).toLowerCase() === 'src') post([cand(v, 'src')]); } catch(e) {}
          return sa.apply(this, arguments);
        };
      } catch(e) {}

      try {
        new PerformanceObserver(function(l){
          var out = [];
          l.getEntries().forEach(function(e){ if (isMediaURL(e.name)) out.push(cand(e.name, 'perf')); });
          post(out);
        }).observe({type: 'resource', buffered: true});
      } catch(e) {}

      function fromEl(el, out){
        var tag = el.tagName;
        if (tag === 'VIDEO') {
          var w = el.videoWidth || 0, h = el.videoHeight || 0;
          [el.currentSrc, el.src, el.getAttribute('src'), el.getAttribute('data-src')].forEach(function(s){ if (s) out.push(cand(s, 'dom', '', w, h, el.poster)); });
        } else if (tag === 'SOURCE') {
          var p = el.parentElement, pw = p && p.videoWidth || 0, ph = p && p.videoHeight || 0;
          [el.src, el.getAttribute('src'), el.getAttribute('data-src')].forEach(function(s){ if (s) out.push(cand(s, 'dom', el.type || '', pw, ph)); });
        } else {
          var ds = el.getAttribute && el.getAttribute('data-src');
          if (ds && isMediaURL(ds)) out.push(cand(ds, 'dom'));
        }
      }
      function walk(root, out, deep){
        var els = root.querySelectorAll(deep ? '*' : 'video, source, [data-src]');
        for (var i = 0; i < els.length; i++) {
          fromEl(els[i], out);
          if (deep && els[i].shadowRoot) walk(els[i].shadowRoot, out, true);
        }
      }
      function scan(deep){ var out = []; try { walk(document, out, deep); } catch(e) {} post(out, deep); }

      // 다운로드 버튼: 이 프레임 + 모든 하위 프레임(다른 도메인 포함)을 Shadow DOM까지 다시 검색
      window.__dfRescan = function(){
        scan(true);
        try { for (var i = 0; i < window.frames.length; i++) window.frames[i].postMessage({__dfRescan: 1}, '*'); } catch(e) {}
      };
      window.addEventListener('message', function(e){ if (e && e.data && e.data.__dfRescan) window.__dfRescan(); });

      document.addEventListener('play', function(){ scan(false); }, true);
      document.addEventListener('loadedmetadata', function(){ scan(false); }, true);
      var pending = false;
      function later(){ if (pending) return; pending = true; setTimeout(function(){ pending = false; scan(false); }, 700); }
      try { new MutationObserver(later).observe(document.documentElement, {childList: true, subtree: true}); } catch(e) {}
    })();
    """

    /// 4단계 강제 추출용 (격리된 스크립트 영역에서 실행: 사이트가 fetch를 바꿔 놔도 영향 없음)
    /// 브라우저 세션·캐시로 읽어서 2MB씩 Base64로 앱에 보낸다. 앱이 받았다고 답해야 다음 조각을 보냄.
    static let streamFunction = """
    const CHUNK = 2 * 1024 * 1024;
    // 다른 도메인(CDN)이 로그인 쿠키와 함께 읽기를 거부하면 쿠키 없이 한 번 더
    let res;
    try { res = await fetch(url, {credentials: 'include', cache: 'force-cache'}); }
    catch (e) { res = await fetch(url, {credentials: 'omit', cache: 'force-cache'}); }
    if (!res.ok) return {ok: false, status: res.status};
    const post = (o) => window.webkit.messageHandlers.dfChunk.postMessage(o);
    const b64 = (u8) => new Promise((ok, bad) => {
      const r = new FileReader();
      r.onload = () => { const s = String(r.result); ok(s.substring(s.indexOf(',') + 1)); };
      r.onerror = () => bad(r.error);
      r.readAsDataURL(new Blob([u8]));
    });
    let total = 0;
    if (res.body && res.body.getReader) {
      const reader = res.body.getReader();
      let parts = [], size = 0;
      for (;;) {
        const { done, value } = await reader.read();
        if (value) { parts.push(value); size += value.length; }
        if (size >= CHUNK || (done && size > 0)) {
          const buf = new Uint8Array(size); let o = 0;
          for (const p of parts) { buf.set(p, o); o += p.length; }
          parts = []; total += size; size = 0;
          await post({job: job, data: await b64(buf)});
        }
        if (done) break;
      }
    } else {
      const buf = new Uint8Array(await res.arrayBuffer());
      for (let o = 0; o < buf.length; o += CHUNK) {
        const part = buf.subarray(o, Math.min(o + CHUNK, buf.length));
        total += part.length;
        await post({job: job, data: await b64(part)});
      }
    }
    return {ok: true, status: res.status, total: total, type: res.headers.get('content-type') || ''};
    """

    /// 작은 파일(재생목록·키·조각)을 브라우저 세션으로 읽기
    static let fetchSmallFunction = """
    const opts = (c) => ({credentials: c, cache: 'force-cache', headers: range ? {Range: range} : {}});
    let res;
    try { res = await fetch(url, opts('include')); } catch (e) { res = await fetch(url, opts('omit')); }
    if (!res.ok) return {ok: false, status: res.status};
    const blob = await res.blob();
    const data = await new Promise((ok, bad) => {
      const r = new FileReader();
      r.onload = () => { const s = String(r.result); ok(s.substring(s.indexOf(',') + 1)); };
      r.onerror = () => bad(r.error);
      r.readAsDataURL(blob);
    });
    return {ok: true, status: res.status, data: data};
    """
}
