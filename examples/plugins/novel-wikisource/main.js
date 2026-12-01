/**
 * 维基文库小说源（idj1 · type: "novel"）
 *
 * 只依赖 MediaWiki 的公开只读接口，不登录、不写任何数据：
 *   - 首页/分类：list=categorymembers
 *   - 搜索/联想：list=search、list=prefixsearch
 *   - 目录：list=allpages（书名下的 "<书名>/第00X回" 子页面）
 *   - 正文：action=parse&prop=text（每章一次请求，正文由宿主缓存到 App 私有目录）
 *
 * 所有古籍正文均为公有领域；页面里没有付费章节，所以不存在任何解锁/绕过逻辑。
 */

const API = 'https://zh.wikisource.org/w/api.php';
const WIKI = 'https://zh.wikisource.org/wiki/';
/** Wikimedia 的 API 使用条款要求带可识别的 User-Agent；宿主允许插件覆盖 user-agent。 */
const UA = 'iDuanJu-novel-plugin/1.0 (idj1; +https://github.com/iduanju)';

/** 首页分类（必须是维基文库真实存在的 Category）。 */
const GENRES = [
  { id: '章回小說', name: '章回小说', group: '古典小说' },
  { id: '志怪小說', name: '志怪小说', group: '古典小说' },
  { id: '筆記小說', name: '笔记小说', group: '古典小说' },
  { id: '話本', name: '话本', group: '古典小说' },
];

function queryString(obj) {
  const parts = [];
  for (const key of Object.keys(obj)) {
    const value = obj[key];
    if (value === undefined || value === null || value === '') continue;
    parts.push(encodeURIComponent(key) + '=' + encodeURIComponent(String(value)));
  }
  return parts.join('&');
}

async function api(params) {
  const url = API + '?' + queryString(params);
  const res = await host.http.get(url, { responseType: 'json', timeout: 20000, headers: { 'User-Agent': UA } });
  if (res.status !== 200) throw host.error('E_HTTP', '维基文库返回 HTTP ' + res.status);
  if (!res.body || typeof res.body !== 'object') throw host.error('E_PARSE', '维基文库返回了非 JSON 内容');
  if (res.body.error) throw host.error('E_PARSE', res.body.error.info || res.body.error.code || '维基文库接口报错');
  return res.body;
}

const CN_DIGITS = { '〇': 0, '零': 0, '一': 1, '二': 2, '兩': 2, '两': 2, '三': 3, '四': 4, '五': 5, '六': 6, '七': 7, '八': 8, '九': 9 };

function cnToInt(text) {
  if (/^[0-9]+$/.test(text)) return parseInt(text, 10);
  let total = 0;
  let number = 0;
  for (const ch of text) {
    if (CN_DIGITS[ch] !== undefined) number = CN_DIGITS[ch];
    else if (ch === '十') { total += (number || 1) * 10; number = 0; }
    else if (ch === '百') { total += (number || 1) * 100; number = 0; }
    else if (ch === '千') { total += (number || 1) * 1000; number = 0; }
  }
  return total + number;
}

/** "第012回" / "第十二回" → 12；没有回目结构的（序、凡例、附录）返回 null 排在最前。 */
function chapterNumber(title) {
  const m = String(title).match(/第\s*([0-9〇零一二三四五六七八九十百千兩两]+)\s*[回章节節篇卷]/);
  return m ? cnToInt(m[1]) : null;
}

function leafOf(book, title) {
  return String(title).slice(book.length + 1);
}

function isBookPage(title) {
  return title.indexOf('/') < 0;
}

function cleanParagraph(raw) {
  return String(raw || '')
    .replace(/\u00a0/g, ' ')
    .replace(/[ \t]+/g, ' ')
    .trim();
}

/** 章节页顶部的「回目录　下一回」导航段落。 */
function isNavLine(text) {
  return /^(回目录|回目錄|下一回|上一回|下一章|上一章)/.test(text);
}

function bookItem(title) {
  return { id: title, title: title };
}

function buildChapterList(book, titles) {
  const rows = [];
  for (const title of titles) {
    if (title === book) continue;
    const leaf = leafOf(book, title);
    if (!leaf || leaf.indexOf('/') >= 0) continue;
    rows.push({ id: title, title: leaf, no: chapterNumber(leaf) });
  }
  rows.sort((a, b) => {
    if (a.no === null && b.no === null) return a.title < b.title ? -1 : a.title > b.title ? 1 : 0;
    if (a.no === null) return -1;
    if (b.no === null) return 1;
    return a.no - b.no;
  });
  return rows.map((row, index) => ({ id: row.id, title: row.title, index }));
}

async function allSubpages(book) {
  const titles = [];
  let cont = '';
  for (let round = 0; round < 4; round++) {
    const body = await api({
      action: 'query', list: 'allpages', apprefix: book + '/', apnamespace: 0, aplimit: 500, apcontinue: cont,
      format: 'json', formatversion: 2,
    });
    const rows = (body.query && body.query.allpages) || [];
    for (const row of rows) titles.push(row.title);
    cont = body.continue && body.continue.apcontinue;
    if (!cont) break;
  }
  return titles;
}

export default {
  async home() {
    return { categories: GENRES.slice() };
  },

  async category(arg) {
    const genre = String(arg.id || '');
    const page = Math.max(1, parseInt(arg.page, 10) || 1);
    if (!genre) throw host.error('E_PARSE', '缺少分类 id');
    const offset = arg.offset !== undefined && arg.offset !== null ? String(arg.offset) : '';
    const body = await api({
      action: 'query', list: 'categorymembers', cmtitle: 'Category:' + genre, cmnamespace: 0,
      cmlimit: 20, cmcontinue: offset, format: 'json', formatversion: 2,
    });
    const rows = (body.query && body.query.categorymembers) || [];
    const items = rows.map(row => bookItem(row.title)).filter(item => isBookPage(item.id));
    return {
      items: items,
      page: page,
      hasMore: !!(body.continue && body.continue.cmcontinue),
      nextOffset: (body.continue && body.continue.cmcontinue) || undefined,
    };
  },

  async search(arg) {
    const keyword = String(arg.keyword || '').trim();
    const page = Math.max(1, parseInt(arg.page, 10) || 1);
    if (!keyword) throw host.error('E_PARSE', '搜索词为空');
    const body = await api({
      action: 'query', list: 'search', srsearch: keyword, srnamespace: 0,
      srlimit: 20, sroffset: (page - 1) * 20, format: 'json', formatversion: 2,
    });
    const rows = (body.query && body.query.search) || [];
    const items = rows.map(row => bookItem(row.title)).filter(item => isBookPage(item.id));
    return { items: items, page: page, hasMore: !!(body.continue && body.continue.sroffset) };
  },

  async suggestions(arg) {
    const keyword = String(arg.keyword || '').trim();
    const limit = Math.min(20, Math.max(1, parseInt(arg.limit, 10) || 8));
    if (!keyword) return { items: [] };
    const body = await api({
      action: 'query', list: 'prefixsearch', pssearch: keyword, pslimit: limit,
      format: 'json', formatversion: 2,
    });
    const rows = (body.query && body.query.prefixsearch) || [];
    return { items: rows.map(row => bookItem(row.title)).filter(item => isBookPage(item.id)) };
  },

  async detail(arg) {
    const book = String(arg.id || '').trim();
    if (!book) throw host.error('E_PARSE', '缺少书籍 id');
    let desc = '';
    // 简介不是契约必需字段：先取 extract，取不到再解析书籍页（先首页 section 0，再整页）的正文段落。
    try {
      const body = await api({
        action: 'query', prop: 'extracts', exintro: 1, explaintext: 1, redirects: 1,
        titles: book, format: 'json', formatversion: 2,
      });
      const pages = (body.query && body.query.pages) || [];
      if (pages.length && pages[0].extract) desc = cleanParagraph(pages[0].extract).slice(0, 1200);
    } catch (e) {
      desc = '';
    }
    for (const section of [0, null]) {
      if (desc.length >= 40) break;
      try {
        const body = await api({
          action: 'parse', page: book, prop: 'text', section: section === null ? undefined : section,
          format: 'json', formatversion: 2,
        });
        const html = body.parse && body.parse.text;
        if (!html) continue;
        const doc = host.html.parse(html, WIKI + encodeURIComponent(book));
        const parts = [];
        for (const node of doc.select('div.mw-parser-output > p')) {
          const text = cleanParagraph(node.text());
          if (text.length < 4 || isNavLine(text)) continue;
          parts.push(text);
          if (parts.join('').length > 600) break;
        }
        desc = parts.join('\n').slice(0, 1200);
      } catch (e) {
        // 简介拿不到不影响目录与正文。
      }
    }
    return {
      id: book,
      title: book,
      desc: desc,
      tags: ['维基文库', '公有领域'],
      supportsAudio: false,
    };
  },

  async chapters(arg) {
    const book = String(arg.id || arg.bookId || '').trim();
    if (!book) throw host.error('E_PARSE', '缺少书籍 id');
    const titles = await allSubpages(book);
    const chapters = buildChapterList(book, titles);
    if (chapters.length) return { chapters: chapters, hasMore: false };
    // 没有分章子页面的书（单页正文）当一章处理，正文直接从书籍页取。
    return { chapters: [{ id: book, title: '正文', index: 0 }], hasMore: false };
  },

  async content(arg) {
    const book = String(arg.bookId || '').trim();
    const chapter = String(arg.chapterId || '').trim();
    const page = chapter || book;
    if (!page) throw host.error('E_PARSE', '缺少章节 id');
    const body = await api({
      action: 'parse', page: page, prop: 'text|displaytitle', disableeditsection: 1,
      format: 'json', formatversion: 2,
    });
    const parsed = body.parse;
    if (!parsed || !parsed.text) throw host.error('E_NOT_FOUND', '页面不存在：' + page);
    const doc = host.html.parse(parsed.text, WIKI + encodeURIComponent(page));
    const paragraphs = [];
    for (const node of doc.select('div.mw-parser-output > p')) {
      const text = cleanParagraph(node.text());
      if (!text || isNavLine(text)) continue;
      paragraphs.push({ index: paragraphs.length, text: text });
    }
    const images = [];
    for (const img of doc.select('div.mw-parser-output img')) {
      let src = img.attr('src') || '';
      if (src.indexOf('//') === 0) src = 'https:' + src;
      if (src.indexOf('https://') === 0) images.push({ url: src });
      if (images.length >= 8) break;
    }
    if (!paragraphs.length && !images.length) throw host.error('E_PARSE', '这一页没有可读正文：' + page);
    const title = chapter && chapter !== book ? leafOf(book, chapter) : '正文';
    return { title: title, paragraphs: paragraphs, images: images };
  },
};
