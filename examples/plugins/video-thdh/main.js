/**
 * 探花视频（idj1 · type: "video"）
 *
 * 站点把播放页换成「您没有权限访问」的会员拦截页，但视频本体在公开 CDN 上：
 *   详情页主贴封面 = https://<cdn>/<yyyyMMdd>/<hash>/1.jpg
 *   同一目录下就是  https://<cdn>/<yyyyMMdd>/<hash>/index.m3u8
 * 插件不解锁、不登录，只读详情页拿到主封面目录，把 m3u8 直接交给 App 播放器。
 */

const BASE = 'https://kigr.thdh.cc';
const UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
const HEADERS = { 'User-Agent': UA, 'Referer': BASE + '/' };
const PLACEHOLDER = /\/upload\/mxprocms\//i;

function abs(u) {
  if (!u) return '';
  if (/^https?:\/\//i.test(u)) return u;
  if (u.indexOf('//') === 0) return 'https:' + u;
  return BASE + (u.charAt(0) === '/' ? u : '/' + u);
}

async function page(path) {
  const url = path.indexOf('http') === 0 ? path : BASE + path;
  const res = await host.http.get(url, { responseType: 'text', timeout: 20000, headers: HEADERS });
  if (res.status !== 200 || !res.body) throw host.error('E_HTTP', '站点返回 HTTP ' + res.status);
  return res.body;
}

function clean(s) {
  return String(s || '')
    .replace(/<[^>]+>/g, '')
    .replace(/&nbsp;/g, ' ')
    .replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"')
    .replace(/\s+/g, ' ')
    .trim();
}

/** 列表卡片：<a href="/index.php/vod/play/id/123/sid/1/nid/1.html" title="片名">…<img data-original="https://cdn/…/1.jpg"> */
function cards(html) {
  const out = [];
  const seen = {};
  const re = /<a[^>]+href="([^"]*\/vod\/(?:play|detail)\/id\/(\d+)[^"]*)"[^>]*?(?:title="([^"]*)")?[^>]*>([\s\S]*?)<\/a>/g;
  let m;
  while ((m = re.exec(html)) !== null) {
    const id = m[2];
    if (seen[id]) continue;
    const href = m[1];
    let title = clean(m[3] || '');
    let cover = '';
    const img = /<img[^>]*>/i.exec(m[4] || '');
    if (img) {
      const attr = /data-original="([^"]+)"|data-src="([^"]+)"|data-echo="([^"]+)"|src="([^"]+)"/i.exec(img[0]);
      cover = abs((attr && (attr[1] || attr[2] || attr[3] || attr[4])) || '');
      if (PLACEHOLDER.test(cover)) cover = '';
    }
    if (!title) {
      const t = /class="module-(?:poster-item|item)-title"[^>]*>([\s\S]*?)<\//i.exec(m[4] || '');
      if (t) title = clean(t[1]);
    }
    if (!title) continue;
    seen[id] = 1;
    out.push({ id: id, title: title, cover: cover, remarks: /th-vip|VIP/.test(m[4] || '') ? 'VIP' : '' });
  }
  return out;
}

/** 详情页主贴封面（取 .module-info-poster 容器里的第一张 CDN 图，避免混入相关推荐）。 */
function posterOf(html) {
  const at = html.search(/class="[^"]*module-info-poster[^"]*"/i);
  if (at < 0) return '';
  const seg = html.slice(at, at + 2000);
  const attr = /data-original="([^"]+)"|data-src="([^"]+)"|src="([^"]+)"/i.exec(seg);
  const url = abs((attr && (attr[1] || attr[2] || attr[3])) || '');
  return url && !PLACEHOLDER.test(url) ? url : '';
}

function titleOf(html) {
  const h1 = /<h1[^>]*>([\s\S]*?)<\/h1>/i.exec(html);
  if (h1 && clean(h1[1])) return clean(h1[1]);
  const t = /<title>([\s\S]*?)<\/title>/i.exec(html);
  return t ? clean(t[1]).replace(/详情介绍.*$/, '').replace(/-.*$/, '') : '';
}

function descOf(html) {
  const d = /class="module-info-introduction-content"[^>]*>([\s\S]*?)<\/div>/i.exec(html);
  return d ? clean(d[1]).slice(0, 1500) : '';
}

/**
 * 播放地址：主封面目录 + 常见 m3u8 文件名。
 * 主封面 CDN 挂掉时，同一目录在页面出现过的其它图片主机上通常也有镜像，
 * 所以把镜像主机也拼成候选线路（目录不变，绝不会串到别的片）。
 */
function streamsFor(poster, mirrorHosts) {
  if (!poster) return [];
  const m = /^(https?:\/\/[^/]+)(\/.*)$/i.exec(poster);
  if (!m) return [];
  const dir = m[2].replace(/[^/]*$/, '');
  const hosts = [m[1]];
  for (const h of (mirrorHosts || [])) {
    if (h && hosts.indexOf(h) < 0) hosts.push(h);
  }
  const names = ['index.m3u8', '1000kb/hls/index.m3u8', '2000kb/hls/index.m3u8', 'hls/index.m3u8'];
  const out = [];
  for (const h of hosts.slice(0, 4)) {
    for (const n of names) {
      out.push({ url: h + dir + n, format: 'hls', headers: { Referer: BASE + '/' } });
      if (out.length >= 10) return out;
    }
  }
  return out;
}

/** 页面里出现过的图片主机（只取主机当镜像池，不取目录）。 */
function imageHosts(html) {
  const out = [];
  const re = /<img[^>]+>/gi;
  let m;
  while ((m = re.exec(html)) !== null) {
    const attr = /data-original="([^"]+)"|data-src="([^"]+)"|data-echo="([^"]+)"|src="([^"]+)"/i.exec(m[0]);
    const url = (attr && (attr[1] || attr[2] || attr[3] || attr[4])) || '';
    const host = /^(https?:\/\/[^/]+)/i.exec(url);
    if (host && !PLACEHOLDER.test(url) && out.indexOf(host[1]) < 0) out.push(host[1]);
  }
  return out;
}

async function findPoster(bookId) {
  const html = await page('/index.php/vod/detail/id/' + encodeURIComponent(bookId) + '.html');
  return { html: html, poster: posterOf(html), title: titleOf(html) };
}

export default {
  async home() {
    const html = await page('/index.php/index/home/home.html');
    const categories = [];
    const seen = {};
    const re = /href="\/index\.php\/vod\/type\/id\/(\d+)\.html"[^>]*>([^<]{1,20})</g;
    let m;
    while ((m = re.exec(html)) !== null) {
      if (seen[m[1]]) continue;
      const name = clean(m[2]);
      if (!name) continue;
      seen[m[1]] = 1;
      categories.push({ id: 't' + m[1], name: name });
    }
    return { categories: categories.slice(0, 12), items: cards(html).slice(0, 60) };
  },

  async category(arg) {
    const id = String(arg.id || '').replace(/^t/, '');
    const pageNo = Math.max(1, parseInt(arg.page, 10) || 1);
    if (!id) throw host.error('E_PARSE', '缺少分类 id');
    const path = '/index.php/vod/type/id/' + encodeURIComponent(id) + (pageNo > 1 ? '/page/' + pageNo + '.html' : '.html');
    const html = await page(path);
    const items = cards(html);
    return { items: items, page: pageNo, hasMore: items.length > 0 };
  },

  async search(arg) {
    const keyword = String(arg.keyword || '').trim();
    const pageNo = Math.max(1, parseInt(arg.page, 10) || 1);
    if (!keyword) return { items: [], page: pageNo, hasMore: false };
    const path = '/index.php/vod/search.html?wd=' + encodeURIComponent(keyword) + (pageNo > 1 ? '&page=' + pageNo : '');
    const html = await page(path);
    const items = cards(html);
    return { items: items, page: pageNo, hasMore: items.length > 0 };
  },

  async detail(arg) {
    const id = String(arg.id || '').trim();
    if (!id) throw host.error('E_PARSE', '缺少 id');
    const html = await page('/index.php/vod/detail/id/' + encodeURIComponent(id) + '.html');
    const title = titleOf(html);
    if (!title) throw host.error('E_NOT_FOUND', '详情页没有标题（可能已下架）');
    const poster = posterOf(html);
    const lines = [];
    const eps = [];
    const seenEp = {};
    const re = /\/vod\/play\/id\/(\d+)\/sid\/(\d+)\/nid\/(\d+)\.html/g;
    let m;
    while ((m = re.exec(html)) !== null) {
      if (m[1] !== id) continue;
      const key = m[2] + ':' + m[3];
      if (seenEp[key]) continue;
      seenEp[key] = 1;
      eps.push({ id: id + ':' + m[2] + ':' + m[3], name: '第' + m[3] + '集' });
    }
    if (eps.length === 1) {
      lines.push({ name: '直连', episodes: eps });
    } else if (eps.length > 1) {
      lines.push({ name: '线路1', episodes: eps });
    }
    return {
      title: title,
      cover: poster,
      desc: descOf(html),
      lines: lines,
      blocks: [],
    };
  },

  async play(arg) {
    const episodeId = String(arg.episodeId || '');
    const parts = episodeId.split(':');
    const bookId = parts[0] || String(arg.id || '');
    if (!bookId) throw host.error('E_PARSE', '缺少剧集 id');
    const found = await findPoster(bookId);
    const streams = streamsFor(found.poster, imageHosts(found.html));
    if (!streams.length) {
      throw host.error('E_NOT_FOUND', '详情页没有找到主贴封面，无法派生播放地址');
    }
    return { streams: streams };
  },
};
