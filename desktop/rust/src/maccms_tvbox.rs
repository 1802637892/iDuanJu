use crate::models::{
    CategoryDef, EpisodeItem, HomeResult, MacCmsSite, MediaDetail, MediaItem, PageResult, PlayLine,
    PluginType, TvChannel,
};
use crate::security::is_blocked_private_host;
use futures_util::future::join_all;
use once_cell::sync::Lazy;
use parking_lot::RwLock;
use regex::Regex;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use url::Url;

const MACCMS_UA: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

/// Cached parent `type_id` -> child `type_id`s per normalized MacCMS API URL.
/// Many MacCMS v10 sites return empty `list` when querying a parent category (e.g. `电影` id=1, `type_pid=0`),
/// because videos are attached only to leaf child categories (`动作片`, `喜剧片`, etc.).
static MACCMS_CHILDREN: Lazy<RwLock<HashMap<String, HashMap<String, Vec<String>>>>> =
    Lazy::new(|| RwLock::new(HashMap::new()));

/// Strips transient MacCMS query parameters (`ac`, `t`, `pg`, `wd`, `ids`, `h`) and fragment from a site API URL,
/// matching iOS `CMSStore.normalize` and Android `MacCMS.normalize`.
pub fn normalize_maccms_api(raw: &str) -> String {
    let trimmed = raw.trim();
    let Ok(mut u) = Url::parse(trimmed) else {
        return trimmed.to_string();
    };
    let kept: Vec<(String, String)> = u
        .query_pairs()
        .filter(|(k, _)| !matches!(k.as_ref(), "ac" | "t" | "pg" | "wd" | "ids" | "h"))
        .map(|(k, v)| (k.into_owned(), v.into_owned()))
        .collect();
    u.set_fragment(None);
    if kept.is_empty() {
        u.set_query(None);
    } else {
        let mut ser = u.query_pairs_mut();
        ser.clear();
        for (k, v) in kept {
            ser.append_pair(&k, &v);
        }
    }
    u.to_string()
}

fn maccms_client() -> Result<reqwest::Client, String> {
    reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(15))
        .user_agent(MACCMS_UA)
        .build()
        .map_err(|e| e.to_string())
}

fn val_to_string(v: Option<&Value>) -> String {
    match v {
        Some(Value::String(s)) => s.trim().to_string(),
        Some(Value::Number(n)) => n.to_string(),
        _ => String::new(),
    }
}

fn parse_pagecount(resp: &Value) -> i32 {
    match resp.get("pagecount") {
        Some(Value::Number(n)) => n.as_i64().unwrap_or(1) as i32,
        Some(Value::String(s)) => s.trim().parse::<i32>().unwrap_or(1),
        _ => 1,
    }
}

fn strip_cdata(raw: &str) -> String {
    let t = raw.trim();
    if let Some(rest) = t.strip_prefix("<![CDATA[") {
        if let Some(inner) = rest.strip_suffix("]]>") {
            return inner.trim().to_string();
        }
    }
    t.replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
}

/// Minimal MacCMS v10 XML (`?at=xml` or default XML endpoints) decoder into JSON-compatible structure.
fn parse_maccms_xml(text: &str) -> Option<Value> {
    if !text.contains("<rss") && !text.contains("<list") && !text.contains("<class") {
        return None;
    }
    let re_ty = Regex::new(r#"(?s)<ty\b([^>]*)>(.*?)</ty>"#).ok()?;
    let re_id = Regex::new(r#"\bid\s*=\s*["']([^"']+)["']"#).ok()?;
    let re_pid = Regex::new(r#"\bpid\s*=\s*["']([^"']+)["']"#).ok()?;
    let re_list_attrs = Regex::new(r#"(?s)<list\b([^>]*)>"#).ok()?;
    let re_pagecount = Regex::new(r#"\bpagecount\s*=\s*["'](\d+)["']"#).ok()?;
    let re_video = Regex::new(r#"(?s)<video>(.*?)</video>"#).ok()?;
    let re_dd = Regex::new(r#"(?s)<dd\b([^>]*)>(.*?)</dd>"#).ok()?;
    let re_flag = Regex::new(r#"\bflag\s*=\s*["']([^"']+)["']"#).ok()?;

    let mut classes = Vec::new();
    for cap in re_ty.captures_iter(text) {
        let attrs = cap.get(1).map(|m| m.as_str()).unwrap_or("");
        let name = strip_cdata(cap.get(2).map(|m| m.as_str()).unwrap_or(""));
        let id = re_id
            .captures(attrs)
            .and_then(|c| c.get(1))
            .map(|m| m.as_str().trim().to_string())
            .unwrap_or_default();
        let pid = re_pid
            .captures(attrs)
            .and_then(|c| c.get(1))
            .map(|m| m.as_str().trim().to_string())
            .unwrap_or_default();
        if !id.is_empty() && !name.is_empty() {
            classes.push(json!({ "type_id": id, "type_pid": pid, "type_name": name }));
        }
    }

    let pagecount = re_list_attrs
        .captures(text)
        .and_then(|c| c.get(1))
        .and_then(|attrs| re_pagecount.captures(attrs.as_str()))
        .and_then(|c| c.get(1))
        .and_then(|m| m.as_str().parse::<i64>().ok())
        .unwrap_or(1);

    let xml_tag = |block: &str, tag: &str| -> String {
        let pat = format!(r"(?s)<{0}\b[^>]*>(.*?)</{0}>", tag);
        Regex::new(&pat)
            .ok()
            .and_then(|r| r.captures(block))
            .and_then(|c| c.get(1))
            .map(|m| strip_cdata(m.as_str()))
            .unwrap_or_default()
    };

    let mut list = Vec::new();
    for cap in re_video.captures_iter(text) {
        let block = cap.get(1).map(|m| m.as_str()).unwrap_or("");
        let id = xml_tag(block, "id");
        let name = xml_tag(block, "name");
        if id.is_empty() || name.is_empty() {
            continue;
        }
        let mut flags = Vec::new();
        let mut urls = Vec::new();
        for dcap in re_dd.captures_iter(block) {
            let dattrs = dcap.get(1).map(|m| m.as_str()).unwrap_or("");
            let flag = re_flag
                .captures(dattrs)
                .and_then(|c| c.get(1))
                .map(|m| m.as_str().trim().to_string())
                .unwrap_or_else(|| "默认线路".to_string());
            let body = strip_cdata(dcap.get(2).map(|m| m.as_str()).unwrap_or(""));
            if !body.is_empty() {
                flags.push(flag);
                urls.push(body);
            }
        }
        list.push(json!({
            "vod_id": id,
            "vod_name": name,
            "vod_pic": xml_tag(block, "pic"),
            "vod_remarks": xml_tag(block, "note"),
            "vod_year": xml_tag(block, "year"),
            "vod_actor": xml_tag(block, "actor"),
            "vod_director": xml_tag(block, "director"),
            "vod_content": xml_tag(block, "des"),
            "type_name": xml_tag(block, "type"),
            "vod_class": xml_tag(block, "type"),
            "vod_play_from": flags.join("$$$"),
            "vod_play_url": urls.join("$$$"),
        }));
    }

    if classes.is_empty() && list.is_empty() {
        return None;
    }
    Some(json!({
        "code": 1,
        "pagecount": pagecount,
        "class": classes,
        "list": list,
    }))
}

async fn maccms_fetch(
    client: &reqwest::Client,
    api: &str,
    params: &[(&str, &str)],
) -> Result<Value, String> {
    let clean_api = normalize_maccms_api(api);
    let resp = client
        .get(&clean_api)
        .query(params)
        .send()
        .await
        .map_err(|e| e.to_string())?;
    if !resp.status().is_success() {
        return Err(format!("采集站 HTTP {}", resp.status().as_u16()));
    }
    let body = resp.text().await.map_err(|e| e.to_string())?;
    let cleaned = body.trim_start_matches('\u{FEFF}').trim();
    if cleaned.starts_with('<') {
        if let Some(v) = parse_maccms_xml(cleaned) {
            return Ok(v);
        }
    }
    match serde_json::from_str::<Value>(cleaned) {
        Ok(v) => Ok(v),
        Err(json_err) => parse_maccms_xml(cleaned).ok_or_else(|| json_err.to_string()),
    }
}

fn parse_maccms_classes(resp: &Value) -> (Vec<CategoryDef>, HashMap<String, Vec<String>>) {
    let mut categories = Vec::new();
    let mut seen_ids = HashSet::new();
    let mut children_map: HashMap<String, Vec<String>> = HashMap::new();
    if let Some(cls) = resp.get("class").and_then(|v| v.as_array()) {
        for c in cls {
            let id = val_to_string(c.get("type_id"));
            let pid = val_to_string(c.get("type_pid"));
            let name = c
                .get("type_name")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim()
                .to_string();
            if id.is_empty() || name.is_empty() {
                continue;
            }
            if !pid.is_empty() && pid != "0" && pid != id {
                let entry = children_map.entry(pid).or_default();
                if !entry.contains(&id) {
                    entry.push(id.clone());
                }
            }
            if seen_ids.insert(id.clone()) {
                categories.push(CategoryDef {
                    id,
                    name,
                    is_rank: false,
                    group: None,
                    is_home: false,
                });
            }
        }
    }
    (categories, children_map)
}

/// Parses standard M3U / M3U8 IPTV live playlists into grouped channels.
pub fn parse_m3u(text: &str) -> Vec<TvChannel> {
    let re_group = Regex::new(r#"group-title="([^"]*)""#).unwrap();
    let re_logo = Regex::new(r#"tvg-logo="([^"]*)""#).unwrap();
    let re_id = Regex::new(r#"tvg-id="([^"]*)""#).unwrap();

    let mut channels = Vec::new();
    let mut pending_meta: Option<(String, String, Option<String>, Option<String>)> = None;

    for raw in text.lines() {
        let line = raw.trim();
        if line.is_empty() {
            continue;
        }
        if line.starts_with("#EXTINF:") {
            let group = re_group
                .captures(line)
                .and_then(|c| c.get(1))
                .map(|m| m.as_str().trim().to_string())
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| "默认频道".to_string());
            let logo = re_logo
                .captures(line)
                .and_then(|c| c.get(1))
                .map(|m| m.as_str().trim().to_string())
                .filter(|s| !s.is_empty());
            let epg_id = re_id
                .captures(line)
                .and_then(|c| c.get(1))
                .map(|m| m.as_str().trim().to_string())
                .filter(|s| !s.is_empty());
            let name = line
                .rsplit(',')
                .next()
                .unwrap_or("未命名频道")
                .trim()
                .to_string();
            pending_meta = Some((group, name, logo, epg_id));
        } else if !line.starts_with('#') && (line.starts_with("http://") || line.starts_with("https://") || line.starts_with("rtmp://")) {
            let (group, name, logo, epg_id) = pending_meta.take().unwrap_or_else(|| {
                ("默认频道".to_string(), format!("频道 {}", channels.len() + 1), None, None)
            });
            channels.push(TvChannel {
                id: format!("ch_{}", channels.len() + 1),
                group,
                name,
                url: line.to_string(),
                logo,
                epg_id,
                latency_ms: None,
            });
        }
    }
    channels
}

/// Extracts safe public HTTPS MacCMS (`type: 1`) sites and IPTV live URLs from a TVBox JSON config.
pub fn parse_tvbox_json(text: &str) -> Result<(Vec<MacCmsSite>, Vec<(String, String)>), String> {
    let val: Value = serde_json::from_str(text).map_err(|e| format!("TVBox JSON 格式无效：{}", e))?;
    let mut sites = Vec::new();
    let mut seen_apis = std::collections::HashSet::new();

    if let Some(arr) = val.get("sites").and_then(|v| v.as_array()) {
        for s in arr {
            if sites.len() >= 50 {
                break;
            }
            let stype = s.get("type").and_then(|v| v.as_i64()).unwrap_or(-1);
            if stype != 1 {
                continue;
            }
            let api = normalize_maccms_api(s.get("api").and_then(|v| v.as_str()).unwrap_or(""));
            let Ok(u) = Url::parse(&api) else { continue };
            if u.scheme() != "https" || is_blocked_private_host(u.host_str().unwrap_or("")) {
                continue;
            }
            if !seen_apis.insert(api.clone()) {
                continue;
            }
            let name = s
                .get("name")
                .and_then(|v| v.as_str())
                .unwrap_or("TVBox 站点")
                .trim()
                .to_string();
            let key = format!("cms_{}", uuid::Uuid::new_v4().simple());
            sites.push(MacCmsSite {
                key,
                name,
                api,
                adult: false,
                enabled: true,
                origin: Some("TVBox".to_string()),
            });
        }
    }

    let mut live_urls = Vec::new();
    if let Some(lives) = val.get("lives").and_then(|v| v.as_array()) {
        for l in lives {
            if let Some(u) = l.get("url").and_then(|v| v.as_str()) {
                let trimmed = u.trim();
                if trimmed.starts_with("https://") || trimmed.starts_with("http://") {
                    let name = l
                        .get("name")
                        .and_then(|v| v.as_str())
                        .unwrap_or("TVBox 直播源")
                        .to_string();
                    live_urls.push((name, trimmed.to_string()));
                }
            }
        }
    }
    Ok((sites, live_urls))
}

/// Fetches MacCMS `/api.php/provide/vod/` home categories + items.
pub async fn maccms_home(site: &MacCmsSite) -> Result<HomeResult, String> {
    let client = maccms_client()?;
    let norm_api = normalize_maccms_api(&site.api);
    let cat_resp = maccms_fetch(&client, &norm_api, &[("ac", "list")]).await?;
    let (mut parsed_cats, mut children_map) = parse_maccms_classes(&cat_resp);

    let list_resp = maccms_fetch(&client, &norm_api, &[("ac", "detail"), ("pg", "1")]).await?;
    let mut items = extract_maccms_items(&list_resp, &site.key);
    if items.is_empty() {
        if let Ok(alt) = maccms_fetch(&client, &norm_api, &[("ac", "videolist"), ("pg", "1")]).await {
            items = extract_maccms_items(&alt, &site.key);
        }
    }
    if parsed_cats.is_empty() {
        let (fallback_cats, fallback_children) = parse_maccms_classes(&list_resp);
        parsed_cats = fallback_cats;
        children_map = fallback_children;
    }
    if !children_map.is_empty() {
        MACCMS_CHILDREN.write().insert(norm_api, children_map);
    }

    // Prepend a "最新" (unfiltered latest) tab matching iOS MacCMSProvider so the default home view
    // and the refresh button always reload the latest stream rather than querying a possibly-empty parent `type_id`.
    let mut categories = Vec::with_capacity(parsed_cats.len() + 1);
    categories.push(CategoryDef {
        id: "__latest__".to_string(),
        name: "最新".to_string(),
        is_rank: false,
        group: None,
        is_home: true,
    });
    categories.extend(parsed_cats);

    Ok(HomeResult { categories, items })
}

async fn fetch_maccms_category_single(
    client: &reqwest::Client,
    norm_api: &str,
    site_key: &str,
    type_id: &str,
    page: i32,
) -> Result<(Vec<MediaItem>, i32), String> {
    let pg = page.to_string();
    let is_latest = type_id.is_empty() || type_id == "__latest__";
    let resp = if is_latest {
        maccms_fetch(client, norm_api, &[("ac", "detail"), ("pg", &pg)]).await?
    } else {
        maccms_fetch(client, norm_api, &[("ac", "detail"), ("t", type_id), ("pg", &pg)]).await?
    };
    let mut items = extract_maccms_items(&resp, site_key);
    let mut pagecount = parse_pagecount(&resp);

    // Fallback to `ac=videolist` for MacCMS deployments that only return category feeds under `videolist`.
    if items.is_empty() {
        let alt_res = if is_latest {
            maccms_fetch(client, norm_api, &[("ac", "videolist"), ("pg", &pg)]).await
        } else {
            maccms_fetch(client, norm_api, &[("ac", "videolist"), ("t", type_id), ("pg", &pg)]).await
        };
        if let Ok(alt) = alt_res {
            let alt_items = extract_maccms_items(&alt, site_key);
            if !alt_items.is_empty() {
                items = alt_items;
                pagecount = parse_pagecount(&alt);
            }
        }
    }
    Ok((items, pagecount))
}

pub async fn maccms_category(site: &MacCmsSite, type_id: &str, page: i32) -> Result<PageResult, String> {
    let client = maccms_client()?;
    let norm_api = normalize_maccms_api(&site.api);
    let (mut items, mut pagecount) =
        fetch_maccms_category_single(&client, &norm_api, &site.key, type_id, page).await?;

    // If a parent category (e.g. `电影` id=1, `电视剧` id=2) has zero direct items,
    // aggregate its child categories (where `type_pid == type_id`) so clicking top-level categories works.
    if items.is_empty() && !type_id.is_empty() && type_id != "__latest__" {
        let mut children = MACCMS_CHILDREN
            .read()
            .get(&norm_api)
            .and_then(|m| m.get(type_id))
            .cloned();

        if children.is_none() {
            if let Ok(cat_resp) = maccms_fetch(&client, &norm_api, &[("ac", "list")]).await {
                let (_, map) = parse_maccms_classes(&cat_resp);
                children = map.get(type_id).cloned();
                if !map.is_empty() {
                    MACCMS_CHILDREN.write().insert(norm_api.clone(), map);
                }
            }
        }

        if let Some(child_ids) = children.filter(|v| !v.is_empty()) {
            let futs = child_ids.iter().take(4).map(|cid| {
                let c = client.clone();
                let api = norm_api.clone();
                let key = site.key.clone();
                let cid_owned = cid.clone();
                async move {
                    fetch_maccms_category_single(&c, &api, &key, &cid_owned, page).await
                }
            });
            let results = join_all(futs).await;
            let mut buckets: Vec<Vec<MediaItem>> = Vec::new();
            let mut max_pages = 1;
            for r in results {
                if let Ok((c_items, c_pc)) = r {
                    if c_pc > max_pages {
                        max_pages = c_pc;
                    }
                    if !c_items.is_empty() {
                        buckets.push(c_items);
                    }
                }
            }
            // Round-robin interleave child feeds for balanced variety and deduplicate by `vod_id`.
            let mut seen = HashSet::new();
            let mut merged = Vec::new();
            let max_len = buckets.iter().map(|b| b.len()).max().unwrap_or(0);
            for idx in 0..max_len {
                for b in &buckets {
                    if let Some(it) = b.get(idx) {
                        if seen.insert(it.id.clone()) {
                            merged.push(it.clone());
                        }
                    }
                }
            }
            items = merged;
            pagecount = max_pages;
        }
    }

    Ok(PageResult {
        has_more: !items.is_empty() && page < pagecount,
        items,
        page,
        next_offset: None,
        session_id: None,
        next_cursor: None,
    })
}

pub async fn maccms_search(site: &MacCmsSite, keyword: &str, page: i32) -> Result<PageResult, String> {
    let client = maccms_client()?;
    let norm_api = normalize_maccms_api(&site.api);
    let pg = page.to_string();
    let resp = maccms_fetch(&client, &norm_api, &[("ac", "detail"), ("wd", keyword), ("pg", &pg)]).await?;
    let mut items = extract_maccms_items(&resp, &site.key);
    let mut pagecount = parse_pagecount(&resp);
    if items.is_empty() {
        if let Ok(alt) = maccms_fetch(&client, &norm_api, &[("ac", "videolist"), ("wd", keyword), ("pg", &pg)]).await {
            let alt_items = extract_maccms_items(&alt, &site.key);
            if !alt_items.is_empty() {
                items = alt_items;
                pagecount = parse_pagecount(&alt);
            }
        }
    }
    Ok(PageResult {
        has_more: !items.is_empty() && page < pagecount,
        items,
        page,
        next_offset: None,
        session_id: None,
        next_cursor: None,
    })
}

pub async fn maccms_detail(site: &MacCmsSite, vod_id: &str) -> Result<MediaDetail, String> {
    let client = maccms_client()?;
    let norm_api = normalize_maccms_api(&site.api);
    let resp = maccms_fetch(&client, &norm_api, &[("ac", "detail"), ("ids", vod_id)]).await?;
    let first = resp
        .get("list")
        .and_then(|v| v.as_array())
        .and_then(|a| a.first())
        .ok_or("未找到该剧集详情")?;

    let froms: Vec<&str> = first
        .get("vod_play_from")
        .and_then(|v| v.as_str())
        .unwrap_or("默认线路")
        .split("$$$")
        .collect();
    let urls: Vec<&str> = first
        .get("vod_play_url")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .split("$$$")
        .collect();

    let mut lines = Vec::new();
    for (idx, group_str) in urls.iter().enumerate() {
        let line_name = froms.get(idx).copied().unwrap_or("线路").trim().to_string();
        let mut episodes = Vec::new();
        for seg in group_str.split('#') {
            let trimmed = seg.trim();
            if trimmed.is_empty() {
                continue;
            }
            let (ep_name, ep_url) = match trimmed.split_once('$') {
                Some((n, u)) => (n.trim().to_string(), u.trim().to_string()),
                None => (format!("第{}集", episodes.len() + 1), trimmed.to_string()),
            };
            if ep_url.starts_with("http://") || ep_url.starts_with("https://") {
                episodes.push(EpisodeItem { id: ep_url, name: ep_name, duration: 0 });
            }
        }
        if !episodes.is_empty() {
            lines.push(PlayLine { name: line_name, episodes });
        }
    }

    Ok(MediaDetail {
        id: vod_id.to_string(),
        plugin_id: site.key.clone(),
        title: first.get("vod_name").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        cover: first.get("vod_pic").and_then(|v| v.as_str()).unwrap_or("").to_string(),
        desc: first
            .get("vod_content")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .replace("<p>", "")
            .replace("</p>", ""),
        tags: first
            .get("vod_class")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .split(',')
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .collect(),
        actors: first
            .get("vod_actor")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .split(',')
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .collect(),
        lines,
        chapters: Vec::new(),
        ..Default::default()
    })
}

fn extract_maccms_items(resp: &Value, plugin_id: &str) -> Vec<MediaItem> {
    let mut out = Vec::new();
    if let Some(list) = resp.get("list").and_then(|v| v.as_array()) {
        for x in list {
            let id = val_to_string(x.get("vod_id"));
            let title = val_to_string(x.get("vod_name"));
            if id.is_empty() || title.is_empty() {
                continue;
            }
            let raw_cover = val_to_string(x.get("vod_pic"));
            let cover = if raw_cover.starts_with("//") {
                format!("https:{}", raw_cover)
            } else {
                raw_cover
            };
            let score_s = val_to_string(x.get("vod_score"));
            let year_s = val_to_string(x.get("vod_year"));
            out.push(MediaItem {
                id,
                plugin_id: plugin_id.to_string(),
                title,
                cover,
                remarks: val_to_string(x.get("vod_remarks")),
                score: if score_s.is_empty() { None } else { Some(score_s) },
                year: if year_s.is_empty() { None } else { Some(year_s) },
                tags: x
                    .get("vod_class")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .split(',')
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty())
                    .collect(),
                actors: Vec::new(),
                badges: Vec::new(),
                kind: Some(PluginType::Video),
                ..Default::default()
            });
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalize_strips_transient_maccms_params() {
        assert_eq!(
            normalize_maccms_api("https://cms.example.com/api.php/provide/vod/?ac=list&t=1&pg=2#frag"),
            "https://cms.example.com/api.php/provide/vod/"
        );
        assert_eq!(
            normalize_maccms_api("https://cms.example.com/api.php/provide/vod/?at=json&ac=detail&wd=abc"),
            "https://cms.example.com/api.php/provide/vod/?at=json"
        );
    }

    #[test]
    fn parse_maccms_classes_builds_parent_children_map() {
        let resp = json!({
            "class": [
                {"type_id": 1, "type_pid": 0, "type_name": "电影"},
                {"type_id": 2, "type_pid": 0, "type_name": "电视剧"},
                {"type_id": 6, "type_pid": 1, "type_name": "动作片"},
                {"type_id": 7, "type_pid": 1, "type_name": "喜剧片"},
                {"type_id": 13, "type_pid": 2, "type_name": "国产剧"}
            ]
        });
        let (cats, children) = parse_maccms_classes(&resp);
        assert_eq!(cats.len(), 5);
        assert_eq!(children.get("1"), Some(&vec!["6".to_string(), "7".to_string()]));
        assert_eq!(children.get("2"), Some(&vec!["13".to_string()]));
        assert!(!children.contains_key("0"));
    }

    #[test]
    fn parse_pagecount_handles_int_and_string() {
        assert_eq!(parse_pagecount(&json!({"pagecount": 42})), 42);
        assert_eq!(parse_pagecount(&json!({"pagecount": "128"})), 128);
        assert_eq!(parse_pagecount(&json!({})), 1);
    }

    #[test]
    fn parse_maccms_xml_parses_classes_and_videos() {
        let xml = r#"<rss version="5.1"><list page="1" pagecount="9"><video><id>101</id><name><![CDATA[测试剧]]></name><pic>https://img.example/a.jpg</pic><note>全12集</note><type>国产剧</type></video></list><class><ty id="1" pid="0">电影</ty><ty id="6" pid="1">动作片</ty></class></rss>"#;
        let v = parse_maccms_xml(xml).expect("valid xml");
        assert_eq!(parse_pagecount(&v), 9);
        let (cats, children) = parse_maccms_classes(&v);
        assert_eq!(cats.len(), 2);
        assert_eq!(children.get("1"), Some(&vec!["6".to_string()]));
        let items = extract_maccms_items(&v, "cms_test");
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].id, "101");
        assert_eq!(items[0].title, "测试剧");
    }
}

/// Probes an IPTV stream URL latency via HEAD/GET connect timing.
pub async fn probe_stream_latency(url: &str) -> Option<u64> {
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(5))
        .build()
        .ok()?;
    let t0 = std::time::Instant::now();
    let resp = client.head(url).send().await.ok()?;
    if resp.status().is_success() || resp.status().as_u16() == 405 {
        Some(t0.elapsed().as_millis() as u64)
    } else {
        None
    }
}
