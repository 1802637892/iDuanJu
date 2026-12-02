use crate::cenc::{decrypt_cenc_mp4, descramble_stripes, strip_fake_ts_header};
use crate::crypto_host::{aes_crypt, decode_bytes};
use crate::security::is_safe_playback_url;
use axum::{
    body::Body,
    extract::{Path, Query, State},
    http::{header, HeaderMap, HeaderName, HeaderValue, StatusCode},
    response::Response,
    routing::get,
    Router,
};
use bytes::Bytes;
use flate2::read::{DeflateDecoder, ZlibDecoder};
use futures_util::StreamExt;
use parking_lot::RwLock;
use serde::Deserialize;
use std::collections::{HashMap, HashSet};
use std::io::Read;
use std::sync::Arc;
use tokio::net::TcpListener;
use tokio::sync::{broadcast, Semaphore};
use url::Url;

const HEAD_PREFETCH_BYTES: usize = 4 * 1024 * 1024;
const FULL_SMALL_MP4_CAP: usize = 12 * 1024 * 1024;
const IMAGE_CACHE_MAX_BYTES: usize = 96 * 1024 * 1024;
const IMAGE_CACHE_MAX_ITEMS: usize = 180;
const IMAGE_CACHE_SINGLE_CAP: usize = 16 * 1024 * 1024;
const IMAGE_PREFETCH_CONCURRENCY: usize = 4;

#[derive(Debug, Clone)]
struct CachedImage {
    content_type: String,
    bytes: Bytes,
    last_access: u64,
}

#[derive(Default)]
struct ImageCacheState {
    entries: HashMap<String, CachedImage>,
    total_bytes: usize,
    seq: u64,
}

impl ImageCacheState {
    fn contains(&self, token: &str) -> bool {
        self.entries.contains_key(token)
    }

    fn get(&mut self, token: &str) -> Option<(String, Bytes)> {
        self.seq = self.seq.wrapping_add(1);
        let seq = self.seq;
        let entry = self.entries.get_mut(token)?;
        entry.last_access = seq;
        Some((entry.content_type.clone(), entry.bytes.clone()))
    }

    fn insert(&mut self, token: String, content_type: String, bytes: Bytes) {
        let len = bytes.len();
        if len == 0 || len > IMAGE_CACHE_SINGLE_CAP {
            return;
        }
        if let Some(prev) = self.entries.remove(&token) {
            self.total_bytes = self.total_bytes.saturating_sub(prev.bytes.len());
        }
        while !self.entries.is_empty()
            && (self.entries.len() >= IMAGE_CACHE_MAX_ITEMS
                || self.total_bytes + len > IMAGE_CACHE_MAX_BYTES)
        {
            let oldest_key = self
                .entries
                .iter()
                .min_by_key(|(_, v)| v.last_access)
                .map(|(k, _)| k.clone());
            let Some(k) = oldest_key else { break };
            if let Some(removed) = self.entries.remove(&k) {
                self.total_bytes = self.total_bytes.saturating_sub(removed.bytes.len());
            }
        }
        self.seq = self.seq.wrapping_add(1);
        self.total_bytes += len;
        self.entries.insert(
            token,
            CachedImage {
                content_type,
                bytes,
                last_access: self.seq,
            },
        );
    }
}

type ImageFetchResult = Result<(String, Bytes), String>;

struct ImageInFlightGuard {
    map: Arc<RwLock<HashMap<String, broadcast::Sender<ImageFetchResult>>>>,
    token: String,
}

impl Drop for ImageInFlightGuard {
    fn drop(&mut self) {
        self.map.write().remove(&self.token);
    }
}

#[derive(Debug, Clone)]
struct PrefetchedHead {
    bytes: Arc<Vec<u8>>,
    total_len: Option<u64>,
    content_type: String,
    is_complete: bool,
}

#[derive(Debug, Clone, Default)]
pub struct ProxyTicket {
    pub url: String,
    pub headers: HashMap<String, String>,
    pub format: String,
    pub cenc_key: Option<String>,
    pub strip_fake_header: bool,
    pub hls_key_override: Option<String>,
    pub hls_key_bytes: Option<Vec<u8>>,
    pub inline_manifest: Option<String>,
    pub image_transform: Option<serde_json::Value>,
}

#[derive(Clone)]
pub struct ProxyServer {
    pub port: u16,
    tickets: Arc<RwLock<HashMap<String, ProxyTicket>>>,
    image_dedup: Arc<RwLock<HashMap<String, String>>>,
    image_cache: Arc<RwLock<ImageCacheState>>,
    image_in_flight: Arc<RwLock<HashMap<String, broadcast::Sender<ImageFetchResult>>>>,
    image_prefetch_sem: Arc<Semaphore>,
    cenc_cache: Arc<RwLock<HashMap<String, Arc<Vec<u8>>>>>,
    hls_cache: Arc<RwLock<HashMap<String, String>>>,
    seg_cache: Arc<RwLock<HashMap<String, (String, Bytes)>>>,
    head_cache: Arc<RwLock<HashMap<String, PrefetchedHead>>>,
    in_flight: Arc<RwLock<HashSet<String>>>,
    client: reqwest::Client,
}

impl ProxyServer {
    pub async fn start() -> Result<Self, String> {
        let listener = TcpListener::bind("127.0.0.1:0")
            .await
            .map_err(|e| format!("本地代理绑定端口失败：{}", e))?;
        let port = listener
            .local_addr()
            .map_err(|e| e.to_string())?
            .port();

        // Use connect_timeout + read_timeout instead of total request timeout so long video streams never drop at 30s!
        let client = reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::limited(8))
            .connect_timeout(std::time::Duration::from_secs(12))
            .read_timeout(std::time::Duration::from_secs(25))
            .build()
            .map_err(|e| e.to_string())?;

        let server = Self {
            port,
            tickets: Arc::new(RwLock::new(HashMap::new())),
            image_dedup: Arc::new(RwLock::new(HashMap::new())),
            image_cache: Arc::new(RwLock::new(ImageCacheState::default())),
            image_in_flight: Arc::new(RwLock::new(HashMap::new())),
            image_prefetch_sem: Arc::new(Semaphore::new(IMAGE_PREFETCH_CONCURRENCY)),
            cenc_cache: Arc::new(RwLock::new(HashMap::new())),
            hls_cache: Arc::new(RwLock::new(HashMap::new())),
            seg_cache: Arc::new(RwLock::new(HashMap::new())),
            head_cache: Arc::new(RwLock::new(HashMap::new())),
            in_flight: Arc::new(RwLock::new(HashSet::new())),
            client,
        };

        let app = Router::new()
            .route("/stream/{token}", get(handle_stream).head(handle_stream))
            .route("/seg/{token}", get(handle_segment).head(handle_segment))
            .route("/key/{token}", get(handle_key))
            .route("/image/{token}", get(handle_image))
            .route("/health", get(|| async { "ok" }))
            .with_state(server.clone());

        tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });

        Ok(server)
    }

    pub fn register_stream(&self, ticket: ProxyTicket) -> String {
        let token = uuid::Uuid::new_v4().simple().to_string();
        let mut map = self.tickets.write();
        if map.len() > 256 {
            let keys: Vec<String> = map.keys().take(64).cloned().collect();
            for k in keys {
                map.remove(&k);
            }
        }
        let is_hls = ticket.format.eq_ignore_ascii_case("hls")
            || ticket.inline_manifest.is_some()
            || ticket.hls_key_bytes.is_some()
            || ticket.url.to_ascii_lowercase().contains(".m3u8");
        let ext = if is_hls {
            ".m3u8"
        } else if ticket.cenc_key.as_ref().is_some_and(|k| !k.is_empty())
            || ticket.format.eq_ignore_ascii_case("mp4")
            || ticket.url.to_ascii_lowercase().contains(".mp4")
        {
            ".mp4"
        } else {
            ""
        };
        map.insert(token.clone(), ticket);
        format!("http://127.0.0.1:{}/stream/{}{}", self.port, token, ext)
    }

    pub fn register_image(&self, ticket: ProxyTicket) -> String {
        let dedup_key = format!(
            "{}|{:?}|{:?}",
            ticket.url, ticket.headers, ticket.image_transform
        );
        if let Some(existing_token) = self.image_dedup.read().get(&dedup_key).cloned() {
            if self.tickets.read().contains_key(&existing_token) {
                return format!("http://127.0.0.1:{}/image/{}", self.port, existing_token);
            }
        }
        let token = uuid::Uuid::new_v4().simple().to_string();
        let mut map = self.tickets.write();
        if map.len() > 8192 {
            let keys: Vec<String> = map.keys().take(512).cloned().collect();
            for k in keys {
                map.remove(&k);
            }
        }
        map.insert(token.clone(), ticket);
        drop(map);
        let mut dmap = self.image_dedup.write();
        if dmap.len() > 8192 {
            dmap.clear();
        }
        dmap.insert(dedup_key, token.clone());
        format!("http://127.0.0.1:{}/image/{}", self.port, token)
    }

    pub fn original_url_for_proxied(&self, proxied: &str) -> Option<String> {
        let token = extract_image_token(proxied)?;
        self.tickets.read().get(&token).map(|t| t.url.clone())
    }

    pub fn clear_prefetch_caches(&self) {
        self.cenc_cache.write().clear();
        self.hls_cache.write().clear();
        self.seg_cache.write().clear();
        self.head_cache.write().clear();
    }

    /// Background concurrent comic image prefetch into the bounded Rust LRU byte cache.
    /// Deduplicates already-cached and in-flight tokens and caps upstream concurrency.
    pub fn prefetch_images(&self, urls: Vec<String>) -> usize {
        let mut queued = 0usize;
        for raw in urls.into_iter().take(16) {
            let Some(token) = extract_image_token(&raw) else {
                continue;
            };
            if self.image_cache.read().contains(&token)
                || self.image_in_flight.read().contains_key(&token)
                || !self.tickets.read().contains_key(&token)
            {
                continue;
            }
            let srv = self.clone();
            queued += 1;
            tokio::spawn(async move {
                let Ok(_permit) = srv.image_prefetch_sem.clone().acquire_owned().await else {
                    return;
                };
                if srv.image_cache.read().contains(&token) {
                    return;
                }
                let _ = srv.fetch_or_get_image(&token).await;
            });
        }
        queued
    }

    async fn fetch_or_get_image(
        &self,
        token: &str,
    ) -> Result<(String, Bytes, bool), (StatusCode, String)> {
        if let Some((ct, bytes)) = self.image_cache.write().get(token) {
            return Ok((ct, bytes, true));
        }
        let Some(ticket) = self.tickets.read().get(token).cloned() else {
            return Err((StatusCode::NOT_FOUND, "image token expired".to_string()));
        };

        let existing_rx = {
            let mut map = self.image_in_flight.write();
            if let Some(tx) = map.get(token) {
                Some(tx.subscribe())
            } else {
                let (tx, _) = broadcast::channel(1);
                map.insert(token.to_string(), tx);
                None
            }
        };

        if let Some(mut rx) = existing_rx {
            if let Some((ct, bytes)) = self.image_cache.write().get(token) {
                return Ok((ct, bytes, true));
            }
            return match rx.recv().await {
                Ok(Ok((ct, bytes))) => Ok((ct, bytes, true)),
                Ok(Err(msg)) => Err((StatusCode::BAD_GATEWAY, msg)),
                Err(_) => {
                    if let Some((ct, bytes)) = self.image_cache.write().get(token) {
                        Ok((ct, bytes, true))
                    } else {
                        Err((StatusCode::BAD_GATEWAY, "image prefetch interrupted".to_string()))
                    }
                }
            };
        }

        let _guard = ImageInFlightGuard {
            map: self.image_in_flight.clone(),
            token: token.to_string(),
        };

        let fetched: ImageFetchResult = async {
            let mut fetched = None;
            let mut last_error = String::new();
            for attempt in 0..3 {
                let req = apply_headers(self.client.get(&ticket.url), &ticket.headers, &HeaderMap::new());
                let resp = match req.send().await {
                    Ok(r) if r.status().is_success() => r,
                    Ok(r) => {
                        last_error = format!("upstream HTTP {}", r.status());
                        if attempt < 2 { continue; }
                        return Err(last_error);
                    }
                    Err(e) => {
                        last_error = e.to_string();
                        if attempt < 2 { continue; }
                        return Err(last_error);
                    }
                };
                if let Some(len) = resp.content_length() {
                    if len > 25 * 1024 * 1024 {
                        return Err("image exceeds 25MB limit".to_string());
                    }
                }
                let ct = resp
                    .headers()
                    .get(header::CONTENT_TYPE)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("image/jpeg")
                    .to_string();
                let data = match resp.bytes().await {
                    Ok(b) => b.to_vec(),
                    Err(e) => {
                        last_error = e.to_string();
                        if attempt < 2 { continue; }
                        return Err(last_error);
                    }
                };
                let head = String::from_utf8_lossy(&data[..data.len().min(64)]).to_ascii_lowercase();
                let challenge = ct.to_ascii_lowercase().contains("text/html")
                    || head.contains("<!doctype")
                    || head.contains("<html");
                if challenge {
                    last_error = "image upstream returned HTML challenge".to_string();
                    if attempt < 2 { continue; }
                    return Err(last_error);
                }
                fetched = Some((ct, data));
                break;
            }
            let (mut ct, mut data) = fetched.ok_or_else(|| {
                if last_error.is_empty() { "image load failed".to_string() } else { last_error }
            })?;
            if data.len() > 25 * 1024 * 1024 {
                return Err("image exceeds 25MB limit".to_string());
            }
            if let Some(ref tf) = ticket.image_transform {
                let kind = tf.get("type").and_then(|v| v.as_str()).unwrap_or("");
                if kind == "stripes" {
                    let segs = tf.get("segments").and_then(|v| v.as_u64()).unwrap_or(10) as u32;
                    if let Ok(fixed) = descramble_stripes(&data, segs) {
                        data = fixed;
                        ct = "image/jpeg".to_string();
                    }
                } else if kind == "aes" {
                    let mode = tf.get("mode").and_then(|v| v.as_str()).unwrap_or("cbc");
                    let k_str = tf.get("key").and_then(|v| v.as_str()).unwrap_or("");
                    let iv_str = tf.get("iv").and_then(|v| v.as_str());
                    let key_enc = tf
                        .get("keyEncoding")
                        .and_then(|v| v.as_str())
                        .unwrap_or("utf8");
                    let data_enc = tf.get("encoding").and_then(|v| v.as_str()).unwrap_or("raw");
                    let padding = tf.get("padding").and_then(|v| v.as_str()).unwrap_or("pkcs7") != "none";
                    let input_bytes = if data_enc == "base64" {
                        decode_bytes(&String::from_utf8_lossy(&data), Some("base64")).unwrap_or(data.clone())
                    } else {
                        data.clone()
                    };
                    if let Ok(key) = decode_bytes(k_str, Some(key_enc)) {
                        let iv = iv_str.and_then(|s| decode_bytes(s, Some(key_enc)).ok());
                        if let Ok(dec) = aes_crypt(false, mode, &key, iv.as_deref(), &input_bytes, padding) {
                            data = dec;
                        }
                    }
                } else if kind == "xor" {
                    let key = tf.get("key").and_then(|v| v.as_str()).unwrap_or("").as_bytes();
                    let cap = tf.get("maxBytes").and_then(|v| v.as_u64()).map(|n| n as usize);
                    apply_xor_transform(&mut data, key, cap);
                }
            } else {
                // Legacy CoverCrypto fallback for older plugins that omit explicit coverTransform
                let lower_u = ticket.url.to_ascii_lowercase();
                if lower_u.contains("lkkwip.cn") || (lower_u.contains("/cf") && lower_u.contains("/image/")) {
                    apply_xor_transform(&mut data, b"2019ysapp7527", Some(100));
                }
            }
            Ok((ct, Bytes::from(data)))
        }
        .await;

        if let Ok((ref ct, ref bytes)) = fetched {
            self.image_cache
                .write()
                .insert(token.to_string(), ct.clone(), bytes.clone());
        }
        if let Some(tx) = self.image_in_flight.write().remove(token) {
            let _ = tx.send(fetched.clone());
        }
        match fetched {
            Ok((ct, bytes)) => Ok((ct, bytes, false)),
            Err(msg) => Err((StatusCode::BAD_GATEWAY, msg)),
        }
    }

    /// Background pre-buffering for upcoming episodes (CENC MP4 full decrypt, HLS playlist + first 3 segments,
    /// or first 4MB head of direct MP4) so episode switching on Windows & macOS is instant.
    pub async fn prefetch_stream(&self, url_or_token: &str) {
        let Some(token) = extract_stream_token(url_or_token) else {
            return;
        };
        let Some(ticket) = self.tickets.read().get(&token).cloned() else {
            return;
        };
        {
            let mut guard = self.in_flight.write();
            if !guard.insert(token.clone()) {
                return;
            }
        }
        let srv = self.clone();
        let tok_cleanup = token.clone();
        let _ = async move {
            let effective_hls_key = if ticket.hls_key_bytes.is_some() {
                Some(format!("http://127.0.0.1:{}/key/{}", srv.port, token))
            } else {
                ticket.hls_key_override.clone()
            };
            let is_hls = ticket.format.eq_ignore_ascii_case("hls")
                || ticket.inline_manifest.is_some()
                || ticket.hls_key_bytes.is_some()
                || ticket.url.to_ascii_lowercase().contains(".m3u8");

            // 1) HLS pre-buffer: playlist + first 3 segments
            if is_hls {
                let cached_hls = { srv.hls_cache.read().get(&token).cloned() };
                let rewritten = if let Some(cached) = cached_hls {
                    cached
                } else if let Some(ref inline) = ticket.inline_manifest {
                    if let Ok(base_url) = Url::parse(&ticket.url) {
                        let rw = rewrite_m3u8(inline, &base_url, srv.port, &token, effective_hls_key.as_deref());
                        insert_bounded(&srv.hls_cache, 16, token.clone(), rw.clone());
                        rw
                    } else {
                        return;
                    }
                } else {
                    let req = apply_headers(srv.client.get(&ticket.url), &ticket.headers, &HeaderMap::new());
                    let Ok(resp) = req.send().await else { return };
                    if !resp.status().is_success() {
                        return;
                    }
                    let final_url = resp.url().clone();
                    let Ok(raw) = resp.bytes().await else { return };
                    let decoded = if is_png(&raw) {
                        unwrap_roud_png(&raw, 32 << 20)
                    } else {
                        raw.to_vec()
                    };
                    let text = String::from_utf8_lossy(&decoded);
                    let rw = rewrite_m3u8(&text, &final_url, srv.port, &token, effective_hls_key.as_deref());
                    insert_bounded(&srv.hls_cache, 16, token.clone(), rw.clone());
                    rw
                };

                // Prefetch first 3 media segments into seg_cache
                let seg_urls: Vec<String> = rewritten
                    .lines()
                    .filter(|l| l.contains("/seg/") && l.contains("?u="))
                    .filter_map(|l| {
                        let idx = l.find("?u=")?;
                        let encoded = &l[idx + 3..];
                        url::form_urlencoded::parse(format!("u={}", encoded).as_bytes())
                            .next()
                            .map(|(_, v)| v.into_owned())
                    })
                    .take(3)
                    .collect();

                for su in seg_urls {
                    if !is_safe_playback_url(&su, false) {
                        continue;
                    }
                    let cache_key = format!("{}|{}", token, su);
                    if srv.seg_cache.read().contains_key(&cache_key) {
                        continue;
                    }
                    let req = apply_headers(srv.client.get(&su), &ticket.headers, &HeaderMap::new());
                    let Ok(resp) = req.send().await else { continue };
                    if !resp.status().is_success() {
                        continue;
                    }
                    let ct = resp
                        .headers()
                        .get(header::CONTENT_TYPE)
                        .and_then(|v| v.to_str().ok())
                        .unwrap_or("video/mp2t")
                        .to_string();
                    let Ok(raw) = resp.bytes().await else { continue };
                    if raw.len() > 16 * 1024 * 1024 {
                        continue;
                    }
                    let lower_u = su.to_ascii_lowercase();
                    let might_transform = lower_u.contains(".png")
                        || ct.to_ascii_lowercase().contains("png")
                        || ticket.strip_fake_header;
                    let (final_ct, final_bytes) = if might_transform {
                        let unwrapped = if is_png(&raw) {
                            unwrap_roud_png(&raw, 32 << 20)
                        } else {
                            raw.to_vec()
                        };
                        let body = if ticket.strip_fake_header {
                            strip_fake_ts_header(&unwrapped).to_vec()
                        } else {
                            unwrapped
                        };
                        ("video/mp2t".to_string(), Bytes::from(body))
                    } else {
                        (ct, raw)
                    };
                    insert_bounded(&srv.seg_cache, 36, cache_key, (final_ct, final_bytes));
                }
                return;
            }

            // 2) CENC-CTR MP4 pre-buffer: fetch + decrypt full short drama episode
            if let Some(ref key_hex) = ticket.cenc_key {
                if !key_hex.is_empty() {
                    if srv.cenc_cache.read().contains_key(&token) {
                        return;
                    }
                    let req = apply_headers(srv.client.get(&ticket.url), &ticket.headers, &HeaderMap::new());
                    let Ok(resp) = req.send().await else { return };
                    if !resp.status().is_success() {
                        return;
                    }
                    let Ok(raw) = resp.bytes().await else { return };
                    let mut data = raw.to_vec();
                    if decrypt_cenc_mp4(&mut data, key_hex).is_ok() {
                        insert_bounded(&srv.cenc_cache, 6, token.clone(), Arc::new(data));
                    }
                    return;
                }
            }

            // 3) Direct MP4/FLV pre-buffer: fetch first 4MB via Range request
            if srv.head_cache.read().contains_key(&token) {
                return;
            }
            let mut req = apply_headers(srv.client.get(&ticket.url), &ticket.headers, &HeaderMap::new());
            req = req.header(header::RANGE, format!("bytes=0-{}", HEAD_PREFETCH_BYTES - 1));
            let Ok(resp) = req.send().await else { return };
            let status = resp.status();
            if !status.is_success() {
                return;
            }
            let ct = resp
                .headers()
                .get(header::CONTENT_TYPE)
                .and_then(|v| v.to_str().ok())
                .unwrap_or("video/mp4")
                .to_string();
            let ct_low = ct.to_ascii_lowercase();
            // Do NOT cache an HLS playlist served from an extensionless URL inside MP4 head_cache!
            if ct_low.contains("mpegurl") || ct_low.starts_with("text/") {
                return;
            }
            let total_len = parse_content_range_total(resp.headers()).or_else(|| {
                if status == reqwest::StatusCode::OK {
                    resp.headers()
                        .get(header::CONTENT_LENGTH)
                        .and_then(|v| v.to_str().ok())
                        .and_then(|s| s.parse::<u64>().ok())
                } else {
                    None
                }
            });
            // If server ignored Range (200 OK) on a huge file > 12MB, read only first 4MB then drop stream
            let mut buf = Vec::with_capacity(HEAD_PREFETCH_BYTES.min(total_len.unwrap_or(HEAD_PREFETCH_BYTES as u64) as usize));
            let mut stream = resp.bytes_stream();
            let cap = if status == reqwest::StatusCode::OK && total_len.is_some_and(|t| (t as usize) <= FULL_SMALL_MP4_CAP) {
                FULL_SMALL_MP4_CAP
            } else {
                HEAD_PREFETCH_BYTES
            };
            let mut truncated = false;
            while let Some(chunk) = stream.next().await {
                let Ok(b) = chunk else { return };
                if buf.len() + b.len() > cap {
                    let take = cap.saturating_sub(buf.len());
                    buf.extend_from_slice(&b[..take]);
                    truncated = true;
                    break;
                }
                buf.extend_from_slice(&b);
            }
            if buf.is_empty() {
                return;
            }
            let is_complete = !truncated
                && (status == reqwest::StatusCode::OK
                    || total_len.is_some_and(|t| buf.len() as u64 >= t));
            insert_bounded(
                &srv.head_cache,
                10,
                token.clone(),
                PrefetchedHead {
                    bytes: Arc::new(buf),
                    total_len,
                    content_type: ct,
                    is_complete,
                },
            );
        }
        .await;
        self.in_flight.write().remove(&tok_cleanup);
    }
}

fn extract_image_token(url_or_token: &str) -> Option<String> {
    let trimmed = url_or_token.trim();
    if trimmed.is_empty() {
        return None;
    }
    let raw = if let Some(idx) = trimmed.find("/image/") {
        &trimmed[idx + 7..]
    } else if !trimmed.contains("://") && !trimmed.contains('/') {
        trimmed
    } else {
        return None;
    };
    let clean = raw.split(['?', '#', '/']).next().unwrap_or("").trim();
    if clean.is_empty() {
        None
    } else {
        Some(clean.to_string())
    }
}

fn extract_stream_token(url_or_token: &str) -> Option<String> {
    let trimmed = url_or_token.trim();
    if trimmed.is_empty() {
        return None;
    }
    let raw = if let Some(idx) = trimmed.find("/stream/") {
        &trimmed[idx + 8..]
    } else {
        trimmed
    };
    let clean = raw
        .split(['?', '#', '/'])
        .next()
        .unwrap_or("")
        .split('.')
        .next()
        .unwrap_or("")
        .trim();
    if clean.is_empty() {
        None
    } else {
        Some(clean.to_string())
    }
}

fn parse_content_range_total(headers: &HeaderMap) -> Option<u64> {
    let cr = headers.get(header::CONTENT_RANGE)?.to_str().ok()?;
    let slash = cr.rfind('/')?;
    cr[slash + 1..].trim().parse::<u64>().ok()
}

fn insert_bounded<V>(cache: &RwLock<HashMap<String, V>>, max_entries: usize, key: String, val: V) {
    let mut map = cache.write();
    if map.len() >= max_entries {
        let drop_n = (max_entries / 3).max(1);
        let keys: Vec<String> = map.keys().take(drop_n).cloned().collect();
        for k in keys {
            map.remove(&k);
        }
    }
    map.insert(key, val);
}

#[derive(Deserialize)]
struct SegQuery {
    u: String,
    #[serde(default)]
    pl: Option<u8>,
}

const DEFAULT_BROWSER_UA: &str =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

fn apply_headers(
    mut req: reqwest::RequestBuilder,
    headers: &HashMap<String, String>,
    incoming: &HeaderMap,
) -> reqwest::RequestBuilder {
    let mut has_ua = false;
    for (k, v) in headers {
        if k.eq_ignore_ascii_case("host") {
            continue;
        }
        if k.eq_ignore_ascii_case("user-agent") {
            has_ua = true;
        }
        if let (Ok(hn), Ok(hv)) = (
            HeaderName::from_bytes(k.as_bytes()),
            HeaderValue::from_str(v),
        ) {
            req = req.header(hn, hv);
        }
    }
    if !has_ua {
        req = req.header(header::USER_AGENT, DEFAULT_BROWSER_UA);
    }
    if let Some(range) = incoming.get(header::RANGE) {
        req = req.header(header::RANGE, range.clone());
    }
    req
}

async fn handle_stream(
    State(srv): State<ProxyServer>,
    Path(raw_token): Path<String>,
    incoming: HeaderMap,
) -> Response {
    let token = raw_token
        .split('.')
        .next()
        .unwrap_or(&raw_token)
        .to_string();
    let Some(ticket) = srv.tickets.read().get(&token).cloned() else {
        return Response::builder()
            .status(StatusCode::NOT_FOUND)
            .body(Body::from("stream token expired"))
            .unwrap();
    };

    let effective_hls_key = if ticket.hls_key_bytes.is_some() {
        Some(format!("http://127.0.0.1:{}/key/{}", srv.port, token))
    } else {
        ticket.hls_key_override.clone()
    };

    // Case 0: Inline pre-resolved HLS manifest (avoids redundant upstream fetch)
    if let Some(ref inline) = ticket.inline_manifest {
        if let Ok(base_url) = Url::parse(&ticket.url) {
            let rewritten = rewrite_m3u8(
                inline,
                &base_url,
                srv.port,
                &token,
                effective_hls_key.as_deref(),
            );
            return Response::builder()
                .status(StatusCode::OK)
                .header(
                    header::CONTENT_TYPE,
                    "application/vnd.apple.mpegurl; charset=utf-8",
                )
                .body(Body::from(rewritten))
                .unwrap();
        }
    }

    // Case 1: HLS playlist rewriting (checked BEFORE CENC so HLS+AES-128 never hits MP4 CENC decrypt!)
    let is_hls = ticket.format.eq_ignore_ascii_case("hls")
        || ticket.hls_key_bytes.is_some()
        || ticket.url.to_ascii_lowercase().contains(".m3u8");
    if is_hls {
        let cached_hls = { srv.hls_cache.read().get(&token).cloned() };
        if let Some(cached) = cached_hls {
            return Response::builder()
                .status(StatusCode::OK)
                .header(
                    header::CONTENT_TYPE,
                    "application/vnd.apple.mpegurl; charset=utf-8",
                )
                .body(Body::from(cached))
                .unwrap();
        }
        let req = apply_headers(srv.client.get(&ticket.url), &ticket.headers, &HeaderMap::new());
        let resp = match req.send().await {
            Ok(r) if r.status().is_success() => r,
            Ok(r) => {
                return Response::builder()
                    .status(StatusCode::BAD_GATEWAY)
                    .body(Body::from(format!("upstream HTTP {}", r.status())))
                    .unwrap();
            }
            Err(e) => {
                return Response::builder()
                    .status(StatusCode::BAD_GATEWAY)
                    .body(Body::from(e.to_string()))
                    .unwrap();
            }
        };
        let final_url = resp.url().clone();
        let raw_bytes = match resp.bytes().await {
            Ok(b) => b.to_vec(),
            Err(e) => {
                return Response::builder()
                    .status(StatusCode::BAD_GATEWAY)
                    .body(Body::from(e.to_string()))
                    .unwrap();
            }
        };
        let decoded = if is_png(&raw_bytes) {
            unwrap_roud_png(&raw_bytes, 32 << 20)
        } else {
            raw_bytes
        };
        let text = String::from_utf8_lossy(&decoded);
        let rewritten = rewrite_m3u8(
            &text,
            &final_url,
            srv.port,
            &token,
            effective_hls_key.as_deref(),
        );
        insert_bounded(&srv.hls_cache, 16, token.clone(), rewritten.clone());
        return Response::builder()
            .status(StatusCode::OK)
            .header(
                header::CONTENT_TYPE,
                "application/vnd.apple.mpegurl; charset=utf-8",
            )
            .body(Body::from(rewritten))
            .unwrap();
    }

    // Case 2: CENC-CTR MP4 decryption (fetch once, cache clear bytes, serve Range requests)
    if let Some(ref key_hex) = ticket.cenc_key {
        if !key_hex.is_empty() {
            let cached_opt = { srv.cenc_cache.read().get(&token).cloned() };
            let clear = if let Some(cached) = cached_opt {
                cached
            } else {
                let req = apply_headers(srv.client.get(&ticket.url), &ticket.headers, &HeaderMap::new());
                let resp = match req.send().await {
                    Ok(r) if r.status().is_success() => r,
                    Ok(r) => {
                        return Response::builder()
                            .status(StatusCode::BAD_GATEWAY)
                            .body(Body::from(format!("upstream HTTP {}", r.status())))
                            .unwrap();
                    }
                    Err(e) => {
                        return Response::builder()
                            .status(StatusCode::BAD_GATEWAY)
                            .body(Body::from(e.to_string()))
                            .unwrap();
                    }
                };
                let mut data = match resp.bytes().await {
                    Ok(b) => b.to_vec(),
                    Err(e) => {
                        return Response::builder()
                            .status(StatusCode::BAD_GATEWAY)
                            .body(Body::from(e.to_string()))
                            .unwrap();
                    }
                };
                if let Err(e) = decrypt_cenc_mp4(&mut data, key_hex) {
                    return Response::builder()
                        .status(StatusCode::INTERNAL_SERVER_ERROR)
                        .body(Body::from(format!("CENC decrypt error: {}", e)))
                        .unwrap();
                }
                let arc = Arc::new(data);
                let mut cache = srv.cenc_cache.write();
                if cache.len() > 8 {
                    cache.clear();
                }
                cache.insert(token.clone(), arc.clone());
                arc
            };
            return serve_bytes_range(&clear, "video/mp4", &incoming);
        }
    }

    // Case 3: Direct streaming passthrough with RAM head pre-buffer cache + Range support
    let cached_head = { srv.head_cache.read().get(&token).cloned() };
    if let Some(head) = cached_head {
        if head.is_complete {
            return serve_bytes_range(&head.bytes, &head.content_type, &incoming);
        }
        let head_len = head.bytes.len() as u64;
        let range_spec = incoming
            .get(header::RANGE)
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.strip_prefix("bytes="));
        if let Some(spec) = range_spec {
            let mut parts = spec.split('-');
            let start = parts.next().and_then(|s| s.parse::<u64>().ok());
            let end = parts.next().and_then(|s| s.parse::<u64>().ok());
            if let (Some(s), Some(e)) = (start, end) {
                if s <= e && e < head_len {
                    let slice = Bytes::copy_from_slice(&head.bytes[s as usize..=e as usize]);
                    let mut b = Response::builder()
                        .status(StatusCode::PARTIAL_CONTENT)
                        .header(header::CONTENT_TYPE, &head.content_type)
                        .header(header::ACCEPT_RANGES, "bytes")
                        .header(header::CONTENT_LENGTH, slice.len().to_string());
                    if let Some(total) = head.total_len {
                        b = b.header(header::CONTENT_RANGE, format!("bytes {}-{}/{}", s, e, total));
                    }
                    return b.body(Body::from(slice)).unwrap();
                }
            } else if let (Some(s), None) = (start, end) {
                if s < head_len {
                    if let Some(total) = head.total_len {
                        if total > head_len {
                            let prefix = Bytes::copy_from_slice(&head.bytes[s as usize..]);
                            let tail_req = apply_headers(srv.client.get(&ticket.url), &ticket.headers, &HeaderMap::new())
                                .header(header::RANGE, format!("bytes={}-", head_len));
                            if let Ok(tail_resp) = tail_req.send().await {
                                if tail_resp.status() == reqwest::StatusCode::PARTIAL_CONTENT {
                                    let combined = futures_util::stream::once(async move {
                                        Ok::<Bytes, reqwest::Error>(prefix)
                                    })
                                    .chain(tail_resp.bytes_stream());
                                    return Response::builder()
                                        .status(StatusCode::PARTIAL_CONTENT)
                                        .header(header::CONTENT_TYPE, &head.content_type)
                                        .header(header::ACCEPT_RANGES, "bytes")
                                        .header(header::CONTENT_LENGTH, (total - s).to_string())
                                        .header(header::CONTENT_RANGE, format!("bytes {}-{}/{}", s, total - 1, total))
                                        .body(Body::from_stream(combined))
                                        .unwrap();
                                }
                            }
                        }
                    }
                }
            }
        } else if let Some(total) = head.total_len {
            if total > head_len {
                let prefix = Bytes::copy_from_slice(&head.bytes);
                let tail_req = apply_headers(srv.client.get(&ticket.url), &ticket.headers, &HeaderMap::new())
                    .header(header::RANGE, format!("bytes={}-", head_len));
                if let Ok(tail_resp) = tail_req.send().await {
                    if tail_resp.status() == reqwest::StatusCode::PARTIAL_CONTENT {
                        let combined = futures_util::stream::once(async move {
                            Ok::<Bytes, reqwest::Error>(prefix)
                        })
                        .chain(tail_resp.bytes_stream());
                        return Response::builder()
                            .status(StatusCode::OK)
                            .header(header::CONTENT_TYPE, &head.content_type)
                            .header(header::ACCEPT_RANGES, "bytes")
                            .header(header::CONTENT_LENGTH, total.to_string())
                            .body(Body::from_stream(combined))
                            .unwrap();
                    }
                }
            }
        }
    }

    let req = apply_headers(srv.client.get(&ticket.url), &ticket.headers, &incoming);
    match req.send().await {
        Ok(resp) => {
            let ct_low = resp
                .headers()
                .get(header::CONTENT_TYPE)
                .and_then(|v| v.to_str().ok())
                .unwrap_or("")
                .to_ascii_lowercase();
            // Auto-detect HLS playlists served from extensionless URLs (e.g. SOOP / dynamic CDN gateways)
            if ct_low.contains("mpegurl") {
                let final_url = resp.url().clone();
                let raw_bytes = match resp.bytes().await {
                    Ok(b) => b,
                    Err(e) => {
                        return Response::builder()
                            .status(StatusCode::BAD_GATEWAY)
                            .body(Body::from(e.to_string()))
                            .unwrap();
                    }
                };
                let decoded = if is_png(&raw_bytes) {
                    unwrap_roud_png(&raw_bytes, 32 << 20)
                } else {
                    raw_bytes.to_vec()
                };
                let text = String::from_utf8_lossy(&decoded);
                if text.contains("#EXTM3U") {
                    let rewritten = rewrite_m3u8(
                        &text,
                        &final_url,
                        srv.port,
                        &token,
                        effective_hls_key.as_deref(),
                    );
                    return Response::builder()
                        .status(StatusCode::OK)
                        .header(
                            header::CONTENT_TYPE,
                            "application/vnd.apple.mpegurl; charset=utf-8",
                        )
                        .body(Body::from(rewritten))
                        .unwrap();
                }
                return Response::builder()
                    .status(StatusCode::OK)
                    .header(header::CONTENT_TYPE, ct_low)
                    .body(Body::from(decoded))
                    .unwrap();
            }
            let status = StatusCode::from_u16(resp.status().as_u16()).unwrap_or(StatusCode::OK);
            let mut builder = Response::builder().status(status);
            for key in [
                header::CONTENT_TYPE,
                header::CONTENT_LENGTH,
                header::CONTENT_RANGE,
                header::ACCEPT_RANGES,
            ] {
                if let Some(val) = resp.headers().get(&key) {
                    builder = builder.header(key, val.clone());
                }
            }
            let stream = resp.bytes_stream();
            builder.body(Body::from_stream(stream)).unwrap()
        }
        Err(e) => Response::builder()
            .status(StatusCode::BAD_GATEWAY)
            .body(Body::from(e.to_string()))
            .unwrap(),
    }
}

async fn handle_key(
    State(srv): State<ProxyServer>,
    Path(token): Path<String>,
) -> Response {
    let key = {
        srv.tickets
            .read()
            .get(&token)
            .and_then(|t| t.hls_key_bytes.clone())
    };
    let Some(bytes) = key else {
        return Response::builder()
            .status(StatusCode::NOT_FOUND)
            .body(Body::from("hls key not found"))
            .unwrap();
    };
    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, "application/octet-stream")
        .header(header::CONTENT_LENGTH, bytes.len().to_string())
        .body(Body::from(bytes))
        .unwrap()
}

async fn handle_segment(
    State(srv): State<ProxyServer>,
    Path(token): Path<String>,
    Query(q): Query<SegQuery>,
    incoming: HeaderMap,
) -> Response {
    let Some(ticket) = srv.tickets.read().get(&token).cloned() else {
        return Response::builder()
            .status(StatusCode::NOT_FOUND)
            .body(Body::from("segment token expired"))
            .unwrap();
    };
    if !is_safe_playback_url(&q.u, false) {
        return Response::builder()
            .status(StatusCode::FORBIDDEN)
            .body(Body::from("blocked non-public segment target"))
            .unwrap();
    }
    let seg_cache_key = format!("{}|{}", token, q.u);
    if incoming.get(header::RANGE).is_none() {
        let cached_seg = { srv.seg_cache.read().get(&seg_cache_key).cloned() };
        if let Some((cached_ct, cached_bytes)) = cached_seg {
            return Response::builder()
                .status(StatusCode::OK)
                .header(header::CONTENT_TYPE, cached_ct)
                .header(header::CONTENT_LENGTH, cached_bytes.len().to_string())
                .body(Body::from(cached_bytes))
                .unwrap();
        }
    }
    let req = apply_headers(srv.client.get(&q.u), &ticket.headers, &incoming);
    let resp = match req.send().await {
        Ok(r) => r,
        Err(e) => {
            return Response::builder()
                .status(StatusCode::BAD_GATEWAY)
                .body(Body::from(e.to_string()))
                .unwrap();
        }
    };
    let status = StatusCode::from_u16(resp.status().as_u16()).unwrap_or(StatusCode::OK);
    let ct = resp
        .headers()
        .get(header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("video/mp2t")
        .to_string();
    let lower_u = q.u.to_ascii_lowercase();
    let effective_hls_key = if ticket.hls_key_bytes.is_some() {
        Some(format!("http://127.0.0.1:{}/key/{}", srv.port, token))
    } else {
        ticket.hls_key_override.clone()
    };

    let ct_low = ct.to_ascii_lowercase();
    let might_transform = q.pl == Some(1)
        || lower_u.contains(".m3u8")
        || ct_low.contains("mpegurl")
        || lower_u.contains(".png")
        || ct_low.contains("png")
        || ticket.strip_fake_header;

    if might_transform {
        let final_url = resp.url().clone();
        let raw_bytes = match resp.bytes().await {
            Ok(b) => b.to_vec(),
            Err(e) => {
                return Response::builder()
                    .status(StatusCode::BAD_GATEWAY)
                    .body(Body::from(e.to_string()))
                    .unwrap();
            }
        };
        let was_png = is_png(&raw_bytes);
        let unwrapped = if was_png {
            unwrap_roud_png(&raw_bytes, 32 << 20)
        } else {
            raw_bytes
        };
        if q.pl == Some(1)
            || lower_u.contains(".m3u8")
            || ct_low.contains("mpegurl")
            || unwrapped.starts_with(b"#EXTM3U")
        {
            let text = String::from_utf8_lossy(&unwrapped);
            let rewritten = rewrite_m3u8(
                &text,
                &final_url,
                srv.port,
                &token,
                effective_hls_key.as_deref(),
            );
            return Response::builder()
                .status(status)
                .header(
                    header::CONTENT_TYPE,
                    "application/vnd.apple.mpegurl; charset=utf-8",
                )
                .body(Body::from(rewritten))
                .unwrap();
        }
        let body = if ticket.strip_fake_header {
            strip_fake_ts_header(&unwrapped).to_vec()
        } else {
            unwrapped
        };
        let out_ct = if ticket.strip_fake_header || was_png {
            "video/mp2t".to_string()
        } else {
            ct
        };
        return Response::builder()
            .status(status)
            .header(header::CONTENT_TYPE, out_ct)
            .header(header::CONTENT_LENGTH, body.len().to_string())
            .body(Body::from(body))
            .unwrap();
    }

    let mut builder = Response::builder().status(status).header(header::CONTENT_TYPE, ct);
    for key in [
        header::CONTENT_LENGTH,
        header::CONTENT_RANGE,
        header::ACCEPT_RANGES,
    ] {
        if let Some(val) = resp.headers().get(&key) {
            builder = builder.header(key, val.clone());
        }
    }
    builder
        .body(Body::from_stream(resp.bytes_stream()))
        .unwrap()
}

async fn handle_image(
    State(srv): State<ProxyServer>,
    Path(token): Path<String>,
) -> Response {
    match srv.fetch_or_get_image(&token).await {
        Ok((ct, bytes, hit)) => Response::builder()
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, ct)
            .header(header::CACHE_CONTROL, "public, max-age=3600")
            .header("X-Idj-Cache", if hit { "HIT" } else { "MISS" })
            .body(Body::from(bytes))
            .unwrap(),
        Err((status, msg)) => Response::builder()
            .status(status)
            .body(Body::from(msg))
            .unwrap(),
    }
}

fn rewrite_uri_attribute(
    line: &str,
    base: &Url,
    port: u16,
    token: &str,
    is_playlist: bool,
) -> String {
    if let Some(idx) = line.find("URI=\"") {
        let rest = &line[idx + 5..];
        if let Some(end_q) = rest.find('"') {
            let raw_uri = &rest[..end_q];
            let resolved = base
                .join(raw_uri)
                .map(|u| u.to_string())
                .unwrap_or_else(|_| raw_uri.to_string());
            let suffix = if is_playlist { "&pl=1" } else { "" };
            let proxied = format!(
                "http://127.0.0.1:{}/seg/{}?u={}{}",
                port,
                token,
                urlencoding(&resolved),
                suffix
            );
            let mut rebuilt = String::with_capacity(line.len() + proxied.len());
            rebuilt.push_str(&line[..idx + 5]);
            rebuilt.push_str(&proxied);
            rebuilt.push_str(&rest[end_q..]);
            return rebuilt;
        }
    }
    line.to_string()
}

fn rewrite_m3u8(
    text: &str,
    base: &Url,
    port: u16,
    token: &str,
    hls_key_override: Option<&str>,
) -> String {
    let mut out = String::with_capacity(text.len() + 256);
    let mut expect_playlist = false;
    for raw_line in text.lines() {
        let line = raw_line.trim();
        if line.is_empty() {
            continue;
        }
        let up = line.to_ascii_uppercase();
        if up.starts_with("#EXT-X-STREAM-INF:") {
            expect_playlist = true;
            out.push_str(line);
            out.push('\n');
        } else if up.starts_with("#EXT-X-KEY:") {
            if let Some(override_uri) = hls_key_override {
                out.push_str(&format!("#EXT-X-KEY:METHOD=AES-128,URI=\"{}\"\n", override_uri));
            } else {
                out.push_str(&rewrite_uri_attribute(line, base, port, token, false));
                out.push('\n');
            }
        } else if up.starts_with("#EXT-X-MAP:")
            || up.starts_with("#EXT-X-SESSION-KEY:")
            || up.starts_with("#EXT-X-PRELOAD-HINT:")
        {
            out.push_str(&rewrite_uri_attribute(line, base, port, token, false));
            out.push('\n');
        } else if up.starts_with("#EXT-X-MEDIA:")
            || up.starts_with("#EXT-X-I-FRAME-STREAM-INF:")
            || up.starts_with("#EXT-X-RENDITION-REPORT:")
        {
            out.push_str(&rewrite_uri_attribute(line, base, port, token, true));
            out.push('\n');
        } else if line.starts_with('#') {
            out.push_str(line);
            out.push('\n');
        } else {
            let resolved = base
                .join(line)
                .map(|u| u.to_string())
                .unwrap_or_else(|_| line.to_string());
            let is_pl = expect_playlist || line.to_ascii_lowercase().contains(".m3u8");
            expect_playlist = false;
            let suffix = if is_pl { "&pl=1" } else { "" };
            out.push_str(&format!(
                "http://127.0.0.1:{}/seg/{}?u={}{}\n",
                port,
                token,
                urlencoding(&resolved),
                suffix
            ));
        }
    }
    out
}

fn urlencoding(s: &str) -> String {
    url::form_urlencoded::byte_serialize(s.as_bytes()).collect()
}

fn serve_bytes_range(data: &[u8], content_type: &str, incoming: &HeaderMap) -> Response {
    let total = data.len();
    if let Some(range_hdr) = incoming.get(header::RANGE).and_then(|v| v.to_str().ok()) {
        if let Some(spec) = range_hdr.strip_prefix("bytes=") {
            let mut parts = spec.split('-');
            let start = parts
                .next()
                .and_then(|s| s.parse::<usize>().ok())
                .unwrap_or(0);
            let end = parts
                .next()
                .and_then(|s| s.parse::<usize>().ok())
                .unwrap_or(total.saturating_sub(1))
                .min(total.saturating_sub(1));
            if start < total && start <= end {
                let slice = Bytes::copy_from_slice(&data[start..=end]);
                return Response::builder()
                    .status(StatusCode::PARTIAL_CONTENT)
                    .header(header::CONTENT_TYPE, content_type)
                    .header(header::ACCEPT_RANGES, "bytes")
                    .header(header::CONTENT_LENGTH, slice.len().to_string())
                    .header(
                        header::CONTENT_RANGE,
                        format!("bytes {}-{}/{}", start, end, total),
                    )
                    .body(Body::from(slice))
                    .unwrap();
            }
        }
    }
    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, content_type)
        .header(header::ACCEPT_RANGES, "bytes")
        .header(header::CONTENT_LENGTH, total.to_string())
        .body(Body::from(Bytes::copy_from_slice(data)))
        .unwrap()
}

pub fn apply_xor_transform(data: &mut [u8], key: &[u8], max_bytes: Option<usize>) {
    if key.is_empty() || data.is_empty() {
        return;
    }
    let n = max_bytes.map(|c| c.min(data.len())).unwrap_or(data.len());
    for (i, b) in data[..n].iter_mut().enumerate() {
        *b ^= key[i % key.len()];
    }
}

const PNG_SIGNATURE: [u8; 8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

pub fn is_png(data: &[u8]) -> bool {
    data.len() >= 8 && data[..8] == PNG_SIGNATURE
}

fn inflate_capped(src: &[u8], max_bytes: usize) -> Option<Vec<u8>> {
    fn run_zlib(src: &[u8], max_bytes: usize) -> Option<Vec<u8>> {
        let mut dec = ZlibDecoder::new(src);
        let mut out = Vec::new();
        let mut limited = dec.by_ref().take((max_bytes + 1) as u64);
        limited.read_to_end(&mut out).ok()?;
        if out.len() > max_bytes {
            return None;
        }
        Some(out)
    }
    fn run_raw(src: &[u8], max_bytes: usize) -> Option<Vec<u8>> {
        let mut dec = DeflateDecoder::new(src);
        let mut out = Vec::new();
        let mut limited = dec.by_ref().take((max_bytes + 1) as u64);
        limited.read_to_end(&mut out).ok()?;
        if out.len() > max_bytes {
            return None;
        }
        Some(out)
    }
    run_zlib(src, max_bytes).or_else(|| run_raw(src, max_bytes))
}

/// Unwrap PNG `roUd` chunk encapsulation (1:1 port of Apple `LocalHLSProxy.unwrapRoUdPNG`):
/// flag `0x00` = raw payload, flag `0x01` = zlib/deflate-compressed payload.
pub fn unwrap_roud_png(data: &[u8], max_bytes: usize) -> Vec<u8> {
    if !is_png(data) {
        return data.to_vec();
    }
    let mut off = 8usize;
    let total = data.len();
    while off + 12 <= total {
        let chunk_len = u32::from_be_bytes([data[off], data[off + 1], data[off + 2], data[off + 3]]) as usize;
        if off + 12 + chunk_len > total {
            break;
        }
        if &data[off + 4..off + 8] == b"roUd" {
            if chunk_len < 1 {
                break;
            }
            let payload_start = off + 8;
            let payload = &data[payload_start..payload_start + chunk_len];
            let flag = payload[0];
            let body = &payload[1..];
            if flag == 0x00 {
                return if body.len() <= max_bytes {
                    body.to_vec()
                } else {
                    data.to_vec()
                };
            }
            if flag == 0x01 {
                if let Some(inflated) = inflate_capped(body, max_bytes) {
                    return inflated;
                }
            }
            if let Some(inflated) = inflate_capped(payload, max_bytes) {
                return inflated;
            }
            return body.to_vec();
        }
        off += 12 + chunk_len;
    }
    data.to_vec()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_rewrite_m3u8_handles_fmp4_map_media_and_extensionless_variants() {
        let master = "\
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"aac\",NAME=\"Main\",URI=\"audio/index\"
#EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=720x1280,AUDIO=\"aac\"
variant/720p_stream?token=abc
";
        let base = Url::parse("https://vod.sooplive.co.kr/hls/master.m3u8").unwrap();
        let out = rewrite_m3u8(master, &base, 59080, "tok123", None);
        assert!(out.contains("http://127.0.0.1:59080/seg/tok123?u="));
        assert!(out.contains("&pl=1"), "extensionless variant and audio media playlist must carry pl=1:\n{out}");

        let media = "\
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-TARGETDURATION:4
#EXT-X-MAP:URI=\"init.mp4\"
#EXTINF:4.0,
seg001.m4s
";
        let media_base = Url::parse("https://vod.sooplive.co.kr/hls/variant/720p.m3u8").unwrap();
        let out_media = rewrite_m3u8(media, &media_base, 59080, "tok123", None);
        assert!(out_media.contains("#EXT-X-MAP:URI=\"http://127.0.0.1:59080/seg/tok123?u="), "EXT-X-MAP must be proxied:\n{out_media}");
        assert!(out_media.contains("seg001.m4s"), "segment URL must be resolved & encoded:\n{out_media}");
    }

    #[test]
    fn test_image_cache_lru_and_token_extraction() {
        assert_eq!(
            extract_image_token("http://127.0.0.1:59123/image/abc123def"),
            Some("abc123def".to_string())
        );
        assert_eq!(extract_image_token("https://example.com/a.jpg"), None);

        let mut cache = ImageCacheState::default();
        cache.insert("t1".into(), "image/jpeg".into(), Bytes::from_static(b"1111"));
        cache.insert("t2".into(), "image/webp".into(), Bytes::from_static(b"222222"));
        assert_eq!(cache.total_bytes, 10);
        let hit = cache.get("t1").expect("t1 should hit");
        assert_eq!(hit.0, "image/jpeg");
        assert_eq!(hit.1.as_ref(), b"1111");
    }
}
