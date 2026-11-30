pub mod cenc;
pub mod crypto_host;
pub mod html_host;
pub mod library;
pub mod maccms_tvbox;
pub mod models;
pub mod music_runtime;
pub mod plugin_runtime;
pub mod proxy;
pub mod security;
pub mod state;

use crate::models::RpcResponse;
use crate::state::CoreEngine;
use once_cell::sync::OnceCell;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::path::PathBuf;

static ENGINE: OnceCell<CoreEngine> = OnceCell::new();

fn to_c_string(s: String) -> *mut c_char {
    CString::new(s.replace('\0', ""))
        .unwrap_or_else(|_| CString::new("{\"ok\":false}").unwrap())
        .into_raw()
}

/// Initializes the global Rust core engine (idempotent). Returns JSON `RpcResponse`.
#[no_mangle]
pub extern "C" fn idj_init(data_dir_ptr: *const c_char) -> *mut c_char {
    let dir_str = if data_dir_ptr.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(data_dir_ptr).to_string_lossy().into_owned() }
    };
    let dir = if dir_str.trim().is_empty() {
        std::env::temp_dir().join("iduanju_desktop")
    } else {
        PathBuf::from(dir_str)
    };

    if let Some(eng) = ENGINE.get() {
        return to_c_string(serde_json::to_string(&eng.invoke("core.status", serde_json::json!({}))).unwrap());
    }
    match CoreEngine::init(dir) {
        Ok(eng) => {
            let status = eng.invoke("core.status", serde_json::json!({}));
            let _ = ENGINE.set(eng);
            to_c_string(serde_json::to_string(&status).unwrap())
        }
        Err(e) => to_c_string(serde_json::to_string(&RpcResponse::fail("E_INIT", e)).unwrap()),
    }
}

/// Invokes a named RPC command on the Rust core engine and returns a heap-allocated UTF-8 JSON string.
/// Caller MUST release the returned string via `idj_free_string`.
#[no_mangle]
pub extern "C" fn idj_invoke(method_ptr: *const c_char, params_ptr: *const c_char) -> *mut c_char {
    let Some(eng) = ENGINE.get() else {
        return to_c_string(
            serde_json::to_string(&RpcResponse::fail("E_UNINIT", "Core 尚未初始化")).unwrap(),
        );
    };
    let method = if method_ptr.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(method_ptr).to_string_lossy().into_owned() }
    };
    let params_str = if params_ptr.is_null() {
        "{}".to_string()
    } else {
        unsafe { CStr::from_ptr(params_ptr).to_string_lossy().into_owned() }
    };
    let params: serde_json::Value =
        serde_json::from_str(&params_str).unwrap_or_else(|_| serde_json::json!({}));
    let resp = eng.invoke(&method, params);
    to_c_string(serde_json::to_string(&resp).unwrap())
}

/// Returns the local HTTP media decryption proxy port (0 if uninitialized).
#[no_mangle]
pub extern "C" fn idj_proxy_port() -> u16 {
    ENGINE.get().map(|e| e.proxy.port).unwrap_or(0)
}

/// Frees any string returned by `idj_init` or `idj_invoke`.
#[no_mangle]
pub extern "C" fn idj_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn test_domain_policy_and_ssrf_block() {
        let policy = security::DomainPolicy::new(&["example.com".into(), "*.cdn.test".into()]);
        assert!(policy.allows_url("https://example.com/api"));
        assert!(policy.allows_url("https://img.cdn.test/a.jpg"));
        assert!(!policy.allows_url("https://evil.org/steal"));
        assert!(!policy.allows_url("http://127.0.0.1:8080/secret"));
        assert!(!policy.allows_url("http://192.168.1.1/admin"));
        assert!(!policy.allows_url("http://localhost/test"));
    }

    #[test]
    fn test_crypto_and_m3u8() {
        let h = crypto_host::hash_bytes("sha256", b"iduanju").unwrap();
        assert_eq!(h.len(), 32);
        let key = b"0123456789abcdef";
        let iv = b"abcdef0123456789";
        let enc = crypto_host::aes_crypt(true, "cbc", key, Some(iv), b"hello pc", true).unwrap();
        let dec = crypto_host::aes_crypt(false, "cbc", key, Some(iv), &enc, true).unwrap();
        assert_eq!(dec, b"hello pc");

        let m3u8 = crypto_host::parse_m3u8(
            "#EXTM3U\n#EXTINF:4.0,\nseg1.ts\n#EXTINF:4.0,\nseg2.ts\n",
            "https://cdn.example.com/hls/index.m3u8",
        );
        assert_eq!(m3u8["segments"].as_array().unwrap().len(), 2);
        assert_eq!(m3u8["segments"][0]["url"], "https://cdn.example.com/hls/seg1.ts");

        // AES-GCM with AAD (Apple PluginCrypto parity)
        let gcm_iv = b"123456789012";
        let aad = b"auth-header";
        let ct = crypto_host::aes_crypt_aad(true, "gcm", key, Some(gcm_iv), b"secret-msg", true, Some(aad)).unwrap();
        let pt = crypto_host::aes_crypt_aad(false, "gcm", key, Some(gcm_iv), &ct, true, Some(aad)).unwrap();
        assert_eq!(pt, b"secret-msg");
        assert!(crypto_host::aes_crypt_aad(false, "gcm", key, Some(gcm_iv), &ct, true, Some(b"wrong-aad")).is_err());

        // PNG roUd chunk unwrapping (raw 0x00 and zlib 0x01)
        let make_roud_png = |payload: &[u8]| -> Vec<u8> {
            let mut png = vec![0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
            png.extend_from_slice(&(payload.len() as u32).to_be_bytes());
            png.extend_from_slice(b"roUd");
            png.extend_from_slice(payload);
            png.extend_from_slice(&[0u8; 4]); // CRC placeholder
            png
        };
        let raw_png = make_roud_png(b"\x00#EXTM3U\nseg.ts");
        assert_eq!(proxy::unwrap_roud_png(&raw_png, 1024), b"#EXTM3U\nseg.ts");

        use flate2::{write::ZlibEncoder, Compression};
        use std::io::Write;
        let mut enc_z = ZlibEncoder::new(Vec::new(), Compression::default());
        enc_z.write_all(b"#EXTM3U\ncompressed.ts").unwrap();
        let mut z_payload = vec![0x01u8];
        z_payload.extend_from_slice(&enc_z.finish().unwrap());
        let z_png = make_roud_png(&z_payload);
        assert_eq!(proxy::unwrap_roud_png(&z_png, 1024), b"#EXTM3U\ncompressed.ts");

        // Cover XOR transform
        let mut buf = b"hello world!".to_vec();
        proxy::apply_xor_transform(&mut buf, b"2019", Some(5));
        assert_ne!(&buf[..5], b"hello");
        assert_eq!(&buf[5..], b" world!");
        proxy::apply_xor_transform(&mut buf, b"2019", Some(5));
        assert_eq!(&buf, b"hello world!");

        // Playback SSRF guard
        assert!(!security::is_safe_playback_url("http://127.0.0.1/stream.m3u8", true));
        assert!(!security::is_safe_playback_url("https://user:pass@cdn.example.com/a.mp4", true));
        assert!(!security::is_safe_playback_url("https://1.1.1.1/a.mp4", true));
        assert!(!security::is_safe_playback_url("file:///etc/passwd", false));

        // Parent-domain cookieShare matching (.qq.com shared from y.qq.com -> u.y.qq.com)
        let cookies = vec![plugin_runtime::StoredCookie {
            name: "qm_keyst".into(),
            value: "Q_H_L_token".into(),
            domain: ".qq.com".into(),
            path: "/".into(),
            secure: true,
            expires_ms: None,
        }];
        let share = vec![models::CookieShareRule {
            from: "y.qq.com".into(),
            to: vec!["api.example.test".into()],
            names: vec!["qm_keyst".into()],
        }];
        let target = url::Url::parse("https://api.example.test/v1").unwrap();
        let hdr = plugin_runtime::cookie_header_for_url(&cookies, &target, &share).unwrap();
        assert_eq!(hdr, "qm_keyst=Q_H_L_token");
    }

    #[test]
    fn test_idj1_quickjs_sandbox_end_to_end() {
        let tmp = std::env::temp_dir().join(format!("idj_test_{}", uuid::Uuid::new_v4().simple()));
        let eng = CoreEngine::init(tmp.clone()).unwrap();

        let archive = json!({
            "manifest": {
                "schema": 1,
                "id": "com.test.demo",
                "name": "测试影源",
                "version": "1.0.0",
                "author": { "name": "QA" },
                "type": "shortdrama",
                "adult": false,
                "minAppVersion": "1.5",
                "entry": "main.js",
                "permissions": { "http": ["example.com"], "storage": true },
                "capabilities": ["home", "detail", "play", "search"]
            },
            "files": {
                "main.js": r#"
                    export default {
                      async home() {
                        host.storage.set('seen', 'yes');
                        const doc = host.html.parse('<div class="item" data-id="42">测试剧集</div>');
                        const el = doc.selectFirst('.item');
                        const md5 = host.crypto.md5('ok');
                        return {
                          categories: [{ id: 'hot', name: '热门' }],
                          items: [{ id: el.attr('data-id'), title: el.text() + '_' + md5.slice(0, 4) }]
                        };
                      },
                      async detail(arg) {
                        return {
                          title: '测试剧集',
                          cover: '',
                          desc: '存储=' + host.storage.get('seen'),
                          lines: [{ name: '线路1', episodes: [{ id: 'ep1', name: '第1集' }] }]
                        };
                      },
                      async play() {
                        return { streams: [{ name: '1080P', url: 'https://example.com/v.mp4', format: 'mp4' }] };
                      }
                    };
                "#
            }
        });

        let install = eng.invoke("plugin.install_text", json!({ "text": archive.to_string() }));
        assert!(install.ok, "install failed: {:?}", install.error);

        let home = eng.invoke("plugin.home", json!({ "pluginId": "com.test.demo" }));
        assert!(home.ok, "home failed: {:?}", home.error);
        let items = home.data.unwrap()["items"].as_array().unwrap().clone();
        assert_eq!(items.len(), 1);
        assert!(items[0]["title"].as_str().unwrap().starts_with("测试剧集_"));

        let detail = eng.invoke("plugin.detail", json!({ "pluginId": "com.test.demo", "id": "42" }));
        assert!(detail.ok, "detail failed: {:?}", detail.error);
        assert_eq!(detail.data.unwrap()["desc"], "存储=yes");

        let play = eng.invoke("plugin.play", json!({ "pluginId": "com.test.demo", "id": "42", "episodeId": "ep1", "line": "线路1" }));
        assert!(play.ok, "play failed: {:?}", play.error);
        assert_eq!(play.data.unwrap()["streams"][0]["url"], "https://example.com/v.mp4");

        // Verify .idjbackup round-trip
        let bpath = tmp.join("test.idjbackup");
        let exp = eng.invoke("backup.export_file", json!({ "path": bpath.to_string_lossy() }));
        assert!(exp.ok);
        let imp = eng.invoke("backup.import_file", json!({ "path": bpath.to_string_lossy() }));
        assert!(imp.ok);
        let _ = std::fs::remove_dir_all(tmp);
    }

    #[test]
    fn test_m3u_and_musicfree_sandbox() {
        let m3u = "#EXTM3U\n#EXTINF:-1 group-title=\"央视\" tvg-logo=\"https://a/1.png\",CCTV-4K\nhttps://live.example.com/cctv4k.m3u8\n";
        let chs = maccms_tvbox::parse_m3u(m3u);
        assert_eq!(chs.len(), 1);
        assert_eq!(chs[0].group, "央视");
        assert_eq!(chs[0].name, "CCTV-4K");

        let tmp = std::env::temp_dir().join(format!("idj_mf_{}", uuid::Uuid::new_v4().simple()));
        let eng = CoreEngine::init(tmp.clone()).unwrap();
        let mf_js = r#"
            module.exports = {
              platform: "测试音乐源",
              version: "1.2.0",
              author: "QA",
              async search(query) {
                return { isEnd: true, data: [{ id: "t1", title: query + " - Live", artist: "Tester", album: "Demo", duration: 240 }] };
              },
              async getMediaSource(track) {
                return { url: "https://audio.example.com/" + track.id + ".flac" };
              }
            };
        "#;
        let inst = eng.invoke("music.import_script", json!({ "script": mf_js, "protocol": "musicfree" }));
        assert!(inst.ok, "mf import failed: {:?}", inst.error);
        let search = eng.invoke("music.search", json!({ "query": "富士山下" }));
        assert!(search.ok, "mf search failed: {:?}", search.error);
        let tracks = search.data.unwrap()["tracks"].as_array().unwrap().clone();
        assert_eq!(tracks.len(), 1);
        assert_eq!(tracks[0]["title"], "富士山下 - Live");
        let _ = std::fs::remove_dir_all(tmp);
    }
}
