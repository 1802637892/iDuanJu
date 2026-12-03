use crate::models::{
    AppSettings, FavoriteMedia, InstalledPlugin, LivePlaylistSource, MacCmsSite, MusicPluginConfig,
    MusicTrack, NasMusicConfig, NovelShelfEntry, PluginAccountProfile, PluginSubscription, WatchProgress,
    WebDavConfig, APP_VERSION,
};
use crate::plugin_runtime::{load_plugin_cookies, save_plugin_cookies, StoredCookie};
use base64::{
    engine::general_purpose::{STANDARD as B64, URL_SAFE_NO_PAD as B64_URL},
    Engine as _,
};
use flate2::{
    read::{DeflateDecoder, GzDecoder, ZlibDecoder},
    write::DeflateEncoder,
    Compression,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};

const IDJB_HEADER: &[u8; 5] = b"IDJB\x01";

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct PersistedState {
    #[serde(default)]
    pub plugins: Vec<InstalledPlugin>,
    #[serde(default)]
    pub subscriptions: Vec<PluginSubscription>,
    #[serde(default)]
    pub music_plugins: Vec<MusicPluginConfig>,
    #[serde(default)]
    pub maccms_sites: Vec<MacCmsSite>,
    #[serde(default)]
    pub live_sources: Vec<LivePlaylistSource>,
    #[serde(default)]
    pub history: Vec<WatchProgress>,
    #[serde(default)]
    pub favorites: Vec<FavoriteMedia>,
    #[serde(default)]
    pub music_favorites: Vec<MusicTrack>,
    #[serde(default)]
    pub account_profiles: HashMap<String, PluginAccountProfile>,
    /// PC novel shelf (`type: "novel"` plugin books opened on this device).
    #[serde(default)]
    pub novel_shelf: Vec<NovelShelfEntry>,
    #[serde(default)]
    pub settings: AppSettings,
    /// Untouched peer-platform fields carried over during two-way `.idjbackup` WebDAV sync
    /// so PC (which has no novel module) never wipes iOS/Android native blobs or novel shelves.
    #[serde(default)]
    pub remote_carryover: Value,
}

pub struct LibraryStore {
    pub data_dir: PathBuf,
    pub state_path: PathBuf,
    pub plugins_dir: PathBuf,
    pub state: PersistedState,
}

impl LibraryStore {
    pub fn open(data_dir: PathBuf) -> Result<Self, String> {
        std::fs::create_dir_all(&data_dir).map_err(|e| e.to_string())?;
        let plugins_dir = data_dir.join("plugins");
        std::fs::create_dir_all(&plugins_dir).map_err(|e| e.to_string())?;
        let state_path = data_dir.join("state.json");
        let mut state: PersistedState = if state_path.exists() {
            std::fs::read(&state_path)
                .ok()
                .and_then(|b| serde_json::from_slice(&b).ok())
                .unwrap_or_default()
        } else {
            PersistedState::default()
        };
        // Repair any legacy/portable SIDs (e.g. `plugin:<pid>:<b64>` or bare numeric Hongguo IDs)
        // imported from iOS/Android backups so clicking watch history always routes to the active plugin.
        for h in &mut state.history {
            let (norm_sid, norm_pid) = normalize_desktop_sid(&h.sid, &h.plugin_id);
            h.sid = norm_sid;
            h.plugin_id = norm_pid;
        }
        for f in &mut state.favorites {
            let (norm_sid, norm_pid) = normalize_desktop_sid(&f.sid, &f.plugin_id);
            f.sid = norm_sid;
            f.plugin_id = norm_pid;
        }
        Ok(Self {
            data_dir,
            state_path,
            plugins_dir,
            state,
        })
    }

    pub fn save(&self) -> Result<(), String> {
        let bytes = serde_json::to_vec_pretty(&self.state).map_err(|e| e.to_string())?;
        let tmp = self.state_path.with_extension("json.tmp");
        std::fs::write(&tmp, bytes).map_err(|e| e.to_string())?;
        std::fs::rename(&tmp, &self.state_path).map_err(|e| e.to_string())
    }

    pub fn plugin_dir(&self, plugin_id: &str) -> PathBuf {
        let safe: String = plugin_id
            .chars()
            .map(|c| if c.is_ascii_alphanumeric() || c == '.' || c == '-' || c == '_' { c } else { '_' })
            .collect();
        self.plugins_dir.join(safe)
    }

    pub fn write_plugin_files(
        &self,
        plugin_id: &str,
        archive_json: &str,
        files: &HashMap<String, String>,
    ) -> Result<(), String> {
        let dir = self.plugin_dir(plugin_id);
        std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
        std::fs::write(dir.join("bundle.idjplugin"), archive_json).map_err(|e| e.to_string())?;
        for (name, content) in files {
            if name.contains('/') || name.contains('\\') || name.contains("..") {
                continue;
            }
            std::fs::write(dir.join(name), content).map_err(|e| e.to_string())?;
        }
        Ok(())
    }

    pub fn read_plugin_entry(&self, plugin: &InstalledPlugin) -> Result<String, String> {
        let path = self.plugin_dir(&plugin.id).join(&plugin.manifest.entry);
        std::fs::read_to_string(&path).map_err(|e| format!("读取插件脚本失败：{}", e))
    }

    pub fn remove_plugin_dir(&self, plugin_id: &str) {
        let dir = self.plugin_dir(plugin_id);
        let _ = std::fs::remove_dir_all(dir);
    }

    /// Exports a cross-platform `.idjbackup` archive compatible with iOS/Android `AppBackup`.
    pub fn export_idjbackup(&self) -> Result<Vec<u8>, String> {
        let mut plugin_bundles = Vec::new();
        for p in &self.state.plugins {
            let dir = self.plugin_dir(&p.id);
            if let Ok(bundle_text) = std::fs::read_to_string(dir.join("bundle.idjplugin")) {
                let storage_json = std::fs::read_to_string(dir.join("storage.json")).ok();
                let secret_keys: std::collections::HashSet<&str> = p
                    .manifest
                    .settings
                    .as_deref()
                    .unwrap_or(&[])
                    .iter()
                    .filter(|s| s.kind.eq_ignore_ascii_case("secret"))
                    .map(|s| s.key.as_str())
                    .collect();
                let safe_settings: HashMap<String, String> = p
                    .settings
                    .iter()
                    .filter(|(k, _)| !secret_keys.contains(k.as_str()))
                    .map(|(k, v)| (k.clone(), v.clone()))
                    .collect();
                let cookies: Vec<Value> = load_plugin_cookies(&dir)
                    .into_iter()
                    .map(|c| {
                        json!({
                            "name": c.name,
                            "value": c.value,
                            "domain": c.domain,
                            "path": c.path,
                            "secure": c.secure,
                            "expiresEpoch": c.expires_ms.map(|ms| (ms as f64) / 1000.0)
                        })
                    })
                    .collect();
                let mut item = json!({
                    "id": p.id,
                    "enabled": p.enabled,
                    "origin": p.origin_url,
                    "bundleText": bundle_text,
                    "storageJson": storage_json
                });
                if let Some(m) = item.as_object_mut() {
                    if !safe_settings.is_empty() {
                        m.insert("settings".into(), json!(safe_settings));
                    }
                    if !p.extra_domains.is_empty() {
                        m.insert("extraDomains".into(), json!(p.extra_domains));
                    }
                    if !cookies.is_empty() {
                        m.insert("cookies".into(), json!(cookies));
                    }
                }
                plugin_bundles.push(item);
            }
        }
        let portable_accounts: HashMap<String, Value> = self
            .state
            .account_profiles
            .iter()
            .map(|(pid, acc)| {
                (
                    pid.clone(),
                    json!({
                        "id": acc.id,
                        "nickname": acc.nickname,
                        "avatarURL": acc.avatar_url,
                        "subtitle": acc.subtitle
                    }),
                )
            })
            .collect();
        let portable_mf_plugins: Vec<Value> = self
            .state
            .music_plugins
            .iter()
            .filter(|m| m.protocol == "musicfree")
            .map(|m| {
                json!({
                    "id": m.id,
                    "name": m.name,
                    "version": m.version,
                    "author": m.author,
                    "srcUrl": m.source_url,
                    "sourceURL": m.source_url,
                    "script": m.script,
                    "enabled": m.enabled,
                    "capabilities": m.capabilities,
                    "addedAtMs": m.added_at_ms
                })
            })
            .collect();
        let portable_lx_sources: Vec<Value> = self
            .state
            .music_plugins
            .iter()
            .filter(|m| m.protocol == "lx")
            .map(|m| {
                json!({
                    "id": m.id,
                    "name": m.name,
                    "version": m.version,
                    "author": m.author,
                    "sourceURL": m.source_url,
                    "script": m.script,
                    "enabled": m.enabled,
                    "addedAtMs": m.added_at_ms
                })
            })
            .collect();
        let portable_nas_configs: Vec<Value> = self
            .state
            .music_plugins
            .iter()
            .filter(|m| m.protocol == "nas")
            .filter_map(|m| {
                let n = m.nas_config.as_ref()?;
                Some(json!({
                    "id": m.id,
                    "kind": n.kind,
                    "name": m.name,
                    "serverURL": n.server_url,
                    "username": n.username,
                    "password": n.password,
                    "enabled": m.enabled
                }))
            })
            .collect();
        let portable_progress: Vec<Value> = self
            .state
            .history
            .iter()
            .map(|h| {
                json!({
                    "sid": h.sid,
                    "title": h.title,
                    "cover": h.cover,
                    "epIndex": h.ep_index,
                    "ep": h.ep,
                    "sec": h.sec,
                    "dur": h.dur,
                    "updatedAtMs": h.updated_at_ms,
                    "epTitle": h.ep_title,
                    "epGroup": h.ep_group
                })
            })
            .collect();
        let portable_favs: Vec<Value> = self
            .state
            .favorites
            .iter()
            .map(|f| {
                json!({
                    "sid": f.sid,
                    "title": f.title,
                    "cover": f.cover,
                    "updatedAtMs": f.updated_at_ms
                })
            })
            .collect();
        let portable_cms: Vec<Value> = self
            .state
            .maccms_sites
            .iter()
            .map(|s| {
                json!({
                    "key": s.key,
                    "name": s.name,
                    "api": s.api,
                    "adult": s.adult,
                    "enabled": s.enabled,
                    "origin": s.origin
                })
            })
            .collect();
        let portable_subs: Vec<Value> = self
            .state
            .subscriptions
            .iter()
            .map(|s| json!({ "url": s.url, "name": s.name }))
            .collect();
        // PC novel shelf (idj1 `type: "novel"`); phones ignore the key, PC merges it on import.
        let portable_novels: Vec<Value> = self
            .state
            .novel_shelf
            .iter()
            .map(|r| {
                json!({
                    "pluginId": r.plugin_id,
                    "bookId": r.book_id,
                    "title": r.title,
                    "author": r.author,
                    "cover": r.cover,
                    "chapterId": r.chapter_id,
                    "chapterIndex": r.chapter_index,
                    "chapterTitle": r.chapter_title,
                    "chapterCount": r.chapter_count,
                    "progressRatio": r.progress_ratio,
                    "updatedAtMs": r.updated_at_ms
                })
            })
            .collect();

        // Preserve any peer-platform carryover fields (iOS plist, Android prefs, novelFiles, etc.)
        let mut archive = if self.state.remote_carryover.is_object() {
            self.state.remote_carryover.clone()
        } else {
            json!({})
        };
        if let Some(obj) = archive.as_object_mut() {
            // iOS `AppBackup.Archive` declares these sections as non-optional dictionaries. Swift's
            // synthesized Codable ignores property defaults, so a missing key throws `keyNotFound`
            // and the phone reports 「备份文件已损坏或版本不受支持」. A desktop-first backup has no
            // peer carryover to inherit them from, so seed empty maps instead of omitting them.
            for key in ["pluginFiles", "tvboxFiles", "novelFiles"] {
                if !obj.contains_key(key) {
                    obj.insert(key.into(), json!({}));
                }
            }
            obj.insert("magic".into(), json!("idjbackup-v1"));
            obj.insert("version".into(), json!(1));
            // Match iOS Swift JSONDecoder Date & Android AppBackup.kt (seconds since 2001-01-01 Apple reference date)
            let apple_ref_sec = (chrono::Utc::now().timestamp_millis() as f64 / 1000.0) - 978_307_200.0;
            obj.insert("createdAt".into(), json!(apple_ref_sec));
            obj.insert("appVersion".into(), json!(format!("{}-desktop", APP_VERSION)));
            let mut portable = obj
                .get("portable")
                .cloned()
                .filter(|v| v.is_object())
                .unwrap_or_else(|| json!({}));
            if let Some(pobj) = portable.as_object_mut() {
                pobj.insert("progress".into(), json!(portable_progress));
                pobj.insert("favorites".into(), json!(portable_favs));
                pobj.insert("cmsSites".into(), json!(portable_cms));
                pobj.insert("pluginSubscriptions".into(), json!(portable_subs));
                pobj.insert("pluginSubs".into(), json!(portable_subs));
                pobj.insert("novelShelf".into(), json!(portable_novels));
                pobj.insert("pluginBundles".into(), json!(plugin_bundles));
                if !portable_accounts.is_empty() {
                    pobj.insert("pluginAccounts".into(), json!(portable_accounts));
                }
                pobj.insert(
                    "homePrefs".into(),
                    json!({
                        "showTVBoxTab": self.state.settings.enable_tvbox,
                        "enableCMS": self.state.settings.enable_maccms,
                        "adultChannels": self.state.settings.show_adult,
                        "adultManga": self.state.settings.show_adult,
                        "homeOrder": self.state.settings.home_source_order,
                        "homeHidden": self.state.settings.hidden_home_sources,
                        "hiddenHomeSources": self.state.settings.hidden_home_sources,
                        "homeFolders": self.state.settings.home_folders,
                        "homeAliases": self.state.settings.home_aliases,
                        "pinnedSearchSources": self.state.settings.pinned_search_sources
                    }),
                );
                if self.state.settings.show_adult {
                    pobj.insert("adultUnlocked".into(), json!(true));
                }
                let mut music_obj = pobj
                    .get("music")
                    .cloned()
                    .filter(|v| v.is_object())
                    .unwrap_or_else(|| json!({}));
                if let Some(mobj) = music_obj.as_object_mut() {
                    if !portable_mf_plugins.is_empty() {
                        mobj.insert("musicFreePlugins".into(), json!(portable_mf_plugins));
                    }
                    if !portable_lx_sources.is_empty() {
                        mobj.insert("lxSources".into(), json!(portable_lx_sources));
                    }
                    if !portable_nas_configs.is_empty() {
                        mobj.insert("nasConfigs".into(), json!(portable_nas_configs));
                    }
                    if !self.state.music_favorites.is_empty() {
                        mobj.insert("favorites".into(), json!(self.state.music_favorites));
                    }
                }
                pobj.insert("music".into(), music_obj);
                pobj.insert("desktopMusicPlugins".into(), json!(self.state.music_plugins));
                pobj.insert("desktopLiveSources".into(), json!(self.state.live_sources));
            }
            obj.insert("portable".into(), portable);
        }

        let json_bytes = serde_json::to_vec(&archive).map_err(|e| e.to_string())?;
        // RFC 1951 raw deflate — byte-for-byte compatible with iOS `NSData.compressed(using: .zlib)` & Android `Deflater(nowrap = true)`
        let mut encoder = DeflateEncoder::new(Vec::new(), Compression::default());
        encoder.write_all(&json_bytes).map_err(|e| e.to_string())?;
        let compressed = encoder.finish().map_err(|e| e.to_string())?;
        let mut out = Vec::with_capacity(IDJB_HEADER.len() + compressed.len());
        out.extend_from_slice(IDJB_HEADER);
        out.extend_from_slice(&compressed);
        Ok(out)
    }

    /// Smart-merges an `.idjbackup` binary (iOS/Android raw-deflate or legacy PC zlib) or plain JSON payload
    /// while preserving peer-platform carryover blobs (iOS plist, Android prefs, novel shelves, etc.).
    pub fn import_idjbackup(&mut self, raw: &[u8]) -> Result<Value, String> {
        let json_bytes = if raw.starts_with(IDJB_HEADER) {
            let payload = &raw[IDJB_HEADER.len()..];
            // 1) Try RFC 1951 raw deflate first (iOS AppBackup.swift + Android AppBackup.kt + PC v1.0.4+)
            let mut buf = Vec::new();
            let raw_ok = DeflateDecoder::new(payload).read_to_end(&mut buf).is_ok() && !buf.is_empty();
            if raw_ok {
                buf
            } else {
                // 2) Fallback: zlib-wrapped deflate (PC v1.0.3 legacy backups)
                let mut zbuf = Vec::new();
                if ZlibDecoder::new(payload).read_to_end(&mut zbuf).is_ok() && !zbuf.is_empty() {
                    zbuf
                } else {
                    // 3) Fallback: gzip
                    let mut gbuf = Vec::new();
                    GzDecoder::new(payload)
                        .read_to_end(&mut gbuf)
                        .map_err(|e| format!("备份文件解压失败（已尝试 raw-deflate / zlib / gzip）：{}", e))?;
                    gbuf
                }
            }
        } else if raw.starts_with(&[0x1f, 0x8b]) {
            let mut gbuf = Vec::new();
            GzDecoder::new(raw)
                .read_to_end(&mut gbuf)
                .map_err(|e| format!("Gzip 备份解压失败：{}", e))?;
            gbuf
        } else {
            // Strip optional UTF-8 BOM from plain JSON backups
            raw.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(raw).to_vec()
        };
        let archive: Value =
            serde_json::from_slice(&json_bytes).map_err(|e| format!("备份 JSON 解析失败：{}", e))?;
        if archive.get("magic").and_then(|v| v.as_str()) != Some("idjbackup-v1") {
            return Err("不是有效的 .idjbackup 备份文件".to_string());
        }

        // Preserve peer-platform blobs intact
        self.state.remote_carryover = archive.clone();

        let mut merged_plugins = 0usize;
        let mut merged_subs = 0usize;
        let mut merged_history = 0usize;
        let mut merged_favs = 0usize;
        let mut merged_cms = 0usize;
        let mut merged_music = 0usize;
        let mut merged_novels = 0usize;

        if let Some(portable) = archive.get("portable") {
            if let Some(arr) = portable.get("pluginBundles").and_then(|v| v.as_array()) {
                for item in arr {
                    if let Some(bundle_text) = item.get("bundleText").and_then(|v| v.as_str()) {
                        if let Ok(parsed) = serde_json::from_str::<crate::models::PluginArchive>(bundle_text) {
                            let id = parsed.manifest.id.clone();
                            let enabled = item.get("enabled").and_then(|v| v.as_bool()).unwrap_or(true);
                            let origin = item.get("origin").and_then(|v| v.as_str()).map(|s| s.to_string());
                            let _ = self.write_plugin_files(&id, bundle_text, &parsed.files);
                            let dir = self.plugin_dir(&id);
                            if let Some(st) = item.get("storageJson").and_then(|v| v.as_str()) {
                                let _ = std::fs::write(dir.join("storage.json"), st);
                            }
                            // Merge portable cookies (supports both Apple `expiresEpoch` sec and `expiresMs`)
                            if let Some(ck_arr) = item.get("cookies").and_then(|v| v.as_array()) {
                                let mut cookies = load_plugin_cookies(&dir);
                                for ck in ck_arr {
                                    let name = ck.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string();
                                    let value = ck.get("value").and_then(|v| v.as_str()).unwrap_or("").to_string();
                                    let domain = ck.get("domain").and_then(|v| v.as_str()).unwrap_or("").to_string();
                                    if name.is_empty() || domain.is_empty() {
                                        continue;
                                    }
                                    let path = ck.get("path").and_then(|v| v.as_str()).unwrap_or("/").to_string();
                                    let secure = ck.get("secure").and_then(|v| v.as_bool()).unwrap_or(false);
                                    let expires_ms = ck
                                        .get("expiresMs")
                                        .and_then(|v| v.as_i64())
                                        .or_else(|| {
                                            ck.get("expiresEpoch")
                                                .and_then(|v| v.as_f64())
                                                .map(|sec| (sec * 1000.0) as i64)
                                        });
                                    cookies.retain(|c| !(c.name == name && c.domain == domain && c.path == path));
                                    cookies.push(StoredCookie {
                                        name,
                                        value,
                                        domain,
                                        path,
                                        secure,
                                        expires_ms,
                                    });
                                }
                                save_plugin_cookies(&dir, &cookies, true);
                            }
                            let incoming_settings: HashMap<String, String> = item
                                .get("settings")
                                .and_then(|v| v.as_object())
                                .map(|m| {
                                    m.iter()
                                        .filter_map(|(k, v)| v.as_str().map(|s| (k.clone(), s.to_string())))
                                        .collect()
                                })
                                .unwrap_or_default();
                            let incoming_domains: Vec<String> = item
                                .get("extraDomains")
                                .and_then(|v| v.as_array())
                                .map(|a| {
                                    a.iter()
                                        .filter_map(|x| x.as_str().map(|s| s.to_string()))
                                        .collect()
                                })
                                .unwrap_or_default();
                            if let Some(existing) = self.state.plugins.iter_mut().find(|p| p.id == id) {
                                existing.manifest = parsed.manifest;
                                existing.enabled = enabled;
                                if existing.origin_url.is_none() {
                                    existing.origin_url = origin;
                                }
                                for (k, v) in incoming_settings {
                                    existing.settings.entry(k).or_insert(v);
                                }
                                for d in incoming_domains {
                                    if !existing.extra_domains.iter().any(|x| x.eq_ignore_ascii_case(&d)) {
                                        existing.extra_domains.push(d);
                                    }
                                }
                                existing.cached_categories.clear();
                            } else {
                                self.state.plugins.push(InstalledPlugin {
                                    id,
                                    manifest: parsed.manifest,
                                    enabled,
                                    origin_url: origin,
                                    settings: incoming_settings,
                                    extra_domains: incoming_domains,
                                    cached_categories: Vec::new(),
                                    installed_at_ms: chrono::Utc::now().timestamp_millis(),
                                    last_latency_ms: None,
                                    last_error: None,
                                });
                            }
                            merged_plugins += 1;
                        }
                    }
                }
            }
            // Support BOTH canonical mobile key `pluginSubscriptions` AND legacy PC key `pluginSubs`
            for sub_key in ["pluginSubscriptions", "pluginSubs"] {
                if let Some(arr) = portable.get(sub_key).and_then(|v| v.as_array()) {
                    for item in arr {
                        let url = item.get("url").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
                        if url.is_empty() {
                            continue;
                        }
                        let name = item.get("name").and_then(|v| v.as_str()).unwrap_or(&url).to_string();
                        if !self.state.subscriptions.iter().any(|s| s.url == url) {
                            self.state.subscriptions.push(PluginSubscription {
                                url,
                                name,
                                updated_at_ms: chrono::Utc::now().timestamp_millis(),
                                plugin_count: 0,
                                cms_count: 0,
                            });
                            merged_subs += 1;
                        }
                    }
                }
            }
            if let Some(acc_map) = portable.get("pluginAccounts").and_then(|v| v.as_object()) {
                for (pid, val) in acc_map {
                    let nickname = val.get("nickname").and_then(|v| v.as_str()).unwrap_or("").to_string();
                    if nickname.is_empty() {
                        continue;
                    }
                    let prof = PluginAccountProfile {
                        id: val.get("id").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                        nickname,
                        avatar_url: val
                            .get("avatarURL")
                            .or_else(|| val.get("avatarUrl"))
                            .and_then(|v| v.as_str())
                            .unwrap_or("")
                            .to_string(),
                        subtitle: val.get("subtitle").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                        ..Default::default()
                    };
                    self.state.account_profiles.entry(pid.clone()).or_insert(prof);
                }
            }
            if let Some(arr) = portable.get("progress").and_then(|v| v.as_array()) {
                for item in arr {
                    let raw_sid = item.get("sid").and_then(|v| v.as_str()).unwrap_or("").to_string();
                    if raw_sid.is_empty() {
                        continue;
                    }
                    let (sid, plugin_id) = normalize_desktop_sid(&raw_sid, "");
                    let updated = item.get("updatedAtMs").and_then(|v| v.as_i64()).unwrap_or(0);
                    let entry = WatchProgress {
                        sid: sid.clone(),
                        plugin_id,
                        title: item.get("title").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                        cover: item.get("cover").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                        ep_index: item.get("epIndex").and_then(|v| v.as_u64()).unwrap_or(0) as usize,
                        ep: item.get("ep").and_then(|v| v.as_u64()).unwrap_or(1) as usize,
                        sec: item.get("sec").and_then(|v| v.as_f64()).unwrap_or(0.0),
                        dur: item.get("dur").and_then(|v| v.as_f64()).unwrap_or(0.0),
                        updated_at_ms: updated,
                        ep_title: item.get("epTitle").and_then(|v| v.as_str()).map(|s| s.to_string()),
                        ep_group: item.get("epGroup").and_then(|v| v.as_str()).map(|s| s.to_string()),
                    };
                    if let Some(ex) = self.state.history.iter_mut().find(|h| h.sid == sid) {
                        if updated >= ex.updated_at_ms {
                            *ex = entry;
                        }
                    } else {
                        self.state.history.push(entry);
                    }
                    merged_history += 1;
                }
            }
            if let Some(arr) = portable.get("favorites").and_then(|v| v.as_array()) {
                for item in arr {
                    let raw_sid = item.get("sid").and_then(|v| v.as_str()).unwrap_or("").to_string();
                    if raw_sid.is_empty() {
                        continue;
                    }
                    let (sid, plugin_id) = normalize_desktop_sid(&raw_sid, "");
                    if !self.state.favorites.iter().any(|f| f.sid == sid) {
                        self.state.favorites.push(FavoriteMedia {
                            sid: sid.clone(),
                            plugin_id,
                            title: item.get("title").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                            cover: item.get("cover").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                            updated_at_ms: item.get("updatedAtMs").and_then(|v| v.as_i64()).unwrap_or(0),
                        });
                        merged_favs += 1;
                    }
                }
            }
            if let Some(arr) = portable.get("cmsSites").and_then(|v| v.as_array()) {
                for item in arr {
                    if let Ok(site) = serde_json::from_value::<MacCmsSite>(item.clone()) {
                        if !self.state.maccms_sites.iter().any(|s| s.api == site.api) {
                            self.state.maccms_sites.push(site);
                            merged_cms += 1;
                        }
                    }
                }
            }
            if let Some(music) = portable.get("music").and_then(|v| v.as_object()) {
                if let Some(mf_arr) = music.get("musicFreePlugins").and_then(|v| v.as_array()) {
                    for item in mf_arr {
                        let id = item.get("id").and_then(|v| v.as_str()).unwrap_or("").to_string();
                        let name = item.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string();
                        let script = item.get("script").and_then(|v| v.as_str()).unwrap_or("").to_string();
                        if id.is_empty() || script.is_empty() {
                            continue;
                        }
                        let src_url = item
                            .get("sourceURL")
                            .or_else(|| item.get("srcUrl"))
                            .and_then(|v| v.as_str())
                            .map(|s| s.to_string());
                        let added_at = item.get("addedAtMs").and_then(|v| v.as_i64()).unwrap_or(0);
                        let cfg = MusicPluginConfig {
                            id: id.clone(),
                            protocol: "musicfree".into(),
                            name: if name.is_empty() { id.clone() } else { name.clone() },
                            version: item.get("version").and_then(|v| v.as_str()).unwrap_or("1.0").to_string(),
                            author: item.get("author").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                            source_url: src_url.clone(),
                            script,
                            enabled: item.get("enabled").and_then(|v| v.as_bool()).unwrap_or(true),
                            capabilities: item
                                .get("capabilities")
                                .and_then(|v| v.as_array())
                                .map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect())
                                .unwrap_or_default(),
                            nas_config: None,
                            added_at_ms: added_at,
                            last_error: None,
                        };
                        let existing_idx = self.state.music_plugins.iter().position(|m| {
                            m.protocol == "musicfree"
                                && (m.id == cfg.id
                                    || (src_url.is_some() && m.source_url == src_url)
                                    || m.name.eq_ignore_ascii_case(&cfg.name))
                        });
                        if let Some(i) = existing_idx {
                            if added_at >= self.state.music_plugins[i].added_at_ms {
                                self.state.music_plugins[i] = cfg;
                            }
                        } else {
                            self.state.music_plugins.push(cfg);
                            merged_music += 1;
                        }
                    }
                }
                if let Some(lx_arr) = music.get("lxSources").and_then(|v| v.as_array()) {
                    for item in lx_arr {
                        let id = item.get("id").and_then(|v| v.as_str()).unwrap_or("").to_string();
                        let script = item.get("script").and_then(|v| v.as_str()).unwrap_or("").to_string();
                        if id.is_empty() || script.is_empty() {
                            continue;
                        }
                        if !self.state.music_plugins.iter().any(|m| m.protocol == "lx" && m.id == id) {
                            self.state.music_plugins.push(MusicPluginConfig {
                                id: id.clone(),
                                protocol: "lx".into(),
                                name: item.get("name").and_then(|v| v.as_str()).unwrap_or(&id).to_string(),
                                version: item.get("version").and_then(|v| v.as_str()).unwrap_or("1.0").to_string(),
                                author: item.get("author").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                                source_url: item.get("sourceURL").and_then(|v| v.as_str()).map(|s| s.to_string()),
                                script,
                                enabled: item.get("enabled").and_then(|v| v.as_bool()).unwrap_or(true),
                                capabilities: vec!["resolve".into()],
                                nas_config: None,
                                added_at_ms: item.get("addedAtMs").and_then(|v| v.as_i64()).unwrap_or(0),
                                last_error: None,
                            });
                            merged_music += 1;
                        }
                    }
                }
                if let Some(nas_arr) = music.get("nasConfigs").and_then(|v| v.as_array()) {
                    for item in nas_arr {
                        let server_url = item
                            .get("serverURL")
                            .or_else(|| item.get("serverUrl"))
                            .and_then(|v| v.as_str())
                            .unwrap_or("")
                            .trim()
                            .to_string();
                        if server_url.is_empty() {
                            continue;
                        }
                        let kind = item
                            .get("kind")
                            .and_then(|v| v.as_str())
                            .unwrap_or("navidrome")
                            .to_ascii_lowercase();
                        let name = item
                            .get("name")
                            .and_then(|v| v.as_str())
                            .filter(|s| !s.trim().is_empty())
                            .unwrap_or(&kind)
                            .to_string();
                        let username = item.get("username").and_then(|v| v.as_str()).unwrap_or("").to_string();
                        let password = item.get("password").and_then(|v| v.as_str()).unwrap_or("").to_string();
                        let enabled = item.get("enabled").and_then(|v| v.as_bool()).unwrap_or(true);
                        let id = item
                            .get("id")
                            .and_then(|v| v.as_str())
                            .filter(|s| !s.is_empty())
                            .map(|s| s.to_string())
                            .unwrap_or_else(|| format!("nas_{}", uuid::Uuid::new_v4().simple()));
                        let dup = self.state.music_plugins.iter().any(|m| {
                            m.protocol == "nas"
                                && (m.id == id
                                    || m.nas_config.as_ref().is_some_and(|n| {
                                        n.kind.eq_ignore_ascii_case(&kind)
                                            && n.server_url.trim_end_matches('/')
                                                == server_url.trim_end_matches('/')
                                    }))
                        });
                        if !dup {
                            self.state.music_plugins.push(MusicPluginConfig {
                                id,
                                protocol: "nas".into(),
                                name,
                                version: "1.0.0".into(),
                                author: format!("个人 NAS · {}", kind),
                                source_url: Some(server_url.clone()),
                                script: String::new(),
                                enabled,
                                capabilities: vec!["search".into(), "mediaSource".into(), kind.clone()],
                                nas_config: Some(NasMusicConfig {
                                    kind,
                                    server_url,
                                    username,
                                    password,
                                }),
                                added_at_ms: chrono::Utc::now().timestamp_millis(),
                                last_error: None,
                            });
                            merged_music += 1;
                        }
                    }
                }
                if let Some(fav_arr) = music.get("favorites").and_then(|v| v.as_array()) {
                    for item in fav_arr {
                        let parsed_track = serde_json::from_value::<MusicTrack>(item.clone()).ok().or_else(|| {
                            // Mobile `MusicTrackItem` schema compatibility (`sourceId`, `source`, `coverURL`, `durationSec`)
                            let title = item.get("title").and_then(|v| v.as_str()).unwrap_or("").to_string();
                            let id = item
                                .get("sourceId")
                                .or_else(|| item.get("id"))
                                .and_then(|v| v.as_str())
                                .unwrap_or("")
                                .to_string();
                            if id.is_empty() || title.is_empty() {
                                return None;
                            }
                            let platform = item
                                .get("source")
                                .or_else(|| item.get("platform"))
                                .and_then(|v| v.as_str())
                                .unwrap_or("music")
                                .to_string();
                            let plugin_id = item
                                .get("pluginId")
                                .and_then(|v| v.as_str())
                                .unwrap_or(&platform)
                                .to_string();
                            let cover = item
                                .get("coverURL")
                                .or_else(|| item.get("cover"))
                                .and_then(|v| v.as_str())
                                .unwrap_or("")
                                .to_string();
                            let dur_ms = item
                                .get("durationMs")
                                .and_then(|v| v.as_i64())
                                .or_else(|| {
                                    item.get("durationSec")
                                        .and_then(|v| v.as_f64())
                                        .map(|sec| (sec * 1000.0) as i64)
                                })
                                .unwrap_or(0);
                            Some(MusicTrack {
                                id,
                                plugin_id,
                                platform,
                                title,
                                artist: item.get("artist").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                                album: item.get("album").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                                cover,
                                duration_ms: dur_ms,
                                quality_label: item
                                    .get("qualityLabel")
                                    .and_then(|v| v.as_str())
                                    .unwrap_or("")
                                    .to_string(),
                                entitlement: item
                                    .get("entitlement")
                                    .and_then(|v| v.as_str())
                                    .unwrap_or("full")
                                    .to_string(),
                                extra_hash: item.get("extraHash").and_then(|v| v.as_str()).map(|s| s.to_string()),
                                ..Default::default()
                            })
                        });
                        if let Some(tr) = parsed_track {
                            if !tr.id.is_empty()
                                && !self
                                    .state
                                    .music_favorites
                                    .iter()
                                    .any(|f| f.id == tr.id && f.platform == tr.platform)
                            {
                                self.state.music_favorites.push(tr);
                            }
                        }
                    }
                }
            }
            if let Some(arr) = portable.get("desktopMusicPlugins").and_then(|v| v.as_array()) {
                for item in arr {
                    if let Ok(cfg) = serde_json::from_value::<MusicPluginConfig>(item.clone()) {
                        if !self.state.music_plugins.iter().any(|m| m.id == cfg.id) {
                            self.state.music_plugins.push(cfg);
                            merged_music += 1;
                        }
                    }
                }
            }
            if let Some(arr) = portable.get("desktopLiveSources").and_then(|v| v.as_array()) {
                for item in arr {
                    if let Ok(src) = serde_json::from_value::<LivePlaylistSource>(item.clone()) {
                        if !self.state.live_sources.iter().any(|l| l.url == src.url) {
                            self.state.live_sources.push(src);
                        }
                    }
                }
            }
            if portable.get("adultUnlocked").and_then(|v| v.as_bool()) == Some(true) {
                self.state.settings.show_adult = true;
            }
            if let Some(hp) = portable.get("homePrefs").and_then(|v| v.as_object()) {
                if hp.get("enableCMS").and_then(|v| v.as_bool()) == Some(true) {
                    self.state.settings.enable_maccms = true;
                }
                if hp.get("showTVBoxTab").and_then(|v| v.as_bool()) == Some(true) {
                    self.state.settings.enable_tvbox = true;
                }
                if let Some(arr) = hp.get("homeOrder").and_then(|v| v.as_array()) {
                    let order: Vec<String> = arr
                        .iter()
                        .filter_map(|v| v.as_str().map(|s| s.to_string()))
                        .collect();
                    if !order.is_empty() {
                        self.state.settings.home_source_order = order;
                    }
                }
                if let Some(arr) = hp
                    .get("homeHidden")
                    .or_else(|| hp.get("hiddenHomeSources"))
                    .and_then(|v| v.as_array())
                {
                    let hidden: Vec<String> = arr
                        .iter()
                        .filter_map(|v| v.as_str().map(|s| s.to_string()))
                        .collect();
                    if !hidden.is_empty() {
                        self.state.settings.hidden_home_sources = hidden;
                    }
                }
                if let Some(folders_val) = hp.get("homeFolders") {
                    if let Ok(mut folders) = serde_json::from_value::<Vec<crate::models::HomeFolderConfig>>(folders_val.clone()) {
                        for f in &mut folders {
                            f.source_keys = f
                                .source_keys
                                .iter()
                                .map(|k| {
                                    k.trim()
                                        .trim_start_matches("site:")
                                        .trim_start_matches("plugin:")
                                        .trim_start_matches("cms:")
                                        .to_string()
                                })
                                .filter(|k| !k.is_empty())
                                .collect();
                            if let Some(last) = &f.last_active_key {
                                f.last_active_key = Some(
                                    last.trim()
                                        .trim_start_matches("site:")
                                        .trim_start_matches("plugin:")
                                        .trim_start_matches("cms:")
                                        .to_string(),
                                );
                            }
                        }
                        folders.retain(|f| !f.source_keys.is_empty());
                        if !folders.is_empty() {
                            self.state.settings.home_folders = folders;
                        }
                    }
                }
                if let Some(aliases_obj) = hp.get("homeAliases").and_then(|v| v.as_object()) {
                    for (k, v) in aliases_obj {
                        if let Some(s) = v.as_str() {
                            let nk = k
                                .trim()
                                .trim_start_matches("site:")
                                .trim_start_matches("plugin:")
                                .trim_start_matches("cms:")
                                .to_string();
                            if !nk.is_empty() && !s.trim().is_empty() {
                                self.state.settings.home_aliases.insert(nk, s.trim().to_string());
                            }
                        }
                    }
                }
                if let Some(arr) = hp.get("pinnedSearchSources").and_then(|v| v.as_array()) {
                    let pinned: Vec<String> = arr
                        .iter()
                        .filter_map(|v| v.as_str().map(|s| s.trim_start_matches("plugin:").trim_start_matches("cms:").to_string()))
                        .filter(|s| !s.is_empty())
                        .collect();
                    if !pinned.is_empty() {
                        self.state.settings.pinned_search_sources = pinned;
                    }
                }
            }
        }
        // Novel shelf merge: identity (pluginId, bookId), newest read position wins.
        if let Some(arr) = archive
            .get("portable")
            .and_then(|p| p.get("novelShelf"))
            .and_then(|v| v.as_array())
        {
            for item in arr {
                let plugin_id = item.get("pluginId").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
                let book_id = item.get("bookId").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
                let title = item.get("title").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
                if plugin_id.is_empty() || book_id.is_empty() || title.is_empty() {
                    continue;
                }
                let incoming = NovelShelfEntry {
                    plugin_id: plugin_id.clone(),
                    book_id: book_id.clone(),
                    title,
                    author: item.get("author").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                    cover: item.get("cover").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                    chapter_id: item.get("chapterId").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                    chapter_index: item.get("chapterIndex").and_then(|v| v.as_i64()).unwrap_or(0) as i32,
                    chapter_title: item.get("chapterTitle").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                    chapter_count: item.get("chapterCount").and_then(|v| v.as_i64()).unwrap_or(0) as i32,
                    progress_ratio: item.get("progressRatio").and_then(|v| v.as_f64()).unwrap_or(0.0),
                    updated_at_ms: item.get("updatedAtMs").and_then(|v| v.as_i64()).unwrap_or(0),
                };
                match self
                    .state
                    .novel_shelf
                    .iter_mut()
                    .find(|r| r.plugin_id == plugin_id && r.book_id == book_id)
                {
                    Some(cur) => {
                        if incoming.updated_at_ms >= cur.updated_at_ms {
                            *cur = incoming;
                            merged_novels += 1;
                        }
                    }
                    None => {
                        self.state.novel_shelf.push(incoming);
                        merged_novels += 1;
                    }
                }
            }
        }
        self.save()?;
        Ok(json!({
            "plugins": merged_plugins,
            "subscriptions": merged_subs,
            "history": merged_history,
            "favorites": merged_favs,
            "cmsSites": merged_cms,
            "musicPlugins": merged_music,
            "novelShelf": merged_novels
        }))
    }
}

pub async fn webdav_sync_push(cfg: &WebDavConfig, payload: Vec<u8>) -> Result<(), String> {
    let target = format!(
        "{}/{}",
        cfg.url.trim_end_matches('/'),
        cfg.remote_path.trim_start_matches('/')
    );
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(25))
        .build()
        .map_err(|e| e.to_string())?;
    let auth = B64.encode(format!("{}:{}", cfg.username, cfg.password));
    let resp = client
        .put(&target)
        .header("Authorization", format!("Basic {}", auth))
        .header("Content-Type", "application/octet-stream")
        .body(payload)
        .send()
        .await
        .map_err(|e| format!("WebDAV 上传失败：{}", e))?;
    if !resp.status().is_success() {
        return Err(format!("WebDAV 上传返回 HTTP {}", resp.status()));
    }
    Ok(())
}

pub async fn webdav_sync_pull(cfg: &WebDavConfig) -> Result<Option<Vec<u8>>, String> {
    let target = format!(
        "{}/{}",
        cfg.url.trim_end_matches('/'),
        cfg.remote_path.trim_start_matches('/')
    );
    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(25))
        .build()
        .map_err(|e| e.to_string())?;
    let auth = B64.encode(format!("{}:{}", cfg.username, cfg.password));
    let resp = client
        .get(&target)
        .header("Authorization", format!("Basic {}", auth))
        .send()
        .await
        .map_err(|e| format!("WebDAV 拉取失败：{}", e))?;
    if resp.status().as_u16() == 404 {
        return Ok(None);
    }
    if !resp.status().is_success() {
        return Err(format!("WebDAV 拉取返回 HTTP {}", resp.status()));
    }
    let bytes = resp.bytes().await.map_err(|e| e.to_string())?;
    Ok(Some(bytes.to_vec()))
}

pub fn read_file_bytes(path: &Path) -> Result<Vec<u8>, String> {
    std::fs::read(path).map_err(|e| format!("读取文件失败：{}", e))
}

/// Normalizes cross-platform portable watch-history/favorite SIDs into Desktop's `<pluginId>:<rawId>` form.
/// Handles:
/// - iOS/Android portable plugin SID: `plugin:<pluginId>:<base64url(rawId)>`
/// - Legacy bare numeric Hongguo SID: `7451234567890` -> `com.iduanju.hongguo:7451234567890`
/// - Already-normalized Desktop SID: `<pluginId>:<rawId>`
pub fn normalize_desktop_sid(raw_sid: &str, existing_plugin_id: &str) -> (String, String) {
    let trimmed = raw_sid.trim();
    if let Some(rest) = trimmed.strip_prefix("plugin:") {
        let mut parts = rest.splitn(2, ':');
        if let (Some(pid), Some(b64_id)) = (parts.next(), parts.next()) {
            if !pid.is_empty() && !b64_id.is_empty() {
                if let Ok(bytes) = B64_URL.decode(b64_id).or_else(|_| B64.decode(b64_id)) {
                    if let Ok(decoded) = String::from_utf8(bytes) {
                        if !decoded.is_empty() {
                            return (format!("{}:{}", pid, decoded), pid.to_string());
                        }
                    }
                }
                return (format!("{}:{}", pid, b64_id), pid.to_string());
            }
        }
    }
    if !trimmed.is_empty() && trimmed.chars().all(|c| c.is_ascii_digit()) {
        let pid = "com.iduanju.hongguo".to_string();
        return (format!("{}:{}", pid, trimmed), pid);
    }
    if let Some(rest) = trimmed.strip_prefix("cms:") {
        if let Some((key, _)) = rest.split_once(':') {
            return (trimmed.to_string(), format!("cms:{}", key));
        }
    }
    let pid = if !existing_plugin_id.is_empty() && existing_plugin_id != "plugin" {
        existing_plugin_id.to_string()
    } else {
        trimmed.split(':').next().unwrap_or("").to_string()
    };
    (trimmed.to_string(), pid)
}

#[cfg(test)]
mod sid_tests {
    use super::*;

    #[test]
    fn normalizes_portable_plugin_and_legacy_hongguo_sids() {
        let b64 = B64_URL.encode("7451234567890");
        let portable = format!("plugin:com.iduanju.hongguo:{}", b64);
        assert_eq!(
            normalize_desktop_sid(&portable, "plugin"),
            ("com.iduanju.hongguo:7451234567890".into(), "com.iduanju.hongguo".into())
        );
        assert_eq!(
            normalize_desktop_sid("7451234567890", ""),
            ("com.iduanju.hongguo:7451234567890".into(), "com.iduanju.hongguo".into())
        );
        assert_eq!(
            normalize_desktop_sid("com.iduanju.hongguo:7451234567890", "com.iduanju.hongguo"),
            ("com.iduanju.hongguo:7451234567890".into(), "com.iduanju.hongguo".into())
        );
    }
}
