use crate::crypto_host::{aes_crypt, decode_bytes, encode_bytes, gunzip_bytes, hash_bytes, hmac_bytes};
use crate::models::{LyricsResult, MusicPluginConfig, MusicResolveResult, MusicTrack, NasMusicConfig};
use crate::security::is_blocked_private_host;
use regex::Regex;
use rquickjs::{Context, Function, Runtime};
use serde_json::{json, Value};
use std::collections::HashMap;
use url::Url;

/// Parses MusicFree JS or `plugins.json` subscription, or LX Music custom JS header metadata.
pub fn parse_lx_header(script: &str, fallback_name: &str) -> (String, String, String, String) {
    let extract = |tag: &str| -> String {
        let pat = format!(r"(?i)@{}\s+([^\r\n\*]+)", tag);
        Regex::new(&pat)
            .ok()
            .and_then(|re| re.captures(script))
            .and_then(|c| c.get(1))
            .map(|m| m.as_str().trim().to_string())
            .unwrap_or_default()
    };
    let name = extract("name");
    (
        if name.is_empty() { fallback_name.to_string() } else { name },
        extract("version"),
        extract("author"),
        extract("description"),
    )
}

/// Evaluates a MusicFree CommonJS plugin in QuickJS with axios/crypto-js/cheerio-lite shims.
pub async fn invoke_musicfree(
    plugin: MusicPluginConfig,
    action: String,
    args: Value,
) -> Result<Value, String> {
    let rt_handle = tokio::runtime::Handle::current();
    tokio::task::spawn_blocking(move || {
        let client = reqwest::Client::builder()
            .timeout(std::time::Duration::from_secs(18))
            .build()
            .map_err(|e| e.to_string())?;

        let runtime = Runtime::new().map_err(|e| e.to_string())?;
        runtime.set_memory_limit(48 * 1024 * 1024);
        let ctx = Context::full(&runtime).map_err(|e| e.to_string())?;

        ctx.with(|ctx| -> Result<(), String> {
            let client_c = client.clone();
            let rt_c = rt_handle.clone();
            let http_fn = Function::new(ctx.clone(), move |req_json: String| -> String {
                let req_v: Value = serde_json::from_str(&req_json).unwrap_or(json!({}));
                let url = req_v.get("url").and_then(|v| v.as_str()).unwrap_or("").to_string();
                let Ok(parsed) = Url::parse(&url) else {
                    return json!({ "error": "invalid url" }).to_string();
                };
                if is_blocked_private_host(parsed.host_str().unwrap_or("")) {
                    return json!({ "error": "blocked private host" }).to_string();
                }
                let method = req_v
                    .get("method")
                    .and_then(|v| v.as_str())
                    .unwrap_or("GET")
                    .to_ascii_uppercase();
                let m = reqwest::Method::from_bytes(method.as_bytes()).unwrap_or(reqwest::Method::GET);
                let mut b = client_c.request(m, parsed);
                if let Some(hdrs) = req_v.get("headers").and_then(|v| v.as_object()) {
                    for (k, v) in hdrs {
                        b = b.header(k.as_str(), v.as_str().unwrap_or(&v.to_string()));
                    }
                }
                if let Some(params) = req_v.get("params").and_then(|v| v.as_object()) {
                    let pairs: Vec<(String, String)> = params
                        .iter()
                        .map(|(k, v)| (k.clone(), v.as_str().map(|s| s.to_string()).unwrap_or_else(|| v.to_string())))
                        .collect();
                    b = b.query(&pairs);
                }
                if let Some(data) = req_v.get("data") {
                    if data.is_string() {
                        b = b.body(data.as_str().unwrap_or("").to_string());
                    } else if !data.is_null() {
                        b = b.json(data);
                    }
                }
                rt_c.block_on(async move {
                    match b.send().await {
                        Ok(resp) => {
                            let status = resp.status().as_u16();
                            let mut headers = serde_json::Map::new();
                            for (k, v) in resp.headers() {
                                if let Ok(s) = v.to_str() {
                                    headers.insert(k.as_str().to_ascii_lowercase(), json!(s));
                                }
                            }
                            let bytes = resp.bytes().await.unwrap_or_default();
                            let text = String::from_utf8_lossy(&bytes).into_owned();
                            let data_val: Value = serde_json::from_str(&text).unwrap_or(json!(text));
                            json!({ "status": status, "headers": headers, "data": data_val }).to_string()
                        }
                        Err(e) => json!({ "error": e.to_string() }).to_string(),
                    }
                })
            })
            .map_err(|e| e.to_string())?;

            let crypto_fn = Function::new(ctx.clone(), move |op: String, payload: String| -> String {
                let v: Value = serde_json::from_str(&payload).unwrap_or(json!({}));
                let s = |k: &str| v.get(k).and_then(|x| x.as_str()).unwrap_or("");
                let res = match op.as_str() {
                    "md5" | "sha1" | "sha256" => hash_bytes(&op, s("data").as_bytes())
                        .and_then(|b| encode_bytes(&b, Some("hex"))),
                    "hmac" => hmac_bytes(s("alg"), s("key").as_bytes(), s("data").as_bytes())
                        .and_then(|b| encode_bytes(&b, Some("hex"))),
                    "aes" => {
                        let key = decode_bytes(s("key"), Some(s("keyEnc"))).unwrap_or_default();
                        let iv = if s("iv").is_empty() { None } else { decode_bytes(s("iv"), Some(s("ivEnc"))).ok() };
                        let data = decode_bytes(s("data"), Some(s("inEnc"))).unwrap_or_default();
                        aes_crypt(s("dir") == "enc", s("mode"), &key, iv.as_deref(), &data, true)
                            .and_then(|b| encode_bytes(&b, Some(s("outEnc"))))
                    }
                    "gunzip" => decode_bytes(s("data"), Some("base64"))
                        .and_then(|b| gunzip_bytes(&b))
                        .map(|b| String::from_utf8_lossy(&b).into_owned()),
                    _ => Err("unsupported".into()),
                };
                match res {
                    Ok(out) => json!({ "ok": true, "val": out }).to_string(),
                    Err(e) => json!({ "ok": false, "err": e }).to_string(),
                }
            })
            .map_err(|e| e.to_string())?;

            ctx.globals().set("__mf_http", http_fn).map_err(|e| e.to_string())?;
            ctx.globals().set("__mf_crypto", crypto_fn).map_err(|e| e.to_string())?;

            let shim = r#"
                const __axios = async function(cfg) {
                  const res = JSON.parse(__mf_http(JSON.stringify(cfg || {})));
                  if (res.error) throw new Error(res.error);
                  return res;
                };
                __axios.get = (url, cfg) => __axios(Object.assign({}, cfg || {}, { url, method: 'GET' }));
                __axios.post = (url, data, cfg) => __axios(Object.assign({}, cfg || {}, { url, data, method: 'POST' }));
                __axios.default = __axios;
                const __cryptoJs = {
                  MD5: (s) => ({ toString: () => JSON.parse(__mf_crypto('md5', JSON.stringify({ data: String(s) }))).val || '' }),
                  SHA1: (s) => ({ toString: () => JSON.parse(__mf_crypto('sha1', JSON.stringify({ data: String(s) }))).val || '' }),
                  SHA256: (s) => ({ toString: () => JSON.parse(__mf_crypto('sha256', JSON.stringify({ data: String(s) }))).val || '' }),
                  enc: { Utf8: { parse: (s) => String(s) }, Base64: { stringify: (s) => String(s) }, Hex: { stringify: (s) => String(s) } }
                };
                const module = { exports: {} };
                const exports = module.exports;
                function require(name) {
                  if (name === 'axios') return __axios;
                  if (name === 'crypto-js') return __cryptoJs;
                  if (name === 'he') return { decode: (s) => String(s || '') };
                  if (name === 'dayjs') return () => ({ format: () => '' });
                  return {};
                }
            "#;

            let full = format!(
                "{}\n{}\n;globalThis.__mf_mod = module.exports;",
                shim, plugin.script
            );
            let _: rquickjs::Value = ctx.eval(full.as_str()).map_err(|e| format!("MusicFree 加载失败：{}", e))?;

            let driver = format!(
                r#"
                globalThis.__mf_out = null;
                globalThis.__mf_err = null;
                (async function() {{
                  try {{
                    const m = globalThis.__mf_mod || {{}};
                    const a = {args};
                    let r = null;
                    if ({act} === 'inspect') {{
                      r = {{
                        platform: m.platform || m.name || '',
                        version: m.version || '1.0.0',
                        author: m.author || '',
                        capabilities: [
                          typeof m.search === 'function' ? 'search' : null,
                          typeof m.getMediaSource === 'function' ? 'mediaSource' : null,
                          typeof m.getLyric === 'function' ? 'lyric' : null,
                          typeof m.getTopLists === 'function' ? 'topLists' : null,
                          typeof m.getRecommendSheetTags === 'function' ? 'recommendSheets' : null,
                        ].filter(Boolean)
                      }};
                    }} else if ({act} === 'search' && typeof m.search === 'function') {{
                      r = await m.search(a.query || '', a.page || 1, a.type || 'music');
                    }} else if ({act} === 'mediaSource' && typeof m.getMediaSource === 'function') {{
                      r = await m.getMediaSource(a.track || {{}}, a.quality || 'high');
                    }} else if ({act} === 'lyric' && typeof m.getLyric === 'function') {{
                      r = await m.getLyric(a.track || {{}});
                    }} else if ({act} === 'topLists' && typeof m.getTopLists === 'function') {{
                      r = await m.getTopLists();
                    }} else {{
                      throw new Error('插件不支持操作: ' + {act});
                    }}
                    globalThis.__mf_out = JSON.stringify(r === undefined ? null : r);
                  }} catch (e) {{
                    globalThis.__mf_err = String(e && e.message ? e.message : e);
                  }}
                }})();
                "#,
                act = serde_json::to_string(&action).unwrap(),
                args = serde_json::to_string(&args).unwrap()
            );
            let _: rquickjs::Value = ctx.eval(driver.as_str()).map_err(|e| e.to_string())?;
            Ok(())
        })?;

        while runtime.is_job_pending() {
            let _ = runtime.execute_pending_job();
        }

        ctx.with(|ctx| -> Result<Value, String> {
            let err_val: rquickjs::Value = ctx
                .globals()
                .get("__mf_err")
                .unwrap_or(rquickjs::Value::new_null(ctx.clone()));
            if let Some(es) = err_val.as_string().and_then(|s| s.to_string().ok()) {
                return Err(es);
            }
            let out_val: rquickjs::Value = ctx
                .globals()
                .get("__mf_out")
                .unwrap_or(rquickjs::Value::new_null(ctx.clone()));
            let os = out_val
                .as_string()
                .and_then(|s| s.to_string().ok())
                .unwrap_or_else(|| "null".to_string());
            serde_json::from_str(&os).map_err(|e| e.to_string())
        })
    })
    .await
    .map_err(|e| e.to_string())?
}

/// Fetches synced karaoke/LRC lyrics from free public LRCLIB as serverless fallback.
pub async fn fetch_lrclib_lyrics(title: &str, artist: &str) -> Result<LyricsResult, String> {
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(10))
        .user_agent("iDuanJu-Desktop/1.0.0")
        .build()
        .map_err(|e| e.to_string())?;
    let resp = client
        .get("https://lrclib.net/api/search")
        .query(&[("track_name", title), ("artist_name", artist)])
        .send()
        .await
        .map_err(|e| e.to_string())?;
    let list: Vec<Value> = resp.json().await.unwrap_or_default();
    if let Some(first) = list.first() {
        let synced = first
            .get("syncedLyrics")
            .and_then(|v| v.as_str())
            .or_else(|| first.get("plainLyrics").and_then(|v| v.as_str()))
            .unwrap_or("")
            .to_string();
        if !synced.is_empty() {
            return Ok(LyricsResult {
                lrc: synced,
                trans: None,
                roma: None,
                source: "LRCLIB".to_string(),
            });
        }
    }
    Err("未找到匹配歌词".to_string())
}

/// Direct Navidrome (OpenSubsonic) search & stream resolver (zero backend server needed).
pub async fn navidrome_search(cfg: &NasMusicConfig, query: &str, plugin_id: &str) -> Result<Vec<MusicTrack>, String> {
    let salt = crate::crypto_host::random_hex(6);
    let token = encode_bytes(&hash_bytes("md5", format!("{}{}", cfg.password, salt).as_bytes())?, Some("hex"))?;
    let base = cfg.server_url.trim_end_matches('/');
    let url = format!("{}/rest/search3.view", base);
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(12))
        .build()
        .map_err(|e| e.to_string())?;
    let resp: Value = client
        .get(&url)
        .query(&[
            ("u", cfg.username.as_str()),
            ("t", token.as_str()),
            ("s", salt.as_str()),
            ("v", "1.16.1"),
            ("c", "iDuanJuPC"),
            ("f", "json"),
            ("query", query),
            ("songCount", "40"),
        ])
        .send()
        .await
        .map_err(|e| e.to_string())?
        .json()
        .await
        .map_err(|e| e.to_string())?;

    let songs = resp
        .pointer("/subsonic-response/searchResult3/song")
        .and_then(|v| v.as_array())
        .cloned()
        .unwrap_or_default();

    let mut out = Vec::new();
    for s in songs {
        let id = s.get("id").and_then(|v| v.as_str()).unwrap_or("").to_string();
        if id.is_empty() {
            continue;
        }
        let cover_id = s.get("coverArt").and_then(|v| v.as_str()).unwrap_or("");
        let cover = if cover_id.is_empty() {
            String::new()
        } else {
            format!(
                "{}/rest/getCoverArt.view?u={}&t={}&s={}&v=1.16.1&c=iDuanJuPC&id={}&size=500",
                base, cfg.username, token, salt, cover_id
            )
        };
        out.push(MusicTrack {
            id: id.clone(),
            plugin_id: plugin_id.to_string(),
            platform: "navidrome".to_string(),
            title: s.get("title").and_then(|v| v.as_str()).unwrap_or("").to_string(),
            artist: s.get("artist").and_then(|v| v.as_str()).unwrap_or("").to_string(),
            album: s.get("album").and_then(|v| v.as_str()).unwrap_or("").to_string(),
            cover,
            duration_ms: s.get("duration").and_then(|v| v.as_i64()).unwrap_or(0) * 1000,
            quality_label: "无损 NAS".to_string(),
            entitlement: "full".to_string(),
            raw: Some(s),
            ..Default::default()
        });
    }
    Ok(out)
}

pub fn navidrome_stream_url(cfg: &NasMusicConfig, track_id: &str) -> Result<MusicResolveResult, String> {
    let salt = crate::crypto_host::random_hex(6);
    let token = encode_bytes(&hash_bytes("md5", format!("{}{}", cfg.password, salt).as_bytes())?, Some("hex"))?;
    let base = cfg.server_url.trim_end_matches('/');
    let url = format!(
        "{}/rest/stream.view?u={}&t={}&s={}&v=1.16.1&c=iDuanJuPC&id={}",
        base, cfg.username, token, salt, track_id
    );
    Ok(MusicResolveResult {
        url,
        proxied_url: None,
        headers: HashMap::new(),
        quality: "lossless".to_string(),
        entitlement: "full".to_string(),
        actual_source: "Navidrome NAS".to_string(),
    })
}

/// Evaluates an LX Music (`globalThis.lx`) custom JS audio source script for a given track (`kw`/`kg`/`tx`/`wy`/`mg`).
pub async fn invoke_lx_source(
    script: String,
    source: String,
    song_info: Value,
    quality: String,
) -> Result<String, String> {
    let rt_handle = tokio::runtime::Handle::current();
    tokio::task::spawn_blocking(move || {
        let client = reqwest::Client::builder()
            .timeout(std::time::Duration::from_secs(15))
            .build()
            .map_err(|e| e.to_string())?;
        let runtime = Runtime::new().map_err(|e| e.to_string())?;
        runtime.set_memory_limit(48 * 1024 * 1024);
        let ctx = Context::full(&runtime).map_err(|e| e.to_string())?;

        ctx.with(|ctx| -> Result<(), String> {
            let client_c = client.clone();
            let rt_c = rt_handle.clone();
            let req_fn = Function::new(ctx.clone(), move |url: String, opts_json: String| -> String {
                let opts: Value = serde_json::from_str(&opts_json).unwrap_or(json!({}));
                let Ok(parsed) = Url::parse(&url) else {
                    return json!({ "error": "invalid url" }).to_string();
                };
                if is_blocked_private_host(parsed.host_str().unwrap_or("")) {
                    return json!({ "error": "blocked private host" }).to_string();
                }
                let method = opts
                    .get("method")
                    .and_then(|v| v.as_str())
                    .unwrap_or("GET")
                    .to_ascii_uppercase();
                let m = reqwest::Method::from_bytes(method.as_bytes()).unwrap_or(reqwest::Method::GET);
                let mut b = client_c.request(m, parsed);
                if let Some(hdrs) = opts.get("headers").and_then(|v| v.as_object()) {
                    for (k, v) in hdrs {
                        b = b.header(k.as_str(), v.as_str().unwrap_or(&v.to_string()));
                    }
                }
                if let Some(body) = opts.get("body") {
                    if let Some(s) = body.as_str() {
                        b = b.body(s.to_string());
                    } else if !body.is_null() {
                        b = b.json(body);
                    }
                }
                rt_c.block_on(async move {
                    match b.send().await {
                        Ok(resp) => {
                            let status = resp.status().as_u16();
                            let bytes = resp.bytes().await.unwrap_or_default();
                            let text = String::from_utf8_lossy(&bytes).into_owned();
                            let body_v: Value = serde_json::from_str(&text).unwrap_or(json!(text));
                            json!({ "statusCode": status, "body": body_v, "raw": text }).to_string()
                        }
                        Err(e) => json!({ "error": e.to_string() }).to_string(),
                    }
                })
            })
            .map_err(|e| e.to_string())?;

            ctx.globals().set("__lx_req", req_fn).map_err(|e| e.to_string())?;
            let shim = r#"
                const __handlers = {};
                globalThis.lx = {
                  EVENT_NAMES: { request: 'request', inited: 'inited', updateAlert: 'updateAlert' },
                  on(ev, fn) { __handlers[ev] = fn; },
                  send() {},
                  request(url, opts, cb) {
                    const res = JSON.parse(__lx_req(String(url), JSON.stringify(opts || {})));
                    if (res.error) cb(new Error(res.error), null, null);
                    else cb(null, { statusCode: res.statusCode, body: res.body }, res.body);
                  },
                  utils: {
                    buffer: {
                      from: (s) => ({ toString: () => String(s || '') })
                    }
                  },
                  currentScriptInfo: { name: 'LX', description: '', version: '1.0.0', author: '' }
                };
                globalThis.__lx_handlers = __handlers;
            "#;
            let full = format!("{}\n{}", shim, script);
            let _: rquickjs::Value = ctx.eval(full.as_str()).map_err(|e| e.to_string())?;
            let driver = format!(
                r#"
                globalThis.__lx_url = null;
                globalThis.__lx_err = null;
                (async function() {{
                  try {{
                    const fn = globalThis.__lx_handlers['request'];
                    if (typeof fn !== 'function') throw new Error('LX 脚本未注册 request 处理器');
                    const r = await fn({{
                      source: {src},
                      action: 'musicUrl',
                      info: {{ type: {q}, musicInfo: {info} }}
                    }});
                    globalThis.__lx_url = typeof r === 'string' ? r : (r && r.url ? String(r.url) : '');
                  }} catch (e) {{
                    globalThis.__lx_err = String(e && e.message ? e.message : e);
                  }}
                }})();
                "#,
                src = serde_json::to_string(&source).unwrap(),
                q = serde_json::to_string(&quality).unwrap(),
                info = serde_json::to_string(&song_info).unwrap()
            );
            let _: rquickjs::Value = ctx.eval(driver.as_str()).map_err(|e| e.to_string())?;
            Ok(())
        })?;

        while runtime.is_job_pending() {
            let _ = runtime.execute_pending_job();
        }

        ctx.with(|ctx| -> Result<String, String> {
            let err_val: rquickjs::Value = ctx
                .globals()
                .get("__lx_err")
                .unwrap_or(rquickjs::Value::new_null(ctx.clone()));
            if let Some(es) = err_val.as_string().and_then(|s| s.to_string().ok()) {
                return Err(es);
            }
            let url_val: rquickjs::Value = ctx
                .globals()
                .get("__lx_url")
                .unwrap_or(rquickjs::Value::new_null(ctx.clone()));
            let u = url_val
                .as_string()
                .and_then(|s| s.to_string().ok())
                .unwrap_or_default();
            if u.starts_with("http://") || u.starts_with("https://") {
                Ok(u)
            } else {
                Err("LX 未返回有效链接".to_string())
            }
        })
    })
    .await
    .map_err(|e| e.to_string())?
}
