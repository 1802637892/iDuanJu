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
use parking_lot::RwLock;
use serde::Deserialize;
use std::collections::HashMap;
use std::io::Read;
use std::sync::Arc;
use tokio::net::TcpListener;
use url::Url;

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
    cenc_cache: Arc<RwLock<HashMap<String, Arc<Vec<u8>>>>>,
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

        let client = reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::limited(8))
            .timeout(std::time::Duration::from_secs(30))
            .build()
            .map_err(|e| e.to_string())?;

        let server = Self {
            port,
            tickets: Arc::new(RwLock::new(HashMap::new())),
            image_dedup: Arc::new(RwLock::new(HashMap::new())),
            cenc_cache: Arc::new(RwLock::new(HashMap::new())),
            client,
        };

        let app = Router::new()
            .route("/stream/{token}", get(handle_stream))
            .route("/seg/{token}", get(handle_segment))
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
        if map.len() > 2048 {
            let keys: Vec<String> = map.keys().take(256).cloned().collect();
            for k in keys {
                map.remove(&k);
            }
        }
        map.insert(token.clone(), ticket);
        drop(map);
        let mut dmap = self.image_dedup.write();
        if dmap.len() > 2048 {
            dmap.clear();
        }
        dmap.insert(dedup_key, token.clone());
        format!("http://127.0.0.1:{}/image/{}", self.port, token)
    }
}

#[derive(Deserialize)]
struct SegQuery {
    u: String,
}

fn apply_headers(
    mut req: reqwest::RequestBuilder,
    headers: &HashMap<String, String>,
    incoming: &HeaderMap,
) -> reqwest::RequestBuilder {
    for (k, v) in headers {
        if let (Ok(hn), Ok(hv)) = (
            HeaderName::from_bytes(k.as_bytes()),
            HeaderValue::from_str(v),
        ) {
            req = req.header(hn, hv);
        }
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

    // Case 3: Direct streaming passthrough with custom headers & Range support
    let req = apply_headers(srv.client.get(&ticket.url), &ticket.headers, &incoming);
    match req.send().await {
        Ok(resp) => {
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

    let might_transform = lower_u.contains(".m3u8")
        || lower_u.contains(".png")
        || ct.to_ascii_lowercase().contains("png")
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
        let unwrapped = if is_png(&raw_bytes) {
            unwrap_roud_png(&raw_bytes, 32 << 20)
        } else {
            raw_bytes
        };
        if lower_u.contains(".m3u8") || unwrapped.starts_with(b"#EXTM3U") {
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
        return Response::builder()
            .status(status)
            .header(header::CONTENT_TYPE, "video/mp2t")
            .body(Body::from(body))
            .unwrap();
    }

    Response::builder()
        .status(status)
        .header(header::CONTENT_TYPE, ct)
        .body(Body::from_stream(resp.bytes_stream()))
        .unwrap()
}

async fn handle_image(
    State(srv): State<ProxyServer>,
    Path(token): Path<String>,
) -> Response {
    let Some(ticket) = srv.tickets.read().get(&token).cloned() else {
        return Response::builder()
            .status(StatusCode::NOT_FOUND)
            .body(Body::from("image token expired"))
            .unwrap();
    };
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
    let ct = resp
        .headers()
        .get(header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("image/jpeg")
        .to_string();
    let mut data = match resp.bytes().await {
        Ok(b) => b.to_vec(),
        Err(e) => {
            return Response::builder()
                .status(StatusCode::BAD_GATEWAY)
                .body(Body::from(e.to_string()))
                .unwrap();
        }
    };
    if let Some(ref tf) = ticket.image_transform {
        let kind = tf.get("type").and_then(|v| v.as_str()).unwrap_or("");
        if kind == "stripes" {
            let segs = tf.get("segments").and_then(|v| v.as_u64()).unwrap_or(10) as u32;
            if let Ok(fixed) = descramble_stripes(&data, segs) {
                data = fixed;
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
    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, ct)
        .header(header::CACHE_CONTROL, "public, max-age=3600")
        .body(Body::from(data))
        .unwrap()
}

fn rewrite_m3u8(
    text: &str,
    base: &Url,
    port: u16,
    token: &str,
    hls_key_override: Option<&str>,
) -> String {
    let mut out = String::with_capacity(text.len() + 256);
    for raw_line in text.lines() {
        let line = raw_line.trim();
        if line.is_empty() {
            continue;
        }
        if line.starts_with("#EXT-X-KEY:") {
            if let Some(override_uri) = hls_key_override {
                out.push_str(&format!("#EXT-X-KEY:METHOD=AES-128,URI=\"{}\"\n", override_uri));
            } else if let Some(idx) = line.find("URI=\"") {
                let rest = &line[idx + 5..];
                if let Some(end_q) = rest.find('"') {
                    let raw_uri = &rest[..end_q];
                    let resolved = base.join(raw_uri).map(|u| u.to_string()).unwrap_or_else(|_| raw_uri.to_string());
                    let proxied = format!(
                        "http://127.0.0.1:{}/seg/{}?u={}",
                        port,
                        token,
                        urlencoding(&resolved)
                    );
                    out.push_str(&line[..idx + 5]);
                    out.push_str(&proxied);
                    out.push_str(&rest[end_q..]);
                    out.push('\n');
                } else {
                    out.push_str(line);
                    out.push('\n');
                }
            } else {
                out.push_str(line);
                out.push('\n');
            }
        } else if line.starts_with('#') {
            out.push_str(line);
            out.push('\n');
        } else {
            let resolved = base
                .join(line)
                .map(|u| u.to_string())
                .unwrap_or_else(|_| line.to_string());
            out.push_str(&format!(
                "http://127.0.0.1:{}/seg/{}?u={}\n",
                port,
                token,
                urlencoding(&resolved)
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
