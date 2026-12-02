use crate::models::{
    CategoryDef, EpisodeItem, HomeResult, MacCmsSite, MediaDetail, MediaItem, PageResult, PlayLine,
    PluginType, TvChannel,
};
use crate::security::is_blocked_private_host;
use regex::Regex;
use serde_json::Value;
use url::Url;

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
            let api = s.get("api").and_then(|v| v.as_str()).unwrap_or("").trim();
            let Ok(u) = Url::parse(api) else { continue };
            if u.scheme() != "https" || is_blocked_private_host(u.host_str().unwrap_or("")) {
                continue;
            }
            if !seen_apis.insert(api.to_string()) {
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
                api: api.to_string(),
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
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(15))
        .build()
        .map_err(|e| e.to_string())?;
    let cat_resp: Value = client
        .get(&site.api)
        .query(&[("ac", "list")])
        .send()
        .await
        .map_err(|e| e.to_string())?
        .json()
        .await
        .map_err(|e| e.to_string())?;

    let mut categories = Vec::new();
    if let Some(cls) = cat_resp.get("class").and_then(|v| v.as_array()) {
        for c in cls {
            let id = c.get("type_id").map(|v| v.to_string().trim_matches('"').to_string()).unwrap_or_default();
            let name = c.get("type_name").and_then(|v| v.as_str()).unwrap_or("").to_string();
            if !id.is_empty() && !name.is_empty() {
                categories.push(CategoryDef { id, name, is_rank: false, group: None, is_home: false });
            }
        }
    }

    let list_resp: Value = client
        .get(&site.api)
        .query(&[("ac", "detail"), ("pg", "1")])
        .send()
        .await
        .map_err(|e| e.to_string())?
        .json()
        .await
        .map_err(|e| e.to_string())?;
    let items = extract_maccms_items(&list_resp, &site.key);
    Ok(HomeResult { categories, items })
}

pub async fn maccms_category(site: &MacCmsSite, type_id: &str, page: i32) -> Result<PageResult, String> {
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(15))
        .build()
        .map_err(|e| e.to_string())?;
    let resp: Value = client
        .get(&site.api)
        .query(&[("ac", "detail"), ("t", type_id), ("pg", &page.to_string())])
        .send()
        .await
        .map_err(|e| e.to_string())?
        .json()
        .await
        .map_err(|e| e.to_string())?;
    let items = extract_maccms_items(&resp, &site.key);
    let pagecount = resp.get("pagecount").and_then(|v| v.as_i64()).unwrap_or(1) as i32;
    Ok(PageResult {
        items,
        page,
        has_more: page < pagecount,
        next_offset: None,
        session_id: None,
        next_cursor: None,
    })
}

pub async fn maccms_search(site: &MacCmsSite, keyword: &str, page: i32) -> Result<PageResult, String> {
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(15))
        .build()
        .map_err(|e| e.to_string())?;
    let resp: Value = client
        .get(&site.api)
        .query(&[("ac", "detail"), ("wd", keyword), ("pg", &page.to_string())])
        .send()
        .await
        .map_err(|e| e.to_string())?
        .json()
        .await
        .map_err(|e| e.to_string())?;
    let items = extract_maccms_items(&resp, &site.key);
    let pagecount = resp.get("pagecount").and_then(|v| v.as_i64()).unwrap_or(1) as i32;
    Ok(PageResult {
        items,
        page,
        has_more: page < pagecount,
        next_offset: None,
        session_id: None,
        next_cursor: None,
    })
}

pub async fn maccms_detail(site: &MacCmsSite, vod_id: &str) -> Result<MediaDetail, String> {
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(15))
        .build()
        .map_err(|e| e.to_string())?;
    let resp: Value = client
        .get(&site.api)
        .query(&[("ac", "detail"), ("ids", vod_id)])
        .send()
        .await
        .map_err(|e| e.to_string())?
        .json()
        .await
        .map_err(|e| e.to_string())?;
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
            let id = x.get("vod_id").map(|v| v.to_string().trim_matches('"').to_string()).unwrap_or_default();
            let title = x.get("vod_name").and_then(|v| v.as_str()).unwrap_or("").to_string();
            if id.is_empty() || title.is_empty() {
                continue;
            }
            out.push(MediaItem {
                id,
                plugin_id: plugin_id.to_string(),
                title,
                cover: x.get("vod_pic").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                remarks: x.get("vod_remarks").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                score: x.get("vod_score").and_then(|v| v.as_str()).map(|s| s.to_string()),
                year: x.get("vod_year").and_then(|v| v.as_str()).map(|s| s.to_string()),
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
