use crate::crypto_host::decode_bytes;
use crate::library::{read_file_bytes, LibraryStore};
use crate::maccms_tvbox::{
    maccms_category, maccms_detail, maccms_home, maccms_search, normalize_maccms_api, parse_m3u,
    parse_tvbox_json, probe_stream_latency,
};
use crate::models::{
    ActorProfileResult, ActorRankPage, CategoryDef, CelebrityItem, ComicChapter,
    ComicImageItem, ComicPagesResult, CoreLogEntry, DanmakuItem, DetailBlock, EpisodeItem,
    FavoriteMedia, FilterOption, FilterPanelResult, FilterRow, HomeResult, InstalledPlugin,
    LivePlaylistSource, LyricsResult, MacCmsSite, MediaDetail, MediaItem, MusicChart,
    MusicPlaylist, MusicPluginConfig, MusicResolveResult, MusicTrack, NasMusicConfig, PageResult,
    PlayLine, PlayResult, NovelShelfEntry, PluginAccountProfile, PluginArchive, PluginManifest,
    PluginSubscription, PluginType, RankedActorItem, RpcResponse, StreamItem, SubtitleItem,
    WatchProgress, WebDavConfig, APP_VERSION, PLUGIN_COMPAT_VERSION,
};
use crate::music_runtime::{
    fetch_lrclib_lyrics, invoke_lx_source, invoke_musicfree, nas_fetch_tracks, nas_resolve_stream,
    parse_lx_header,
};
use crate::plugin_runtime::{
    clear_plugin_cookies, cookie_header_for_url, import_raw_cookies, invoke_idj1,
    load_plugin_cookies, LogSink,
};
use crate::proxy::{ProxyServer, ProxyTicket};
use crate::security::{is_blocked_private_host, is_safe_playback_url, validate_manifest, DomainPolicy};
use crate::settings_patch::apply_settings_patch;
use crate::sync::base::delete_base;
use crate::sync::flow::run_webdav_sync;
use futures_util::future::join_all;
use parking_lot::RwLock;
use regex::Regex;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet, VecDeque};
use std::path::PathBuf;
use std::sync::Arc;
use url::Url;

pub struct CoreEngine {
    pub rt: tokio::runtime::Runtime,
    pub store: Arc<RwLock<LibraryStore>>,
    pub plugins_dir: PathBuf,
    pub proxy: ProxyServer,
    pub logs: Arc<RwLock<VecDeque<CoreLogEntry>>>,
}

impl CoreEngine {
    pub fn init(data_dir: PathBuf) -> Result<Self, String> {
        let rt = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .worker_threads(6)
            .build()
            .map_err(|e| format!("Tokio 启动失败：{}", e))?;
        let store = LibraryStore::open(data_dir)?;
        let plugins_dir = store.plugins_dir.clone();
        let proxy = rt.block_on(ProxyServer::start())?;
        let logs = Arc::new(RwLock::new(VecDeque::with_capacity(400)));
        let engine = Self {
            rt,
            store: Arc::new(RwLock::new(store)),
            plugins_dir,
            proxy,
            logs,
        };
        engine.push_log(
            "core",
            "OK",
            &format!(
                "iDuanJu Desktop Core v{} 启动完成，本地流媒体/图片代理监听 127.0.0.1:{}",
                APP_VERSION, engine.proxy.port
            ),
        );
        Ok(engine)
    }

    pub fn push_log(&self, scope: &str, level: &str, msg: &str) {
        let mut q = self.logs.write();
        if q.len() >= 400 {
            q.pop_front();
        }
        q.push_back(CoreLogEntry {
            ts_ms: chrono::Utc::now().timestamp_millis(),
            scope: scope.to_string(),
            level: level.to_string(),
            message: msg.to_string(),
        });
    }

    pub(crate) fn log_sink(&self) -> LogSink {
        let logs = self.logs.clone();
        Arc::new(move |scope: &str, level: &str, msg: &str| {
            let mut q = logs.write();
            if q.len() >= 400 {
                q.pop_front();
            }
            q.push_back(CoreLogEntry {
                ts_ms: chrono::Utc::now().timestamp_millis(),
                scope: scope.to_string(),
                level: level.to_string(),
                message: msg.to_string(),
            });
        })
    }

    pub fn invoke(&self, method: &str, params: Value) -> RpcResponse {
        match self.rt.block_on(self.dispatch(method, params)) {
            Ok(v) => RpcResponse::success(v),
            Err((code, msg)) => {
                self.push_log("rpc", "ERR", &format!("{} -> [{}] {}", method, code, msg));
                RpcResponse::fail(code, msg)
            }
        }
    }

    async fn dispatch(&self, method: &str, p: Value) -> Result<Value, (String, String)> {
        let str_p = |k: &str| -> String {
            p.get(k)
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim()
                .to_string()
        };

        match method {
            "core.status" => {
                let s = self.store.read();
                let idj_music = s
                    .state
                    .plugins
                    .iter()
                    .filter(|x| x.manifest.kind == PluginType::Music)
                    .count();
                Ok(json!({
                    "appVersion": APP_VERSION,
                    "pluginCompatVersion": PLUGIN_COMPAT_VERSION,
                    "proxyPort": self.proxy.port,
                    "pluginCount": s.state.plugins.len(),
                    "musicPluginCount": s.state.music_plugins.len() + idj_music,
                    "maccmsCount": s.state.maccms_sites.len(),
                    "liveSourceCount": s.state.live_sources.len(),
                    "settings": s.state.settings
                }))
            }
            "logs.list" => {
                let scope = str_p("scope");
                let list: Vec<CoreLogEntry> = self
                    .logs
                    .read()
                    .iter()
                    .filter(|e| scope.is_empty() || e.scope == scope)
                    .cloned()
                    .collect();
                Ok(json!(list))
            }
            "logs.clear" => {
                self.logs.write().clear();
                Ok(json!(true))
            }
            "proxy.prefetch" => {
                let target = str_p("url");
                if !target.is_empty() {
                    let proxy = self.proxy.clone();
                    tokio::spawn(async move {
                        proxy.prefetch_stream(&target).await;
                    });
                }
                Ok(json!(true))
            }
            "proxy.prefetch_images" => {
                let urls: Vec<String> = p
                    .get("urls")
                    .and_then(|v| v.as_array())
                    .map(|arr| {
                        arr.iter()
                            .filter_map(|v| v.as_str().map(|s| s.to_string()))
                            .collect()
                    })
                    .unwrap_or_default();
                let queued = self.proxy.prefetch_images(urls);
                Ok(json!({ "queued": queued }))
            }
            "proxy.clear_cache" => {
                self.proxy.clear_prefetch_caches();
                Ok(json!(true))
            }

            // -------- Settings & Library --------
            "settings.get" => Ok(json!(self.store.read().state.settings)),
            "settings.update" => {
                // 按字段更新：只覆盖传来的键，避免同步期间被界面手里的旧整份设置覆盖
                let mut s = self.store.write();
                let next = apply_settings_patch(&s.state.settings, &p).map_err(|e| ("E_PARSE".into(), e))?;
                let webdav_cleared = s.state.settings.webdav.is_some() && next.webdav.is_none();
                s.state.settings = next.clone();
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                if webdav_cleared {
                    delete_base(&s.data_dir).map_err(|e| ("E_IO".into(), e))?;
                }
                Ok(json!(next))
            }
            "library.snapshot" => {
                let s = self.store.read();
                Ok(json!({
                    "plugins": s.state.plugins,
                    "subscriptions": s.state.subscriptions,
                    "musicPlugins": s.state.music_plugins,
                    "maccmsSites": s.state.maccms_sites,
                    "liveSources": s.state.live_sources,
                    "history": s.state.history,
                    "favorites": s.state.favorites,
                    "musicFavorites": s.state.music_favorites,
                    "accountProfiles": s.state.account_profiles,
                    "settings": s.state.settings
                }))
            }
            "history.upsert" => {
                let item: WatchProgress = serde_json::from_value(p)
                    .map_err(|e| ("E_PARSE".into(), e.to_string()))?;
                let mut s = self.store.write();
                s.state.history.retain(|h| h.sid != item.sid);
                s.state.history.insert(0, item);
                s.state.history.truncate(200);
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(s.state.history))
            }
            "history.remove" => {
                let sid = str_p("sid");
                let mut s = self.store.write();
                s.state.history.retain(|h| h.sid != sid);
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(s.state.history))
            }
            "history.clear" => {
                let mut s = self.store.write();
                s.state.history.clear();
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(true))
            }
            "favorite.toggle" => {
                let item: FavoriteMedia = serde_json::from_value(p)
                    .map_err(|e| ("E_PARSE".into(), e.to_string()))?;
                let mut s = self.store.write();
                let existed = s.state.favorites.iter().any(|f| f.sid == item.sid);
                if existed {
                    s.state.favorites.retain(|f| f.sid != item.sid);
                } else {
                    s.state.favorites.insert(0, item);
                }
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!({ "favorited": !existed, "favorites": s.state.favorites }))
            }
            "favorite.remove" => {
                let sid = str_p("sid");
                let mut s = self.store.write();
                s.state.favorites.retain(|f| f.sid != sid);
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(s.state.favorites))
            }

            // -------- idj1 Plugins Install / Manage / Run --------
            "plugin.install_text" => {
                let text = str_p("text");
                let origin = p.get("originUrl").and_then(|v| v.as_str()).map(|s| s.to_string());
                self.install_plugin_archive_text(&text, origin)
            }
            "plugin.install_file" => {
                let path = PathBuf::from(str_p("path"));
                let text = std::fs::read_to_string(&path)
                    .map_err(|e| ("E_IO".into(), format!("读取插件文件失败：{}", e)))?;
                self.install_plugin_archive_text(&text, Some(path.to_string_lossy().into_owned()))
            }
            "plugin.install_url" => {
                let url_str = str_p("url");
                self.install_from_url(&url_str).await
            }
            "plugin.refresh_subscriptions" => {
                let urls: Vec<String> = self
                    .store
                    .read()
                    .state
                    .subscriptions
                    .iter()
                    .map(|x| x.url.clone())
                    .collect();
                let mut total_installed = 0usize;
                for u in urls {
                    if let Ok(res) = self.install_from_url(&u).await {
                        total_installed += res
                            .get("installed")
                            .and_then(|v| v.as_array())
                            .map(|a| a.len())
                            .unwrap_or(0);
                    }
                }
                Ok(json!({ "refreshed": total_installed }))
            }
            "plugin.remove_subscription" => {
                let url_str = str_p("url");
                let mut s = self.store.write();
                s.state.subscriptions.retain(|x| x.url != url_str);
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(s.state.subscriptions))
            }
            "plugin.toggle" => {
                let id = str_p("id");
                let enabled = p.get("enabled").and_then(|v| v.as_bool()).unwrap_or(true);
                let mut s = self.store.write();
                let updated = if let Some(pl) = s.state.plugins.iter_mut().find(|x| x.id == id) {
                    pl.enabled = enabled;
                    Some(pl.clone())
                } else {
                    None
                };
                if let Some(pl) = updated {
                    s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                    Ok(json!(pl))
                } else {
                    Err(("E_NOT_FOUND".into(), "插件不存在".into()))
                }
            }
            "plugin.remove" => {
                let id = str_p("id");
                let _ = self.novel_clear_cache(Some(&id));
                let mut s = self.store.write();
                s.state.plugins.retain(|x| x.id != id);
                s.state.account_profiles.remove(&id);
                s.state.novel_shelf.retain(|x| x.plugin_id != id);
                s.remove_plugin_dir(&id);
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(true))
            }
            "plugin.clear_data" => {
                let id = str_p("id");
                let _ = self.novel_clear_cache(Some(&id));
                let dir = self.store.read().plugin_dir(&id);
                let _ = std::fs::remove_file(dir.join("storage.json"));
                clear_plugin_cookies(&dir);
                let mut s = self.store.write();
                s.state.account_profiles.remove(&id);
                if let Some(pl) = s.state.plugins.iter_mut().find(|x| x.id == id) {
                    pl.cached_categories.clear();
                }
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(true))
            }
            "plugin.update_settings" => {
                let id = str_p("id");
                let map = p.get("settings").and_then(|v| v.as_object()).cloned().unwrap_or_default();
                let mut s = self.store.write();
                let Some(pl) = s.state.plugins.iter_mut().find(|x| x.id == id) else {
                    return Err(("E_NOT_FOUND".into(), "插件不存在".into()));
                };
                for (k, v) in map {
                    if let Some(sv) = v.as_str() {
                        pl.settings.insert(k, sv.to_string());
                    }
                }
                let cloned = pl.clone();
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(cloned))
            }
            "plugin.add_domain" => {
                let id = str_p("id");
                let dom = str_p("domain").trim().to_ascii_lowercase();
                if dom.is_empty() || dom.contains('/') || dom.contains(' ') || !dom.contains('.') {
                    return Err(("E_PARSE".into(), "域名格式无效（示例：example.com 或 *.example.com）".into()));
                }
                let mut s = self.store.write();
                let Some(pl) = s.state.plugins.iter_mut().find(|x| x.id == id) else {
                    return Err(("E_NOT_FOUND".into(), "插件不存在".into()));
                };
                if !pl.extra_domains.iter().any(|d| d.eq_ignore_ascii_case(&dom)) {
                    pl.extra_domains.push(dom);
                }
                let cloned = pl.clone();
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(cloned))
            }
            "plugin.remove_domain" => {
                let id = str_p("id");
                let dom = str_p("domain").trim().to_ascii_lowercase();
                let mut s = self.store.write();
                let Some(pl) = s.state.plugins.iter_mut().find(|x| x.id == id) else {
                    return Err(("E_NOT_FOUND".into(), "插件不存在".into()));
                };
                pl.extra_domains.retain(|d| !d.eq_ignore_ascii_case(&dom));
                let cloned = pl.clone();
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(cloned))
            }
            "plugin.home" => {
                let pid = str_p("pluginId");
                self.run_plugin_home(&pid).await
            }
            "plugin.category" => {
                let pid = str_p("pluginId");
                let cat_id = str_p("categoryId");
                let page = p.get("page").and_then(|v| v.as_i64()).unwrap_or(1) as i32;
                let filters = p.get("filters").cloned();
                let offset = p.get("offset").and_then(|v| v.as_i64()).map(|n| n as i32);
                let session_id = p.get("sessionId").and_then(|v| v.as_str()).map(|s| s.to_string());
                let seen_ids = str_vec(p.get("seenIds"));
                self.run_plugin_category(&pid, &cat_id, page, filters, offset, session_id, seen_ids)
                    .await
            }
            "plugin.filter_panel" => {
                let pid = str_p("pluginId");
                let genre = str_p("genre");
                self.run_filter_panel(&pid, &genre).await
            }
            "plugin.suggestions" => {
                let pid = str_p("pluginId");
                let keyword = str_p("keyword");
                let limit = p.get("limit").and_then(|v| v.as_u64()).unwrap_or(10) as usize;
                self.run_suggestions(&pid, &keyword, limit).await
            }
            "plugin.people_rank" => {
                let pid = str_p("pluginId");
                let offset = p.get("offset").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                let session_id = str_p("sessionId");
                let limit = p.get("limit").and_then(|v| v.as_i64()).unwrap_or(20) as i32;
                let start_rank = p.get("startRank").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                self.run_people_rank(&pid, offset, &session_id, limit, start_rank)
                    .await
            }
            "plugin.person" => {
                let pid = str_p("pluginId");
                let id = str_p("id");
                self.run_person(&pid, &id).await
            }
            "plugin.search" => {
                let keyword = str_p("keyword");
                let plugin_id = str_p("pluginId");
                let page = p.get("page").and_then(|v| v.as_i64()).unwrap_or(1) as i32;
                let cursor = p.get("cursor").and_then(|v| v.as_str()).filter(|s| !s.is_empty());
                self.run_search(&keyword, &plugin_id, page, cursor).await
            }
            "plugin.detail" => {
                let pid = str_p("pluginId");
                let id = str_p("id");
                self.run_detail(&pid, &id).await
            }
            "plugin.play" => {
                let pid = str_p("pluginId");
                let id = str_p("id");
                let ep_id = str_p("episodeId");
                let line = str_p("line");
                self.run_play(&pid, &id, &ep_id, &line).await
            }
            "plugin.danmaku" => {
                let pid = str_p("pluginId");
                self.run_danmaku(&pid, p.clone()).await
            }
            "plugin.pages" => {
                let pid = str_p("pluginId");
                let manga_id = p
                    .get("mangaId")
                    .or_else(|| p.get("id"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let chapter_id = str_p("chapterId");
                self.run_comic_pages(&pid, &manga_id, &chapter_id).await
            }

            // -------- idj1 novel plugins (type: "novel", SPEC_ZH §6.6) --------
            "novel.home" => {
                let pid = str_p("pluginId");
                self.run_novel_home(&pid).await
            }
            "novel.category" => {
                let pid = str_p("pluginId");
                let cat_id = str_p("categoryId");
                let page = p.get("page").and_then(|v| v.as_i64()).unwrap_or(1) as i32;
                let offset = p.get("offset").cloned();
                let session_id = p.get("sessionId").and_then(|v| v.as_str()).map(|s| s.to_string());
                self.run_novel_category(&pid, &cat_id, page, offset, session_id)
                    .await
            }
            "novel.search" => {
                let pid = str_p("pluginId");
                let keyword = str_p("keyword");
                let page = p.get("page").and_then(|v| v.as_i64()).unwrap_or(1) as i32;
                self.run_novel_search(&pid, &keyword, page).await
            }
            "novel.detail" => {
                let pid = str_p("pluginId");
                let id = p
                    .get("bookId")
                    .or_else(|| p.get("id"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                self.run_novel_detail(&pid, &id).await
            }
            "novel.chapters" => {
                let pid = str_p("pluginId");
                let id = p
                    .get("bookId")
                    .or_else(|| p.get("id"))
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let page = p.get("page").and_then(|v| v.as_i64()).map(|n| n as i32);
                let cursor = p.get("cursor").and_then(|v| v.as_str()).map(|s| s.to_string());
                self.run_novel_chapters(&pid, &id, page, cursor).await
            }
            "novel.content" => {
                let pid = str_p("pluginId");
                let book_id = str_p("bookId");
                let chapter_id = str_p("chapterId");
                self.run_novel_content(&pid, &book_id, &chapter_id).await
            }
            "novel.reviews" => {
                let pid = str_p("pluginId");
                let book_id = str_p("bookId");
                let page = p.get("page").and_then(|v| v.as_i64()).unwrap_or(1) as i32;
                let cursor = p.get("cursor").and_then(|v| v.as_str()).map(|s| s.to_string());
                self.run_novel_reviews(&pid, &book_id, page, cursor).await
            }
            "novel.paragraph_comments" => {
                let pid = str_p("pluginId");
                let book_id = str_p("bookId");
                let chapter_id = str_p("chapterId");
                let para_index = p.get("paraIndex").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                let cursor = p.get("cursor").and_then(|v| v.as_str()).map(|s| s.to_string());
                self.run_novel_paragraph_comments(&pid, &book_id, &chapter_id, para_index, cursor)
                    .await
            }
            "novel.audio" => {
                let pid = str_p("pluginId");
                let book_id = str_p("bookId");
                let chapter_id = str_p("chapterId");
                let tone_id = p.get("toneId").and_then(|v| v.as_str()).map(|s| s.to_string());
                self.run_novel_audio(&pid, &book_id, &chapter_id, tone_id)
                    .await
            }
            "novel.bookshelf" => {
                let pid = str_p("pluginId");
                let page = p.get("page").and_then(|v| v.as_i64()).unwrap_or(1) as i32;
                let group = p.get("group").and_then(|v| v.as_str()).map(|s| s.to_string());
                self.run_novel_bookshelf(&pid, page, group).await
            }
            "novel.set_bookshelf" => {
                let pid = str_p("pluginId");
                let book_id = str_p("bookId");
                let in_shelf = p.get("inShelf").and_then(|v| v.as_bool()).unwrap_or(false);
                let group_id = p.get("groupId").and_then(|v| v.as_str()).map(|s| s.to_string());
                self.run_novel_set_bookshelf(&pid, &book_id, in_shelf, group_id)
                    .await
            }
            "novel.clear_cache" => {
                let pid = p.get("pluginId").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
                self.novel_clear_cache(if pid.is_empty() { None } else { Some(pid.as_str()) })
            }
            "novel.shelf" => Ok(self.novel_shelf_list()),
            "novel.shelf_upsert" => {
                let row = NovelShelfEntry {
                    plugin_id: str_p("pluginId"),
                    book_id: str_p("bookId"),
                    title: str_p("title"),
                    author: str_p("author"),
                    cover: str_p("cover"),
                    chapter_id: str_p("chapterId"),
                    chapter_index: p.get("chapterIndex").and_then(|v| v.as_i64()).unwrap_or(0) as i32,
                    chapter_title: str_p("chapterTitle"),
                    chapter_count: p.get("chapterCount").and_then(|v| v.as_i64()).unwrap_or(0) as i32,
                    progress_ratio: p.get("progressRatio").and_then(|v| v.as_f64()).unwrap_or(0.0),
                    updated_at_ms: p
                        .get("updatedAtMs")
                        .and_then(|v| v.as_i64())
                        .unwrap_or_else(|| chrono::Utc::now().timestamp_millis()),
                };
                self.novel_shelf_upsert(row)
            }
            "novel.shelf_remove" => {
                let pid = str_p("pluginId");
                let book_id = str_p("bookId");
                self.novel_shelf_remove(&pid, &book_id)
            }
            "novel.report_progress" => {
                let pid = str_p("pluginId");
                let book_id = str_p("bookId");
                let chapter_id = str_p("chapterId");
                let chapter_index = p.get("chapterIndex").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                let progress_ratio = p
                    .get("progressRatio")
                    .and_then(|v| v.as_f64())
                    .unwrap_or(0.0);
                let read_at_ms = p
                    .get("readAtMs")
                    .and_then(|v| v.as_i64())
                    .unwrap_or_else(|| chrono::Utc::now().timestamp_millis());
                self.run_novel_report_progress(
                    &pid,
                    &book_id,
                    &chapter_id,
                    chapter_index,
                    progress_ratio,
                    read_at_ms,
                )
                .await
            }
            "plugin.test" => {
                let pid = str_p("pluginId");
                let (kind, has_home) = self
                    .store
                    .read()
                    .state
                    .plugins
                    .iter()
                    .find(|x| x.id == pid)
                    .map(|x| {
                        (
                            x.manifest.kind.clone(),
                            x.manifest.capabilities.iter().any(|c| c == "home"),
                        )
                    })
                    .unwrap_or((PluginType::Video, true));
                let t0 = std::time::Instant::now();
                let res = match kind {
                    PluginType::Music => self.music_charts(Some(&pid)).await,
                    PluginType::Novel => {
                        if has_home {
                            self.run_novel_home(&pid).await
                        } else {
                            Ok(json!({ "items": [] }))
                        }
                    }
                    _ => self.run_plugin_home(&pid).await,
                };
                let elapsed = t0.elapsed().as_millis() as u64;
                let mut s = self.store.write();
                if let Some(pl) = s.state.plugins.iter_mut().find(|x| x.id == pid) {
                    pl.last_latency_ms = Some(elapsed);
                    pl.last_error = res.as_ref().err().map(|(_, m)| m.clone());
                    let _ = s.save();
                }
                match res {
                    Ok(v) => {
                        let count = v
                            .get("items")
                            .or_else(|| v.get("charts"))
                            .and_then(|x| x.as_array())
                            .map(|a| a.len())
                            .unwrap_or(0);
                        self.push_log(
                            &pid,
                            "OK",
                            &format!("测试解析通过：返回 {} 条内容 ({}ms)", count, elapsed),
                        );
                        Ok(json!({ "ok": true, "itemCount": count, "latencyMs": elapsed }))
                    }
                    Err((c, m)) => Err((c, m)),
                }
            }

            // -------- Generic Plugin Account & QR Login (idj1) --------
            "plugin.auth_qr_start" => {
                let pid = str_p("pluginId");
                self.run_auth_qr_start(&pid).await
            }
            "plugin.auth_qr_poll" => {
                let pid = str_p("pluginId");
                let token = str_p("token");
                let extra = p.get("extra").cloned().unwrap_or(json!({}));
                self.run_auth_qr_poll(&pid, &token, extra).await
            }
            "plugin.account_profile" => {
                let pid = str_p("pluginId");
                self.run_account_profile(&pid).await
            }
            "plugin.account_sync" => {
                let pid = str_p("pluginId");
                self.run_account_sync(&pid).await
            }
            "plugin.account_report_progress" => {
                let pid = str_p("pluginId");
                self.run_account_report_progress(&pid, p.clone()).await
            }
            "plugin.account_set_favorite" => {
                let pid = str_p("pluginId");
                self.run_account_set_favorite(&pid, p.clone()).await
            }
            "plugin.account_logout" => {
                let pid = str_p("pluginId");
                self.run_account_logout(&pid).await
            }
            "plugin.import_cookies" => {
                let pid = str_p("pluginId");
                let url = str_p("url");
                let cookies = str_p("cookies");
                self.run_import_cookies(&pid, &url, &cookies).await
            }

            // -------- Unified Music Hub (idj1 Music + MusicFree + LX + NAS + LRCLIB) --------
            "music.sources" => Ok(self.list_music_sources()),
            "music.import_url" => {
                let url_str = str_p("url");
                self.import_music_url(&url_str).await
            }
            "music.import_script" => {
                let script = str_p("script");
                let protocol = str_p("protocol");
                self.install_music_script(&script, &protocol, None).await
            }
            "music.add_nas" => {
                let name = str_p("name");
                let cfg: NasMusicConfig = serde_json::from_value(
                    p.get("config").cloned().unwrap_or(Value::Null),
                )
                .map_err(|e| ("E_PARSE".into(), e.to_string()))?;
                let kind_label = match cfg.kind.to_ascii_lowercase().as_str() {
                    "emby" => "Emby",
                    "jellyfin" => "Jellyfin",
                    "fnos" => "飞牛音乐 fnOS",
                    _ => "Navidrome",
                };
                let item = MusicPluginConfig {
                    id: format!("nas_{}", uuid::Uuid::new_v4().simple()),
                    protocol: "nas".to_string(),
                    name: if name.is_empty() { kind_label.to_string() } else { name },
                    version: "1.0.0".to_string(),
                    author: format!("个人 NAS · {}", kind_label),
                    source_url: Some(cfg.server_url.clone()),
                    script: String::new(),
                    enabled: true,
                    capabilities: vec!["search".into(), "mediaSource".into(), cfg.kind.to_ascii_lowercase()],
                    nas_config: Some(cfg),
                    added_at_ms: chrono::Utc::now().timestamp_millis(),
                    last_error: None,
                };
                let mut s = self.store.write();
                s.state.music_plugins.push(item.clone());
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(item))
            }
            "music.test_nas" => {
                let cfg: NasMusicConfig = serde_json::from_value(
                    p.get("config").cloned().unwrap_or(Value::Null),
                )
                .map_err(|e| ("E_PARSE".into(), e.to_string()))?;
                let started = std::time::Instant::now();
                let tracks = nas_fetch_tracks(&cfg, None, "test")
                    .await
                    .map_err(|e| ("E_NET".into(), e))?;
                let sample: Vec<String> = tracks.iter().take(3).map(|t| t.title.clone()).collect();
                Ok(json!({
                    "ok": true,
                    "trackCount": tracks.len(),
                    "latencyMs": started.elapsed().as_millis() as u64,
                    "sampleTitles": sample
                }))
            }
            "music.nas_tracks" => {
                let id = str_p("id");
                let src = self
                    .store
                    .read()
                    .state
                    .music_plugins
                    .iter()
                    .find(|m| m.id == id && m.protocol == "nas")
                    .cloned()
                    .ok_or(("E_NOT_FOUND".into(), "NAS 音源不存在".into()))?;
                let ncfg = src
                    .nas_config
                    .as_ref()
                    .ok_or(("E_CONFIG".into(), "缺少 NAS 配置".into()))?;
                let mut tracks = nas_fetch_tracks(ncfg, None, &src.id)
                    .await
                    .map_err(|e| ("E_NET".into(), e))?;
                self.proxy_nas_track_covers(&mut tracks);
                Ok(json!({ "tracks": tracks }))
            }
            "music.toggle" => {
                let id = str_p("id");
                let enabled = p.get("enabled").and_then(|v| v.as_bool()).unwrap_or(true);
                let mut s = self.store.write();
                if let Some(pl) = s.state.music_plugins.iter_mut().find(|x| x.id == id) {
                    pl.enabled = enabled;
                    let cloned = pl.clone();
                    s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                    return Ok(json!(cloned));
                }
                if let Some(pl) = s
                    .state
                    .plugins
                    .iter_mut()
                    .find(|x| x.id == id && x.manifest.kind == PluginType::Music)
                {
                    pl.enabled = enabled;
                    let cloned = pl.clone();
                    s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                    return Ok(json!(cloned));
                }
                Err(("E_NOT_FOUND".into(), "音源不存在".into()))
            }
            "music.remove" => {
                let id = str_p("id");
                let mut s = self.store.write();
                let before_m = s.state.music_plugins.len();
                s.state.music_plugins.retain(|x| x.id != id);
                if s.state.music_plugins.len() == before_m {
                    s.state.plugins.retain(|x| x.id != id);
                    s.state.account_profiles.remove(&id);
                    s.remove_plugin_dir(&id);
                }
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(true))
            }
            "music.charts" => {
                let pid = str_p("pluginId");
                self.music_charts(if pid.is_empty() { None } else { Some(pid.as_str()) })
                    .await
            }
            "music.playlists" => {
                let pid = str_p("pluginId");
                self.music_playlists(if pid.is_empty() { None } else { Some(pid.as_str()) })
                    .await
            }
            "music.playlist_detail" => {
                let pid = str_p("pluginId");
                let id = str_p("id");
                self.music_playlist_detail(&pid, &id).await
            }
            "music.daily" => self.music_daily().await,
            "music.fm" => self.music_fm().await,
            "music.account_playlists" => self.music_account_playlists().await,
            "music.artist" => {
                let pid = str_p("pluginId");
                let id = str_p("id");
                let name = str_p("name");
                self.music_artist(&pid, &id, &name).await
            }
            "music.album" => {
                let pid = str_p("pluginId");
                let id = str_p("id");
                let name = str_p("name");
                let artist = str_p("artist");
                self.music_album(&pid, &id, &name, &artist).await
            }
            "music.search" => {
                let query = str_p("query");
                let pid = str_p("pluginId");
                self.search_music(&query, if pid.is_empty() { None } else { Some(pid.as_str()) })
                    .await
            }
            "music.resolve" => {
                let plugin_id = str_p("pluginId");
                let track = p.get("track").cloned().unwrap_or(json!({}));
                let quality = str_p("quality");
                self.resolve_music(
                    &plugin_id,
                    track,
                    if quality.is_empty() { "high".into() } else { quality },
                )
                .await
            }
            "music.lyrics" => {
                let plugin_id = str_p("pluginId");
                let song_id = str_p("id");
                let title = str_p("title");
                let artist = str_p("artist");
                let extra_hash = str_p("extraHash");
                self.fetch_music_lyrics(&plugin_id, &song_id, &title, &artist, &extra_hash)
                    .await
            }
            "music.favorite_toggle" => {
                let track: MusicTrack = serde_json::from_value(p)
                    .map_err(|e| ("E_PARSE".into(), e.to_string()))?;
                let mut s = self.store.write();
                let key = format!("{}:{}", track.plugin_id, track.id);
                let existed = s
                    .state
                    .music_favorites
                    .iter()
                    .any(|t| format!("{}:{}", t.plugin_id, t.id) == key);
                if existed {
                    s.state
                        .music_favorites
                        .retain(|t| format!("{}:{}", t.plugin_id, t.id) != key);
                } else {
                    s.state.music_favorites.insert(0, track);
                }
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!({
                    "favorited": !existed,
                    "musicFavorites": s.state.music_favorites
                }))
            }

            // -------- Optional MacCMS / M3U / TVBox --------
            "maccms.add" => {
                let name = str_p("name");
                let api = normalize_maccms_api(&str_p("api"));
                let Ok(u) = Url::parse(&api) else {
                    return Err(("E_PARSE".into(), "采集站 API 地址无效".into()));
                };
                if is_blocked_private_host(u.host_str().unwrap_or("")) {
                    return Err(("E_PERMISSION".into(), "禁止内网地址".into()));
                }
                let site = MacCmsSite {
                    key: format!("cms_{}", uuid::Uuid::new_v4().simple()),
                    name: if name.is_empty() {
                        u.host_str().unwrap_or("采集站").to_string()
                    } else {
                        name
                    },
                    api,
                    adult: p.get("adult").and_then(|v| v.as_bool()).unwrap_or(false),
                    enabled: true,
                    origin: Some("manual".into()),
                };
                let mut s = self.store.write();
                s.state.maccms_sites.push(site.clone());
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(site))
            }
            "maccms.toggle" => {
                let key = str_p("key");
                let enabled = p.get("enabled").and_then(|v| v.as_bool()).unwrap_or(true);
                let mut s = self.store.write();
                let Some(site) = s.state.maccms_sites.iter_mut().find(|x| x.key == key) else {
                    return Err(("E_NOT_FOUND".into(), "采集站不存在".into()));
                };
                site.enabled = enabled;
                let cloned = site.clone();
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(cloned))
            }
            "maccms.remove" => {
                let key = str_p("key");
                let mut s = self.store.write();
                s.state.maccms_sites.retain(|x| x.key != key);
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(true))
            }
            "tvbox.remove_live" => {
                let id = str_p("id");
                let mut s = self.store.write();
                s.state.live_sources.retain(|x| x.id != id);
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(true))
            }
            "tvbox.import_m3u" => {
                let name = str_p("name");
                let content = if !str_p("url").is_empty() {
                    let u = str_p("url");
                    reqwest::get(&u)
                        .await
                        .map_err(|e| ("E_NETWORK".into(), e.to_string()))?
                        .text()
                        .await
                        .map_err(|e| ("E_NETWORK".into(), e.to_string()))?
                } else {
                    str_p("content")
                };
                let channels = parse_m3u(&content);
                if channels.is_empty() {
                    return Err(("E_PARSE".into(), "未解析到有效直播频道".into()));
                }
                let src = LivePlaylistSource {
                    id: format!("live_{}", uuid::Uuid::new_v4().simple()),
                    name: if name.is_empty() {
                        "自定义直播列表".into()
                    } else {
                        name
                    },
                    url: if str_p("url").is_empty() {
                        None
                    } else {
                        Some(str_p("url"))
                    },
                    channels,
                    updated_at_ms: chrono::Utc::now().timestamp_millis(),
                };
                let mut s = self.store.write();
                s.state.live_sources.push(src.clone());
                s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                Ok(json!(src))
            }
            "tvbox.import_json" => {
                let content = if !str_p("url").is_empty() {
                    reqwest::get(&str_p("url"))
                        .await
                        .map_err(|e| ("E_NETWORK".into(), e.to_string()))?
                        .text()
                        .await
                        .map_err(|e| ("E_NETWORK".into(), e.to_string()))?
                } else {
                    str_p("content")
                };
                let (sites, live_urls) =
                    parse_tvbox_json(&content).map_err(|e| ("E_PARSE".into(), e))?;
                let mut added_sites = 0usize;
                let mut added_lives = 0usize;
                {
                    let mut s = self.store.write();
                    for site in sites {
                        if !s.state.maccms_sites.iter().any(|x| x.api == site.api) {
                            s.state.maccms_sites.push(site);
                            added_sites += 1;
                        }
                    }
                    s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                }
                for (lname, lurl) in live_urls.into_iter().take(3) {
                    if let Ok(resp) = reqwest::get(&lurl).await {
                        if let Ok(text) = resp.text().await {
                            let chs = parse_m3u(&text);
                            if !chs.is_empty() {
                                let mut s = self.store.write();
                                s.state.live_sources.push(LivePlaylistSource {
                                    id: format!("live_{}", uuid::Uuid::new_v4().simple()),
                                    name: lname,
                                    url: Some(lurl),
                                    channels: chs,
                                    updated_at_ms: chrono::Utc::now().timestamp_millis(),
                                });
                                let _ = s.save();
                                added_lives += 1;
                            }
                        }
                    }
                }
                Ok(json!({ "addedSites": added_sites, "addedLives": added_lives }))
            }
            "tvbox.probe_channel" => {
                let url = str_p("url");
                let ms = probe_stream_latency(&url).await;
                Ok(json!({ "url": url, "latencyMs": ms }))
            }

            // -------- Backup & WebDAV Sync --------
            "backup.export_file" => {
                let path = PathBuf::from(str_p("path"));
                let bytes = self
                    .store
                    .read()
                    .export_idjbackup()
                    .map_err(|e| ("E_INTERNAL".into(), e))?;
                std::fs::write(&path, &bytes).map_err(|e| ("E_IO".into(), e.to_string()))?;
                Ok(json!({ "path": path.to_string_lossy(), "bytes": bytes.len() }))
            }
            "backup.import_file" => {
                let path = PathBuf::from(str_p("path"));
                let raw = read_file_bytes(&path).map_err(|e| ("E_IO".into(), e))?;
                let res = self
                    .store
                    .write()
                    .import_idjbackup(&raw)
                    .map_err(|e| ("E_PARSE".into(), e))?;
                self.push_log("sync", "OK", &format!("导入 .idjbackup 成功：{}", res));
                Ok(res)
            }
            "webdav.sync" => {
                let cfg: WebDavConfig = match p.get("config") {
                    Some(v) if !v.is_null() => serde_json::from_value(v.clone())
                        .map_err(|e| ("E_PARSE".into(), e.to_string()))?,
                    _ => self
                        .store
                        .read()
                        .state
                        .settings
                        .webdav
                        .clone()
                        .ok_or(("E_CONFIG".into(), "请先配置 WebDAV 地址与凭据".into()))?,
                };
                let pulled = run_webdav_sync(&self.store, &cfg)
                    .await
                    .map_err(|e| (e.code().to_string(), e.to_string()))?;
                let now = chrono::Utc::now().timestamp_millis();
                {
                    let mut s = self.store.write();
                    let mut updated_cfg = cfg;
                    updated_cfg.last_sync_ms = Some(now);
                    s.state.settings.webdav = Some(updated_cfg);
                    s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
                }
                self.push_log("sync", "OK", "WebDAV 三方合并同步完成");
                Ok(json!({ "syncedAtMs": now, "pulled": pulled }))
            }
            _ => Err(("E_UNSUPPORTED".into(), format!("未知接口：{}", method))),
        }
    }

    // ==================== Image Proxy Helper ====================

    fn plugin_dir_path(&self, plugin_id: &str) -> PathBuf {
        let safe: String = plugin_id
            .chars()
            .map(|c| if c.is_ascii_alphanumeric() || c == '.' || c == '-' || c == '_' { c } else { '_' })
            .collect();
        self.plugins_dir.join(safe)
    }

    pub(crate) fn proxy_image_if_needed(
        &self,
        plugin: &InstalledPlugin,
        raw_url: &str,
        headers_val: Option<&Value>,
        transform_val: Option<&Value>,
    ) -> String {
        let u = raw_url.trim();
        if u.is_empty() || (!u.starts_with("http://") && !u.starts_with("https://")) {
            return u.to_string();
        }
        let mut headers = HashMap::new();
        if let Some(obj) = headers_val.and_then(|v| v.as_object()) {
            for (k, v) in obj {
                if let Some(vs) = v.as_str() {
                    headers.insert(k.clone(), vs.to_string());
                }
            }
        }
        let transform = transform_val.filter(|v| v.is_object()).cloned();
        let dir = self.plugin_dir_path(&plugin.id);
        let cookies = load_plugin_cookies(&dir);
        if !cookies.is_empty() {
            if let Ok(parsed) = Url::parse(u) {
                let share = plugin
                    .manifest
                    .permissions
                    .cookie_share
                    .as_deref()
                    .unwrap_or(&[]);
                if let Some(ck) = cookie_header_for_url(&cookies, &parsed, share) {
                    headers.entry("Cookie".to_string()).or_insert(ck);
                }
            }
        }
        // Anti-hotlink protection on Music / Comic CDNs rejects default Dart UA without browser UA/Referer.
        let lower_u = u.to_ascii_lowercase();
        let needs_anti_hotlink = plugin.manifest.kind == PluginType::Music
            || plugin.manifest.kind == PluginType::Comic
            || lower_u.contains("music.126.net")
            || lower_u.contains(".126.net/")
            || lower_u.contains("y.gtimg.cn")
            || lower_u.contains("kugou.com")
            || lower_u.contains("kgimg.com");
        if needs_anti_hotlink {
            if !headers.keys().any(|k| k.eq_ignore_ascii_case("user-agent")) {
                headers.insert(
                    "User-Agent".to_string(),
                    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15".to_string(),
                );
            }
            if lower_u.contains("126.net") {
                headers
                    .entry("Referer".to_string())
                    .or_insert_with(|| "https://music.163.com/".to_string());
            } else if lower_u.contains("gtimg.cn") || lower_u.contains("qq.com") {
                headers
                    .entry("Referer".to_string())
                    .or_insert_with(|| "https://y.qq.com/".to_string());
            } else if lower_u.contains("kugou") || lower_u.contains("kgimg") {
                headers
                    .entry("Referer".to_string())
                    .or_insert_with(|| "https://www.kugou.com/".to_string());
            }
        }
        let needs_legacy_xor =
            lower_u.contains("lkkwip.cn") || (lower_u.contains("/cf") && lower_u.contains("/image/"));
        if headers.is_empty() && transform.is_none() && !needs_legacy_xor {
            return u.to_string();
        }
        self.proxy.register_image(ProxyTicket {
            url: u.to_string(),
            headers,
            format: "image".into(),
            image_transform: transform,
            ..Default::default()
        })
    }

    fn normalize_media_items(
        &self,
        val: Option<&Value>,
        plugin: &InstalledPlugin,
    ) -> Vec<MediaItem> {
        let mut out = Vec::new();
        let mut seen = HashSet::new();
        if let Some(arr) = val.and_then(|v| v.as_array()) {
            for x in arr {
                let id = str_field(x.get("id"));
                let title = str_field(x.get("title"));
                if id.is_empty() || title.is_empty() || !seen.insert(id.clone()) {
                    continue;
                }
                let raw_cover = str_field(x.get("cover"));
                let cover = self.proxy_image_if_needed(
                    plugin,
                    &raw_cover,
                    x.get("coverHeaders"),
                    x.get("coverTransform"),
                );
                let remarks = str_field(x.get("remarks"));
                let subtitle = opt_str_field(x.get("subtitle")).or_else(|| {
                    if !remarks.is_empty() {
                        Some(remarks.clone())
                    } else {
                        None
                    }
                });
                let score = match x.get("score") {
                    Some(Value::String(s)) if !s.trim().is_empty() => Some(s.trim().to_string()),
                    Some(Value::Number(n)) => Some(n.to_string()),
                    _ => None,
                };
                out.push(MediaItem {
                    id,
                    plugin_id: plugin.id.clone(),
                    title,
                    cover,
                    remarks,
                    subtitle,
                    score,
                    year: opt_str_field(x.get("year")),
                    rank: x.get("rank").and_then(|v| v.as_i64()).map(|n| n as i32),
                    play_count: opt_str_field(x.get("playCount").or_else(|| x.get("hotText"))),
                    episode_count: x
                        .get("episodeCount")
                        .or_else(|| x.get("totalEps"))
                        .and_then(|v| v.as_i64())
                        .map(|n| n as i32),
                    is_new: x.get("isNew").and_then(|v| v.as_bool()).unwrap_or(false),
                    orientation: opt_str_field(x.get("orientation")),
                    tags: str_vec(x.get("tags")),
                    actors: str_vec(x.get("actors")),
                    badges: str_vec(x.get("badges")),
                    kind: Some(plugin.manifest.kind.clone()),
                });
            }
        }
        out
    }

    // ==================== Plugin Install / Subscription ====================

    fn install_plugin_archive_text(
        &self,
        text: &str,
        origin_url: Option<String>,
    ) -> Result<Value, (String, String)> {
        let archive: PluginArchive = serde_json::from_str(text)
            .map_err(|e| ("E_PARSE".into(), format!("无效的 .idjplugin JSON：{}", e)))?;
        let errs = validate_manifest(&archive.manifest, &archive.files);
        if !errs.is_empty() {
            return Err(("E_MANIFEST".into(), errs.join("；")));
        }
        let id = archive.manifest.id.clone();
        let mut s = self.store.write();
        let prev = s.state.plugins.iter().find(|p| p.id == id).cloned();
        let prev_enabled = prev.as_ref().map(|p| p.enabled).unwrap_or(true);
        let prev_settings = prev.as_ref().map(|p| p.settings.clone()).unwrap_or_default();
        let prev_extra_domains = prev
            .as_ref()
            .map(|p| p.extra_domains.clone())
            .unwrap_or_default();
        let prev_origin = prev.as_ref().and_then(|p| p.origin_url.clone());
        s.write_plugin_files(&id, text, &archive.files)
            .map_err(|e| ("E_IO".into(), e))?;
        let installed = InstalledPlugin {
            id: id.clone(),
            manifest: archive.manifest,
            enabled: prev_enabled,
            origin_url: origin_url.or(prev_origin),
            settings: prev_settings,
            extra_domains: prev_extra_domains,
            cached_categories: Vec::new(),
            installed_at_ms: chrono::Utc::now().timestamp_millis(),
            last_latency_ms: None,
            last_error: None,
        };
        s.state.plugins.retain(|p| p.id != id);
        s.state.plugins.push(installed.clone());
        s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
        self.push_log(
            &id,
            "OK",
            &format!("安装插件 {} v{}", installed.manifest.name, installed.manifest.version),
        );
        Ok(json!({ "installed": [installed] }))
    }

    async fn install_from_url(&self, url_str: &str) -> Result<Value, (String, String)> {
        let parsed = Url::parse(url_str)
            .map_err(|_| ("E_PARSE".into(), "请输入有效的 HTTP/HTTPS 链接".into()))?;
        if is_blocked_private_host(parsed.host_str().unwrap_or("")) {
            return Err(("E_PERMISSION".into(), "禁止从本机或内网地址导入插件".into()));
        }
        let client = reqwest::Client::builder()
            .connect_timeout(std::time::Duration::from_secs(10))
            .timeout(std::time::Duration::from_secs(25))
            .build()
            .map_err(|e| ("E_INTERNAL".into(), e.to_string()))?;
        let text = client
            .get(parsed.clone())
            .send()
            .await
            .map_err(|e| ("E_NETWORK".into(), e.to_string()))?
            .text()
            .await
            .map_err(|e| ("E_NETWORK".into(), e.to_string()))?;

        let val: Value = serde_json::from_str(&text)
            .map_err(|e| ("E_PARSE".into(), format!("远端内容不是有效 JSON：{}", e)))?;

        // Case 1: Single `.idjplugin` archive
        if val.get("manifest").is_some() && val.get("files").is_some() {
            return self.install_plugin_archive_text(&text, Some(url_str.to_string()));
        }
        // Case 2: Single `manifest.json`
        if val.get("schema").is_some() && val.get("entry").is_some() {
            let manifest: PluginManifest =
                serde_json::from_value(val).map_err(|e| ("E_MANIFEST".into(), e.to_string()))?;
            let entry_url = parsed
                .join(&manifest.entry)
                .map_err(|e| ("E_PARSE".into(), e.to_string()))?;
            let script = client
                .get(entry_url)
                .send()
                .await
                .map_err(|e| ("E_NETWORK".into(), e.to_string()))?
                .text()
                .await
                .map_err(|e| ("E_NETWORK".into(), e.to_string()))?;
            let mut files = HashMap::new();
            files.insert(manifest.entry.clone(), script);
            let archive = PluginArchive { manifest, files };
            let arch_text =
                serde_json::to_string(&archive).map_err(|e| ("E_INTERNAL".into(), e.to_string()))?;
            return self.install_plugin_archive_text(&arch_text, Some(url_str.to_string()));
        }
        // Case 3: Subscription JSON `{ name, plugins: [...], cms: [...] }`
        if val.get("plugins").and_then(|v| v.as_array()).is_some()
            || val.get("cms").and_then(|v| v.as_array()).is_some()
        {
            let sub_name = val
                .get("name")
                .and_then(|v| v.as_str())
                .unwrap_or("插件订阅")
                .to_string();
            let mut installed_list = Vec::new();
            if let Some(plugins_arr) = val.get("plugins").and_then(|v| v.as_array()) {
                for entry in plugins_arr {
                    let murl = entry
                        .get("manifest")
                        .or_else(|| entry.get("url"))
                        .and_then(|v| v.as_str())
                        .unwrap_or("");
                    if murl.is_empty() {
                        continue;
                    }
                    if let Ok(full_u) = parsed.join(murl) {
                        if let Ok(res) = Box::pin(self.install_from_url(full_u.as_str())).await {
                            if let Some(arr) = res.get("installed").and_then(|v| v.as_array()) {
                                installed_list.extend(arr.clone());
                            }
                        }
                    }
                }
            }
            let mut cms_added = 0usize;
            if let Some(cms_arr) = val.get("cms").and_then(|v| v.as_array()) {
                let mut s = self.store.write();
                for c in cms_arr {
                    let api = normalize_maccms_api(&str_field(c.get("api")));
                    let Ok(u) = Url::parse(&api) else { continue };
                    if is_blocked_private_host(u.host_str().unwrap_or("")) {
                        continue;
                    }
                    if s.state.maccms_sites.iter().any(|x| x.api == api) {
                        continue;
                    }
                    let name = str_field(c.get("name"));
                    let key = str_field(c.get("key"));
                    s.state.maccms_sites.push(MacCmsSite {
                        key: if key.is_empty() {
                            format!("cms_{}", uuid::Uuid::new_v4().simple())
                        } else {
                            key
                        },
                        name: if name.is_empty() {
                            u.host_str().unwrap_or("采集站").to_string()
                        } else {
                            name
                        },
                        api,
                        adult: c.get("adult").and_then(|v| v.as_bool()).unwrap_or(false),
                        enabled: true,
                        origin: Some(sub_name.clone()),
                    });
                    cms_added += 1;
                }
                let _ = s.save();
            }
            {
                let mut s = self.store.write();
                s.state.subscriptions.retain(|x| x.url != url_str);
                s.state.subscriptions.push(PluginSubscription {
                    url: url_str.to_string(),
                    name: sub_name,
                    updated_at_ms: chrono::Utc::now().timestamp_millis(),
                    plugin_count: installed_list.len(),
                    cms_count: cms_added,
                });
                let _ = s.save();
            }
            return Ok(json!({ "installed": installed_list, "cmsAdded": cms_added }));
        }
        Err(("E_PARSE".into(), "无法识别的插件或订阅格式".into()))
    }

    // ==================== Video / ShortDrama / Actor / Filter ====================

    async fn run_plugin_home(&self, pid: &str) -> Result<Value, (String, String)> {
        if let Some(site) = self
            .store
            .read()
            .state
            .maccms_sites
            .iter()
            .find(|s| s.key == pid)
            .cloned()
        {
            return maccms_home(&site)
                .await
                .map(|r| json!(r))
                .map_err(|e| ("E_NETWORK".into(), e));
        }
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let raw = invoke_idj1(
            plugin.clone(),
            script,
            dir,
            "home".into(),
            json!({}),
            self.log_sink(),
        )
        .await?;
        let categories: Vec<CategoryDef> = raw
            .get("categories")
            .and_then(|v| v.as_array())
            .map(|a| {
                a.iter()
                    .filter_map(|c| {
                        let id = str_field(c.get("id"));
                        let name = str_field(c.get("name"));
                        if id.is_empty() || name.is_empty() {
                            return None;
                        }
                        Some(CategoryDef {
                            id,
                            name,
                            is_rank: c.get("isRank").and_then(|v| v.as_bool()).unwrap_or(false),
                            group: opt_str_field(c.get("group"))
                                .map(|g| g.chars().take(30).collect()),
                            is_home: c.get("isHome").and_then(|v| v.as_bool()).unwrap_or(false),
                        })
                    })
                    .collect()
            })
            .unwrap_or_default();

        if !categories.is_empty() {
            let mut s = self.store.write();
            if let Some(pl) = s.state.plugins.iter_mut().find(|x| x.id == pid) {
                pl.cached_categories = categories.clone();
                let _ = s.save();
            }
        }
        let items = self.normalize_media_items(raw.get("items"), &plugin);
        Ok(json!(HomeResult { categories, items }))
    }

    async fn run_plugin_category(
        &self,
        pid: &str,
        cat_id: &str,
        page: i32,
        filters: Option<Value>,
        offset: Option<i32>,
        session_id: Option<String>,
        seen_ids: Vec<String>,
    ) -> Result<Value, (String, String)> {
        if let Some(site) = self
            .store
            .read()
            .state
            .maccms_sites
            .iter()
            .find(|s| s.key == pid)
            .cloned()
        {
            return maccms_category(&site, cat_id, page)
                .await
                .map(|r| json!(r))
                .map_err(|e| ("E_NETWORK".into(), e));
        }
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let mut arg = json!({
            "id": cat_id,
            "page": page,
            "filters": filters.unwrap_or_else(|| json!({})),
        });
        if let Some(obj) = arg.as_object_mut() {
            if let Some(off) = offset {
                obj.insert("offset".into(), json!(off));
            }
            if let Some(ref sid) = session_id {
                if !sid.is_empty() {
                    obj.insert("sessionId".into(), json!(sid));
                }
            }
            if !seen_ids.is_empty() {
                obj.insert(
                    "seenIds".into(),
                    json!(seen_ids.into_iter().take(200).collect::<Vec<_>>()),
                );
            }
        }
        let raw = invoke_idj1(
            plugin.clone(),
            script,
            dir,
            "category".into(),
            arg,
            self.log_sink(),
        )
        .await?;
        let items = self.normalize_media_items(raw.get("items"), &plugin);
        let has_more = raw.get("hasMore").and_then(|v| v.as_bool()).unwrap_or(false);
        let next_offset = raw
            .get("nextOffset")
            .and_then(|v| v.as_i64())
            .map(|n| n as i32)
            .or_else(|| offset.map(|o| o + items.len() as i32));
        let next_sess = opt_str_field(raw.get("sessionId")).or(session_id);
        let next_cursor = opt_str_field(raw.get("nextCursor"));
        Ok(json!(PageResult {
            items,
            page,
            has_more,
            next_offset,
            session_id: next_sess,
            next_cursor,
        }))
    }

    async fn run_filter_panel(&self, pid: &str, genre: &str) -> Result<Value, (String, String)> {
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let raw = invoke_idj1(
            plugin,
            script,
            dir,
            "filterPanel".into(),
            json!({ "genre": genre }),
            self.log_sink(),
        )
        .await?;
        let mut rows = Vec::new();
        if let Some(arr) = raw.get("rows").and_then(|v| v.as_array()) {
            for r in arr.iter().take(20) {
                let kind = str_field(r.get("type"));
                let name = str_field(r.get("name"));
                let items: Vec<FilterOption> = r
                    .get("items")
                    .and_then(|v| v.as_array())
                    .map(|list| {
                        list.iter()
                            .take(100)
                            .filter_map(|it| {
                                let id = str_field(it.get("id"));
                                let label = str_field(it.get("name"));
                                if id.is_empty() || label.is_empty() {
                                    None
                                } else {
                                    Some(FilterOption { id, name: label })
                                }
                            })
                            .collect()
                    })
                    .unwrap_or_default();
                if kind.is_empty() || items.is_empty() {
                    continue;
                }
                let select_type = match r.get("selectType") {
                    Some(Value::Number(n)) => n.as_i64().map(|x| x as i32),
                    Some(Value::String(s)) if s == "single" => Some(2),
                    Some(Value::String(s)) if s == "multi" => Some(1),
                    _ => None,
                };
                rows.push(FilterRow {
                    kind: kind.clone(),
                    name: if name.is_empty() { kind } else { name },
                    select_type,
                    items,
                });
            }
        }
        Ok(json!(FilterPanelResult { rows }))
    }

    async fn run_suggestions(
        &self,
        pid: &str,
        keyword: &str,
        limit: usize,
    ) -> Result<Value, (String, String)> {
        if keyword.is_empty() {
            return Ok(json!({ "items": [] }));
        }
        let target_pid = if !pid.is_empty() {
            pid.to_string()
        } else {
            let s = self.store.read();
            s.state
                .plugins
                .iter()
                .find(|p| {
                    p.enabled
                        && (!p.manifest.adult || s.state.settings.show_adult)
                        && p.manifest.capabilities.iter().any(|c| c == "suggestions")
                })
                .map(|p| p.id.clone())
                .unwrap_or_default()
        };
        if target_pid.is_empty() {
            return Ok(json!({ "items": [] }));
        }
        let (plugin, script, dir) = self.load_plugin_bundle(&target_pid)?;
        let raw = invoke_idj1(
            plugin.clone(),
            script,
            dir,
            "suggestions".into(),
            json!({ "keyword": keyword, "limit": limit }),
            self.log_sink(),
        )
        .await?;
        let arr_val = raw.get("items").or(Some(&raw));
        let mut items = self.normalize_media_items(arr_val, &plugin);
        items.truncate(limit);
        Ok(json!({ "items": items }))
    }

    async fn run_people_rank(
        &self,
        pid: &str,
        offset: i32,
        session_id: &str,
        limit: i32,
        start_rank: i32,
    ) -> Result<Value, (String, String)> {
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let raw = invoke_idj1(
            plugin.clone(),
            script,
            dir,
            "peopleRank".into(),
            json!({
                "offset": offset,
                "sessionId": session_id,
                "limit": limit,
                "startRank": start_rank
            }),
            self.log_sink(),
        )
        .await?;

        let mut actors = Vec::new();
        if let Some(arr) = raw.get("items").and_then(|v| v.as_array()) {
            for (idx, a) in arr.iter().take(100).enumerate() {
                let id = str_field(a.get("id"));
                let name = str_field(a.get("name"));
                if id.is_empty() || name.is_empty() {
                    continue;
                }
                let raw_av = str_field(a.get("avatar"));
                let avatar = self.proxy_image_if_needed(&plugin, &raw_av, a.get("avatarHeaders"), None);
                let rank = a
                    .get("rank")
                    .and_then(|v| v.as_i64())
                    .map(|n| n as i32)
                    .unwrap_or(start_rank + idx as i32 + 1);
                let score = str_field(a.get("score").or_else(|| a.get("heat")));
                let intro = str_field(a.get("intro"));
                let sub_titles = str_vec(a.get("subTitles"));
                let change = a.get("change").and_then(|v| v.as_i64()).unwrap_or(3) as i32;
                let change_num = a.get("changeNum").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                let g_raw = str_field(a.get("gender")).to_ascii_lowercase();
                let gender = if g_raw == "male" || g_raw == "female" {
                    g_raw
                } else {
                    infer_actor_gender(&intro)
                };
                actors.push(RankedActorItem {
                    rank,
                    id,
                    name,
                    avatar,
                    score,
                    intro,
                    sub_titles,
                    change,
                    change_num,
                    gender,
                    plugin_id: plugin.id.clone(),
                });
            }
        }
        let next_offset = raw
            .get("nextOffset")
            .and_then(|v| v.as_i64())
            .map(|n| n as i32)
            .unwrap_or(offset + actors.len() as i32);
        let sess = str_field(raw.get("sessionId"));
        let has_more = raw.get("hasMore").and_then(|v| v.as_bool()).unwrap_or(false)
            && !actors.is_empty();
        Ok(json!(ActorRankPage {
            actors,
            rank_date: str_field(raw.get("rankDate")),
            has_more,
            next_offset,
            session_id: if sess.is_empty() {
                session_id.to_string()
            } else {
                sess
            },
        }))
    }

    async fn run_person(&self, pid: &str, id: &str) -> Result<Value, (String, String)> {
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let raw = invoke_idj1(
            plugin.clone(),
            script,
            dir,
            "person".into(),
            json!({ "id": id }),
            self.log_sink(),
        )
        .await?;
        let p = raw.get("person").unwrap_or(&raw);
        let pid_str = str_field(p.get("id"));
        let actor = CelebrityItem {
            id: if pid_str.is_empty() {
                id.to_string()
            } else {
                pid_str
            },
            name: str_field(p.get("name")),
            avatar: self.proxy_image_if_needed(
                &plugin,
                &str_field(p.get("avatar")),
                p.get("avatarHeaders"),
                None,
            ),
            role: str_field(p.get("role")),
            intro: str_field(p.get("intro")),
            plugin_id: plugin.id.clone(),
        };
        let mut related = Vec::new();
        if let Some(arr) = raw.get("related").and_then(|v| v.as_array()) {
            for r in arr.iter().take(40) {
                let rid = str_field(r.get("id"));
                let rname = str_field(r.get("name"));
                if rid.is_empty() || rname.is_empty() {
                    continue;
                }
                related.push(CelebrityItem {
                    id: rid,
                    name: rname,
                    avatar: self.proxy_image_if_needed(&plugin, &str_field(r.get("avatar")), None, None),
                    role: str_field(r.get("role")),
                    intro: str_field(r.get("intro")),
                    plugin_id: plugin.id.clone(),
                });
            }
        }
        let works = self.normalize_media_items(raw.get("works"), &plugin);
        let total = raw
            .get("total")
            .and_then(|v| v.as_u64())
            .map(|n| n as usize)
            .unwrap_or(works.len())
            .max(works.len());
        Ok(json!(ActorProfileResult {
            actor,
            related,
            works,
            total
        }))
    }

    async fn run_search(
        &self,
        keyword: &str,
        plugin_id: &str,
        page: i32,
        cursor: Option<&str>,
    ) -> Result<Value, (String, String)> {
        if keyword.is_empty() {
            return Ok(json!(PageResult {
                items: vec![],
                page,
                has_more: false,
                next_offset: None,
                session_id: None,
                next_cursor: None,
            }));
        }
        let targets: Vec<InstalledPlugin> = {
            let s = self.store.read();
            let allow_adult = s.state.settings.show_adult;
            let mut list: Vec<InstalledPlugin> = s
                .state
                .plugins
                .iter()
                .filter(|p| {
                    p.enabled
                        && p.manifest.kind != PluginType::Music
                        && (!p.manifest.adult || allow_adult)
                        && (plugin_id.is_empty() || p.id == plugin_id)
                        && p.manifest.capabilities.iter().any(|c| c == "search")
                })
                .cloned()
                .collect();
            list.sort_by_key(|p| p.manifest.adult);
            list
        };
        let mut all_items = Vec::new();
        let mut any_has_more = false;
        let mut next_cursor: Option<String> = None;
        for pl in targets {
            if let Ok((_, script, dir)) = self.load_plugin_bundle(&pl.id) {
                let mut arg = json!({ "keyword": keyword, "page": page });
                if let Some(cur) = cursor {
                    if !cur.is_empty() {
                        arg["cursor"] = json!(cur);
                    }
                }
                if let Ok(raw) = invoke_idj1(
                    pl.clone(),
                    script,
                    dir,
                    "search".into(),
                    arg,
                    self.log_sink(),
                )
                .await
                {
                    let parsed = self.normalize_media_items(raw.get("items"), &pl);
                    let pl_more = raw.get("hasMore").and_then(|v| v.as_bool()).unwrap_or(false);
                    let pl_cur = opt_str_field(raw.get("nextCursor"));
                    if pl_more || pl_cur.is_some() {
                        any_has_more = true;
                    }
                    if next_cursor.is_none() && (!plugin_id.is_empty() || pl_cur.is_some()) {
                        next_cursor = pl_cur;
                    }
                    all_items.extend(parsed);
                }
            }
        }
        let cms_sites: Vec<MacCmsSite> = {
            let s = self.store.read();
            let allow_adult = s.state.settings.show_adult;
            if s.state.settings.enable_maccms || s.state.settings.enable_tvbox {
                s.state
                    .maccms_sites
                    .iter()
                    .filter(|c| {
                        c.enabled
                            && (!c.adult || allow_adult)
                            && (plugin_id.is_empty() || c.key == plugin_id)
                    })
                    .cloned()
                    .collect()
            } else {
                Vec::new()
            }
        };
        for site in cms_sites {
            if let Ok(r) = maccms_search(&site, keyword, page).await {
                if r.has_more {
                    any_has_more = true;
                }
                all_items.extend(r.items);
            }
        }
        Ok(json!(PageResult {
            items: all_items,
            page,
            has_more: any_has_more,
            next_offset: None,
            session_id: None,
            next_cursor,
        }))
    }

    async fn run_detail(&self, pid: &str, id: &str) -> Result<Value, (String, String)> {
        if let Some(site) = self
            .store
            .read()
            .state
            .maccms_sites
            .iter()
            .find(|s| s.key == pid)
            .cloned()
        {
            return maccms_detail(&site, id)
                .await
                .map(|r| json!(r))
                .map_err(|e| ("E_NETWORK".into(), e));
        }
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let raw = invoke_idj1(
            plugin.clone(),
            script,
            dir.clone(),
            "detail".into(),
            json!({ "id": id }),
            self.log_sink(),
        )
        .await?;
        let lines: Vec<PlayLine> = raw
            .get("lines")
            .and_then(|v| v.as_array())
            .map(|arr| {
                arr.iter()
                    .enumerate()
                    .map(|(li, l)| PlayLine {
                        name: opt_str_field(l.get("name"))
                            .unwrap_or_else(|| format!("线路 {}", li + 1)),
                        episodes: l
                            .get("episodes")
                            .and_then(|v| v.as_array())
                            .map(|eps| {
                                eps.iter()
                                    .enumerate()
                                    .filter_map(|(i, e)| {
                                        let eid = str_field(e.get("id"));
                                        if eid.is_empty() {
                                            return None;
                                        }
                                        let ename = opt_str_field(e.get("name"))
                                            .unwrap_or_else(|| format!("第{}集", i + 1));
                                        let dur = e
                                            .get("duration")
                                            .and_then(|v| v.as_i64())
                                            .unwrap_or(0);
                                        Some(EpisodeItem {
                                            id: eid,
                                            name: ename,
                                            duration: dur,
                                        })
                                    })
                                    .collect()
                            })
                            .unwrap_or_default(),
                    })
                    .filter(|l| !l.episodes.is_empty())
                    .collect()
            })
            .unwrap_or_default();
        let chapters: Vec<ComicChapter> = raw
            .get("chapters")
            .and_then(|v| v.as_array())
            .map(|arr| {
                arr.iter()
                    .filter_map(|c| {
                        let cid = str_field(c.get("id"));
                        let cname = str_field(c.get("name"));
                        if cid.is_empty() {
                            None
                        } else {
                            Some(ComicChapter {
                                id: cid,
                                name: cname,
                            })
                        }
                    })
                    .collect()
            })
            .unwrap_or_default();

        let cast: Vec<CelebrityItem> = raw
            .get("cast")
            .and_then(|v| v.as_array())
            .map(|arr| {
                arr.iter()
                    .take(40)
                    .filter_map(|c| {
                        let cname = str_field(c.get("name"));
                        if cname.is_empty() {
                            return None;
                        }
                        Some(CelebrityItem {
                            id: str_field(c.get("id")),
                            name: cname,
                            avatar: self.proxy_image_if_needed(
                                &plugin,
                                &str_field(c.get("avatar")),
                                c.get("avatarHeaders"),
                                None,
                            ),
                            role: str_field(c.get("role")),
                            intro: str_field(c.get("intro")),
                            plugin_id: plugin.id.clone(),
                        })
                    })
                    .collect()
            })
            .unwrap_or_default();
        let seasons = self.normalize_media_items(raw.get("seasons"), &plugin);
        let first_line_len = lines.first().map(|l| l.episodes.len()).unwrap_or(0);
        let total_eps = raw
            .get("totalEps")
            .and_then(|v| v.as_u64())
            .map(|n| n as usize)
            .unwrap_or(first_line_len)
            .max(first_line_len);
        let episode_label = opt_str_field(raw.get("episodeLabel")).unwrap_or_else(|| {
            if total_eps > 1 {
                format!("共{}集", total_eps)
            } else if total_eps == 1 {
                "长视频".to_string()
            } else {
                String::new()
            }
        });
        let actors = if !cast.is_empty() {
            cast.iter().map(|c| c.name.clone()).collect()
        } else {
            str_vec(raw.get("actors"))
        };
        let cover = self.proxy_image_if_needed(
            &plugin,
            &str_field(raw.get("cover")),
            raw.get("coverHeaders"),
            raw.get("coverTransform"),
        );
        let (blocks, unauthorized_media_domains) = self.parse_detail_blocks(&plugin, &dir, raw.get("blocks"));
        let nested_items = if str_field(raw.get("mode")).eq_ignore_ascii_case("list") {
            let mut seen_nested = HashSet::new();
            self.normalize_media_items(raw.get("items"), &plugin)
                .into_iter()
                .filter(|x| seen_nested.insert(x.id.clone()))
                .take(120)
                .collect()
        } else {
            Vec::new()
        };

        Ok(json!(MediaDetail {
            id: id.to_string(),
            plugin_id: plugin.id,
            title: str_field(raw.get("title")),
            cover,
            desc: str_field(raw.get("desc")),
            author: opt_str_field(raw.get("director").or_else(|| raw.get("author"))),
            rating: raw.get("rating").and_then(|v| v.as_f64()).unwrap_or(0.0),
            rating_count: str_field(raw.get("ratingCount")),
            hot_text: str_field(raw.get("hotText")),
            favorite_count: raw.get("favoriteCount").and_then(|v| v.as_i64()).unwrap_or(0),
            episode_label,
            total_eps,
            tags: str_vec(raw.get("tags")),
            actors,
            cast,
            seasons,
            lines,
            chapters,
            blocks,
            nested_items,
            unauthorized_media_domains,
        }))
    }

    fn parse_detail_blocks(
        &self,
        plugin: &InstalledPlugin,
        dir: &PathBuf,
        raw: Option<&Value>,
    ) -> (Vec<DetailBlock>, Vec<String>) {
        const ALLOWED_HEADERS: &[&str] = &["referer", "user-agent", "origin", "accept", "accept-language"];
        let Some(arr) = raw.and_then(|v| v.as_array()) else {
            return (Vec::new(), Vec::new());
        };
        let mut domains = plugin.manifest.permissions.http.clone();
        if let Some(m) = &plugin.manifest.permissions.media {
            domains.extend(m.iter().cloned());
        }
        domains.extend(plugin.extra_domains.iter().cloned());
        let policy = DomainPolicy::new(&domains);

        let clean_headers = |val: Option<&Value>| -> HashMap<String, String> {
            let mut out = HashMap::new();
            if let Some(obj) = val.and_then(|v| v.as_object()) {
                for (k, v) in obj {
                    let lk = k.to_ascii_lowercase();
                    if !ALLOWED_HEADERS.contains(&lk.as_str()) {
                        continue;
                    }
                    if let Some(vs) = v.as_str() {
                        let trimmed: String = vs.trim().chars().take(500).collect();
                        if !trimmed.is_empty() && !trimmed.chars().any(|ch| (ch as u32) < 32 || (ch as u32) == 127) {
                            out.insert(k.clone(), trimmed);
                        }
                    }
                }
            }
            out
        };

        let mut blocks = Vec::new();
        let mut unauth_domains = Vec::new();
        for item in arr.iter().take(80) {
            let kind = str_field(item.get("type")).to_ascii_lowercase();
            match kind.as_str() {
                "text" => {
                    let text: String = item
                        .get("text")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .trim()
                        .chars()
                        .take(12_000)
                        .collect();
                    if text.is_empty() {
                        continue;
                    }
                    let style = opt_str_field(item.get("style"))
                        .map(|s| s.to_ascii_lowercase())
                        .filter(|s| s == "heading");
                    blocks.push(DetailBlock {
                        kind: "text".into(),
                        text: Some(text),
                        style,
                        ..Default::default()
                    });
                }
                "image" => {
                    let raw_u = str_field(item.get("url"));
                    let Ok(parsed) = Url::parse(&raw_u) else {
                        continue;
                    };
                    if parsed.scheme() != "https" && parsed.scheme() != "http" {
                        continue;
                    }
                    let Some(host) = parsed.host_str() else {
                        continue;
                    };
                    if !policy.allows_host(host) || !is_safe_playback_url(&raw_u, true) {
                        if let Some(uh) = crate::security::unauthorized_public_host(&policy, &raw_u) {
                            if is_safe_playback_url(&raw_u, true) && !unauth_domains.contains(&uh) {
                                unauth_domains.push(uh);
                            }
                        }
                        continue;
                    }
                    let hdrs = clean_headers(item.get("headers"));
                    let hdr_val = if hdrs.is_empty() { None } else { Some(json!(hdrs)) };
                    let img_url = self.proxy_image_if_needed(
                        plugin,
                        &raw_u,
                        hdr_val.as_ref(),
                        item.get("transform"),
                    );
                    let caption = opt_str_field(item.get("caption")).map(|s| s.chars().take(300).collect());
                    blocks.push(DetailBlock {
                        kind: "image".into(),
                        url: Some(img_url),
                        caption,
                        ..Default::default()
                    });
                }
                "video" => {
                    let raw_u = str_field(item.get("url"));
                    let Ok(parsed) = Url::parse(&raw_u) else {
                        continue;
                    };
                    if parsed.scheme() != "https"
                        || !parsed.username().is_empty()
                        || parsed.password().is_some()
                        || !matches!(parsed.port(), None | Some(443))
                    {
                        continue;
                    }
                    let Some(host) = parsed.host_str() else {
                        continue;
                    };
                    if !policy.allows_host(host) || !is_safe_playback_url(&raw_u, true) {
                        if let Some(uh) = crate::security::unauthorized_public_host(&policy, &raw_u) {
                            if is_safe_playback_url(&raw_u, true) && !unauth_domains.contains(&uh) {
                                unauth_domains.push(uh);
                            }
                        }
                        continue;
                    }
                    let lower_u = raw_u.to_ascii_lowercase();
                    let fmt = opt_str_field(item.get("format"))
                        .map(|s| s.to_ascii_lowercase())
                        .unwrap_or_else(|| if lower_u.contains(".m3u8") { "hls".into() } else { "mp4".into() });
                    let mut headers = clean_headers(item.get("headers"));
                    let cookies = load_plugin_cookies(dir);
                    if !cookies.is_empty() {
                        let share = plugin.manifest.permissions.cookie_share.as_deref().unwrap_or(&[]);
                        if let Some(ck) = cookie_header_for_url(&cookies, &parsed, share) {
                            headers.entry("Cookie".into()).or_insert(ck);
                        }
                    }
                    let is_hls = fmt == "hls" || lower_u.contains(".m3u8");
                    let proxied_url = Some(self.proxy.register_stream(ProxyTicket {
                        url: raw_u.clone(),
                        headers: headers.clone(),
                        format: if is_hls { "hls".into() } else { fmt.clone() },
                        cenc_key: None,
                        strip_fake_header: false,
                        hls_key_override: None,
                        hls_key_bytes: None,
                        inline_manifest: None,
                        image_transform: None,
                    }));
                    let poster = {
                        let p_raw = str_field(item.get("poster"));
                        if let Ok(pu) = Url::parse(&p_raw) {
                            if (pu.scheme() == "https" || pu.scheme() == "http")
                                && pu.host_str().map(|h| policy.allows_host(h)).unwrap_or(false)
                                && is_safe_playback_url(&p_raw, true)
                            {
                                let ph = clean_headers(item.get("posterHeaders").or_else(|| item.get("headers")));
                                let ph_val = if ph.is_empty() { None } else { Some(json!(ph)) };
                                Some(self.proxy_image_if_needed(
                                    plugin,
                                    &p_raw,
                                    ph_val.as_ref(),
                                    item.get("posterTransform").or_else(|| item.get("transform")),
                                ))
                            } else {
                                None
                            }
                        } else {
                            None
                        }
                    };
                    let caption = opt_str_field(item.get("caption")).map(|s| s.chars().take(300).collect());
                    blocks.push(DetailBlock {
                        kind: "video".into(),
                        url: Some(raw_u),
                        proxied_url,
                        format: Some(if is_hls { "hls".into() } else { fmt }),
                        poster,
                        headers,
                        caption,
                        ..Default::default()
                    });
                }
                _ => {}
            }
        }
        (blocks, unauth_domains)
    }

    async fn run_play(
        &self,
        pid: &str,
        id: &str,
        ep_id: &str,
        line: &str,
    ) -> Result<Value, (String, String)> {
        if ep_id.starts_with("http://") || ep_id.starts_with("https://") {
            let fmt = if ep_id.to_ascii_lowercase().contains(".m3u8") {
                "hls"
            } else {
                "mp4"
            };
            return Ok(json!(PlayResult {
                streams: vec![StreamItem {
                    name: "默认画质".into(),
                    url: ep_id.to_string(),
                    proxied_url: Some(ep_id.to_string()),
                    format: fmt.into(),
                    headers: HashMap::new(),
                    key: None,
                    proxy: None,
                }],
                subtitles: vec![],
                danmaku: vec![],
                expires_at: None,
                skip_intro_end: None,
            }));
        }

        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let raw = invoke_idj1(
            plugin.clone(),
            script,
            dir.clone(),
            "play".into(),
            json!({ "id": id, "episodeId": ep_id, "line": line }),
            self.log_sink(),
        )
        .await?;

        let mut streams = Vec::new();
        if let Some(arr) = raw.get("streams").and_then(|v| v.as_array()) {
            for s in arr.iter().take(12) {
                let url = str_field(s.get("url"));
                if url.is_empty() {
                    continue;
                }
                if !is_safe_playback_url(&url, true) {
                    self.push_log(pid, "WARN", &format!("丢弃非公网/受限播放流地址：{}", url));
                    continue;
                }
                let lower_u = url.to_ascii_lowercase();
                let format = opt_str_field(s.get("format")).unwrap_or_else(|| {
                    if lower_u.contains(".m3u8") {
                        "hls".into()
                    } else {
                        "mp4".into()
                    }
                });
                let mut headers = HashMap::new();
                if let Some(hobj) = s.get("headers").and_then(|v| v.as_object()) {
                    for (k, v) in hobj {
                        if let Some(vs) = v.as_str() {
                            headers.insert(k.clone(), vs.to_string());
                        }
                    }
                }
                // Forward matching plugin cookie jar cookies onto playback stream if plugin didn't pass Cookie explicitly
                let has_cookie_hdr = headers.keys().any(|k| k.eq_ignore_ascii_case("cookie"));
                if !has_cookie_hdr {
                    let cookies = load_plugin_cookies(&dir);
                    if !cookies.is_empty() {
                        if let Ok(parsed_u) = Url::parse(&url) {
                            let share = plugin
                                .manifest
                                .permissions
                                .cookie_share
                                .as_deref()
                                .unwrap_or(&[]);
                            if let Some(ck) = cookie_header_for_url(&cookies, &parsed_u, share) {
                                headers.insert("Cookie".to_string(), ck);
                            }
                        }
                    }
                }
                let proxy_cfg = s.get("proxy").cloned();
                let raw_key = opt_str_field(s.get("key")).or_else(|| {
                    proxy_cfg
                        .as_ref()
                        .and_then(|p| p.pointer("/drm/key"))
                        .and_then(|v| v.as_str())
                        .filter(|k| !k.is_empty())
                        .map(|k| k.to_string())
                });
                let mut inline_manifest: Option<String> = None;
                let mut hls_key_bytes: Option<Vec<u8>> = None;
                if let Some(m) = s.get("hlsManifest").and_then(|v| v.as_str()) {
                    if m.contains("#EXTM3U") && m.len() <= (2 << 20) {
                        inline_manifest = Some(m.to_string());
                    }
                } else if let Some(hls_obj) = s.get("hls").and_then(|v| v.as_object()) {
                    if let Some(m) = hls_obj.get("manifest").and_then(|v| v.as_str()) {
                        if m.contains("#EXTM3U") && m.len() <= (2 << 20) {
                            inline_manifest = Some(m.to_string());
                        }
                    }
                    if let Some(keys_map) = hls_obj.get("keys").and_then(|v| v.as_object()) {
                        for val in keys_map.values() {
                            if let Some(b64) = val.as_str() {
                                if let Ok(kd) = decode_bytes(b64, Some("base64")) {
                                    if kd.len() == 16 {
                                        hls_key_bytes = Some(kd);
                                        break;
                                    }
                                }
                            }
                        }
                    }
                }

                let is_cenc = format.eq_ignore_ascii_case("cenc");
                let is_hls = !is_cenc
                    && (format.eq_ignore_ascii_case("hls")
                        || inline_manifest.is_some()
                        || hls_key_bytes.is_some()
                        || lower_u.contains(".m3u8"));
                let cenc_key = if is_hls {
                    if hls_key_bytes.is_none() {
                        if let Some(ref rk) = raw_key {
                            if let Ok(kd) = decode_bytes(rk, Some("hex")).or_else(|_| decode_bytes(rk, Some("base64"))) {
                                if kd.len() == 16 {
                                    hls_key_bytes = Some(kd);
                                }
                            }
                        }
                    }
                    None
                } else {
                    raw_key.clone()
                };

                let strip_fake = proxy_cfg
                    .as_ref()
                    .and_then(|p| p.get("stripFakeHeader"))
                    .map(|v| !v.is_null() && v != &json!(false))
                    .unwrap_or(false);
                let hls_key_override = proxy_cfg
                    .as_ref()
                    .and_then(|p| p.get("hlsKey"))
                    .and_then(|v| v.as_str())
                    .map(|k| k.to_string());

                let is_remote_http = lower_u.starts_with("http://") || lower_u.starts_with("https://");
                let already_local = lower_u.starts_with("http://127.0.0.1:") || lower_u.starts_with("http://localhost:");
                let proxied_url = if is_remote_http && !already_local {
                    Some(self.proxy.register_stream(ProxyTicket {
                        url: url.clone(),
                        headers: headers.clone(),
                        format: if is_hls { "hls".into() } else { format.clone() },
                        cenc_key: cenc_key.clone(),
                        strip_fake_header: strip_fake,
                        hls_key_override,
                        hls_key_bytes,
                        inline_manifest,
                        image_transform: None,
                    }))
                } else {
                    Some(url.clone())
                };
                streams.push(StreamItem {
                    name: opt_str_field(s.get("name")).unwrap_or_else(|| "默认".to_string()),
                    url,
                    proxied_url,
                    format: if is_hls { "hls".into() } else { format },
                    headers,
                    key: raw_key,
                    proxy: proxy_cfg,
                });
            }
        }

        let subtitles: Vec<SubtitleItem> = raw
            .get("subtitles")
            .and_then(|v| v.as_array())
            .map(|a| {
                a.iter()
                    .filter_map(|x| {
                        Some(SubtitleItem {
                            url: x.get("url")?.as_str()?.to_string(),
                            lang: opt_str_field(x.get("lang")).unwrap_or_else(|| "zh".to_string()),
                            format: opt_str_field(x.get("format"))
                                .unwrap_or_else(|| "vtt".to_string()),
                        })
                    })
                    .collect()
            })
            .unwrap_or_default();

        let mut danmaku = parse_danmaku_value(raw.get("danmaku"));
        // If play() didn't inline danmaku items and the plugin declares `danmaku`, fetch it transparently!
        if danmaku.is_empty() && plugin.manifest.capabilities.iter().any(|c| c == "danmaku") {
            if let Ok(dm_val) = self
                .run_danmaku(
                    pid,
                    json!({
                        "id": id,
                        "seriesId": id,
                        "episodeId": ep_id,
                        "episodeKey": ep_id,
                        "line": line
                    }),
                )
                .await
            {
                danmaku = parse_danmaku_value(Some(&dm_val));
            }
        }

        Ok(json!(PlayResult {
            streams,
            subtitles,
            danmaku,
            expires_at: raw.get("expiresAt").and_then(|v| v.as_i64()),
            skip_intro_end: raw.pointer("/skip/introEnd").and_then(|v| v.as_f64()),
        }))
    }

    async fn run_danmaku(&self, pid: &str, arg: Value) -> Result<Value, (String, String)> {
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let raw = invoke_idj1(
            plugin,
            script,
            dir,
            "danmaku".into(),
            arg,
            self.log_sink(),
        )
        .await?;
        let mut items = parse_danmaku_value(Some(&raw));
        // Support `{ xml: "<i ...><d p=\"...\">text</d></i>" }` or direct XML string
        if items.is_empty() {
            let xml_str = raw
                .as_str()
                .or_else(|| raw.get("xml").and_then(|v| v.as_str()))
                .unwrap_or("");
            if !xml_str.is_empty() {
                items = parse_danmaku_xml(xml_str);
            }
        }
        Ok(json!({ "items": items }))
    }

    async fn run_comic_pages(
        &self,
        pid: &str,
        manga_id: &str,
        chapter_id: &str,
    ) -> Result<Value, (String, String)> {
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let raw = invoke_idj1(
            plugin.clone(),
            script,
            dir.clone(),
            "pages".into(),
            json!({
                "id": manga_id,
                "mangaId": manga_id,
                "chapterId": chapter_id,
            }),
            self.log_sink(),
        )
        .await?;
        let mut base_headers = HashMap::new();
        if let Some(hobj) = raw.get("headers").and_then(|v| v.as_object()) {
            for (k, v) in hobj {
                if let Some(vs) = v.as_str() {
                    base_headers.insert(k.clone(), vs.to_string());
                }
            }
        }
        let cookies = load_plugin_cookies(&dir);
        let share_rules = plugin
            .manifest
            .permissions
            .cookie_share
            .as_deref()
            .unwrap_or(&[]);
        let mut images = Vec::new();
        if let Some(arr) = raw.get("images").and_then(|v| v.as_array()) {
            for item in arr {
                let (url, tf, item_hdrs) = if let Some(u) = item.as_str() {
                    (u.trim().to_string(), None, None)
                } else {
                    (
                        str_field(item.get("url")),
                        item.get("transform").filter(|v| v.is_object()).cloned(),
                        item.get("headers").and_then(|v| v.as_object()),
                    )
                };
                if url.is_empty() || (!url.starts_with("http://") && !url.starts_with("https://")) {
                    continue;
                }
                let mut merged_hdrs = base_headers.clone();
                if let Some(ih) = item_hdrs {
                    for (k, v) in ih {
                        if let Some(vs) = v.as_str() {
                            merged_hdrs.insert(k.clone(), vs.to_string());
                        }
                    }
                }
                if !merged_hdrs.keys().any(|k| k.eq_ignore_ascii_case("user-agent")) {
                    merged_hdrs.insert(
                        "User-Agent".to_string(),
                        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15".to_string(),
                    );
                }
                if !cookies.is_empty() && !merged_hdrs.keys().any(|k| k.eq_ignore_ascii_case("cookie")) {
                    if let Ok(parsed) = Url::parse(&url) {
                        if let Some(ck) = cookie_header_for_url(&cookies, &parsed, share_rules) {
                            merged_hdrs.insert("Cookie".to_string(), ck);
                        }
                    }
                }
                let proxied = Some(self.proxy.register_image(ProxyTicket {
                    url: url.clone(),
                    headers: merged_hdrs.clone(),
                    format: "image".into(),
                    image_transform: tf.clone(),
                    ..Default::default()
                }));
                images.push(ComicImageItem {
                    url,
                    proxied_url: proxied,
                    headers: merged_hdrs,
                    transform: tf,
                });
            }
        }
        Ok(json!(ComicPagesResult { images }))
    }

    // ==================== Generic Plugin Accounts & QR Auth ====================

    async fn run_auth_qr_start(&self, pid: &str) -> Result<Value, (String, String)> {
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let raw = invoke_idj1(
            plugin,
            script,
            dir,
            "authQrStart".into(),
            json!({}),
            self.log_sink(),
        )
        .await?;
        let token = str_field(raw.get("token"));
        let mut qr_img = str_field(raw.get("qrImage"));
        if let Some(idx) = qr_img.find("base64,") {
            qr_img = qr_img[idx + 7..].trim().to_string();
        }
        let qr_url = str_field(raw.get("qrUrl"));
        let expires_in = raw
            .get("expiresIn")
            .and_then(|v| v.as_i64())
            .unwrap_or(180)
            .max(30);
        let extra = raw.get("extra").cloned().unwrap_or(json!({}));
        Ok(json!({
            "pluginId": pid,
            "token": token,
            "qrImageBase64": if qr_img.is_empty() { Value::Null } else { json!(qr_img) },
            "qrUrl": if qr_url.is_empty() { Value::Null } else { json!(qr_url) },
            "expiresIn": expires_in,
            "extra": extra
        }))
    }

    async fn run_auth_qr_poll(
        &self,
        pid: &str,
        token: &str,
        extra: Value,
    ) -> Result<Value, (String, String)> {
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let raw = invoke_idj1(
            plugin,
            script,
            dir,
            "authQrPoll".into(),
            json!({ "token": token, "extra": extra }),
            self.log_sink(),
        )
        .await?;
        let status = str_field(raw.get("status")).to_ascii_lowercase();
        let message = str_field(raw.get("message"));
        let mut profile: Value = Value::Null;
        if status == "confirmed" {
            if let Ok(p) = self.run_account_profile(pid).await {
                profile = p;
            }
        }
        Ok(json!({
            "status": if status.is_empty() { "failed" } else { status.as_str() },
            "message": message,
            "profile": profile
        }))
    }

    async fn run_account_profile(&self, pid: &str) -> Result<Value, (String, String)> {
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let cookie_count = load_plugin_cookies(&dir).len();
        let existing = self.store.read().state.account_profiles.get(pid).cloned();
        let raw = invoke_idj1(
            plugin.clone(),
            script,
            dir,
            "accountProfile".into(),
            json!({}),
            self.log_sink(),
        )
        .await?;
        let logged_in = raw.get("loggedIn").and_then(|v| v.as_bool()).unwrap_or(false);
        let nick_raw = str_field(raw.get("nickname").or_else(|| raw.get("name")));
        let nick = if nick_raw.is_empty() && logged_in {
            format!("{} 用户", plugin.manifest.name)
        } else {
            nick_raw
        };
        if logged_in && !nick.is_empty() {
            let av_raw = str_field(
                raw.get("avatar")
                    .or_else(|| raw.get("avatarUrl"))
                    .or_else(|| raw.get("avatarURL"))
                    .or_else(|| raw.get("pic")),
            );
            let avatar_url = self.proxy_image_if_needed(&plugin, &av_raw, None, None);
            let subtitle = str_field(
                raw.get("subtitle")
                    .or_else(|| raw.get("signature"))
                    .or_else(|| raw.get("bio"))
                    .or_else(|| raw.get("desc")),
            );
            let vip_label = str_field(
                raw.get("vipLabel")
                    .or_else(|| raw.get("badge"))
                    .or_else(|| raw.get("vip")),
            );
            let level = raw.get("level").and_then(|v| v.as_i64()).map(|n| n as i32);
            let playlist_count = raw
                .get("playlistCount")
                .and_then(|v| v.as_u64())
                .map(|n| n as usize)
                .or_else(|| existing.as_ref().and_then(|e| e.playlist_count));
            let prof = PluginAccountProfile {
                id: str_field(raw.get("id").or_else(|| raw.get("uid")).or_else(|| raw.get("userId"))),
                nickname: nick,
                avatar_url,
                subtitle,
                vip_label,
                level,
                playlist_count,
                cookie_count,
                last_synced_at_ms: existing.as_ref().and_then(|e| e.last_synced_at_ms),
                last_sync_note: existing.as_ref().map(|e| e.last_sync_note.clone()).unwrap_or_default(),
            };
            {
                let mut s = self.store.write();
                s.state.account_profiles.insert(pid.to_string(), prof.clone());
                let _ = s.save();
            }
            return Ok(json!({ "loggedIn": true, "profile": prof }));
        }
        {
            let mut s = self.store.write();
            s.state.account_profiles.remove(pid);
            let _ = s.save();
        }
        Ok(json!({ "loggedIn": false, "profile": Value::Null }))
    }

    async fn run_import_cookies(
        &self,
        pid: &str,
        url: &str,
        cookies: &str,
    ) -> Result<Value, (String, String)> {
        let (plugin, _script, dir) = self.load_plugin_bundle(pid)?;
        let target_url = if !url.trim().is_empty() {
            url.trim().to_string()
        } else if let Some(ref lu) = plugin.manifest.login_url {
            lu.clone()
        } else if let Some(dom) = plugin.manifest.permissions.http.first() {
            format!("https://{}/", dom.trim_start_matches("*."))
        } else {
            String::new()
        };
        let imported = import_raw_cookies(
            &dir,
            &target_url,
            cookies,
            &plugin.manifest.permissions.http,
        )
        .map_err(|e| ("E_PARSE".into(), e))?;
        self.push_log(pid, "OK", &format!("已手动导入 {} 条登录 Cookie", imported));

        // Verify login status via plugin's `accountProfile` if supported
        if plugin.manifest.capabilities.iter().any(|c| c == "accountProfile") {
            let prof_res = self.run_account_profile(pid).await?;
            if prof_res.get("loggedIn").and_then(|v| v.as_bool()) == Some(true) {
                return Ok(json!({
                    "ok": true,
                    "imported": imported,
                    "loggedIn": true,
                    "profile": prof_res.get("profile").cloned().unwrap_or(Value::Null)
                }));
            }
            return Ok(json!({
                "ok": true,
                "imported": imported,
                "loggedIn": false,
                "message": "Cookie 已写入，但插件未检测到登录态；请确认复制了完整登录后的 Cookie（含核心会话字段）"
            }));
        }

        // Plugin declares permissions.login without accountProfile: create cookie-session profile
        let prof = PluginAccountProfile {
            id: String::new(),
            nickname: format!("{}（已导入会话）", plugin.manifest.name),
            avatar_url: String::new(),
            subtitle: format!("已导入 {} 条 Cookie", imported),
            cookie_count: imported,
            last_synced_at_ms: Some(chrono::Utc::now().timestamp_millis()),
            last_sync_note: format!("已导入 {} 条 Cookie", imported),
            ..Default::default()
        };
        {
            let mut s = self.store.write();
            s.state.account_profiles.insert(pid.to_string(), prof.clone());
            let _ = s.save();
        }
        Ok(json!({
            "ok": true,
            "imported": imported,
            "loggedIn": true,
            "profile": prof
        }))
    }

    async fn run_account_sync(&self, pid: &str) -> Result<Value, (String, String)> {
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let mut synced_hist = 0usize;
        let mut synced_fav = 0usize;

        if plugin.manifest.capabilities.iter().any(|c| c == "accountHistory") {
            if let Ok(raw) = invoke_idj1(
                plugin.clone(),
                script.clone(),
                dir.clone(),
                "accountHistory".into(),
                json!({ "page": 1 }),
                self.log_sink(),
            )
            .await
            {
                if let Some(arr) = raw.get("items").and_then(|v| v.as_array()) {
                    // Build entries and proxy image URLs BEFORE acquiring `self.store.write()`
                    // to avoid lock contention or re-entrant lock ordering hazards.
                    let total = arr.len().min(200);
                    let mut incoming_entries: Vec<(String, WatchProgress)> = Vec::new();
                    for (idx, it) in arr.iter().take(200).enumerate() {
                        let sid_raw = str_field(it.get("seriesId").or_else(|| it.get("id")));
                        let title = str_field(it.get("title"));
                        if sid_raw.is_empty() {
                            continue;
                        }
                        let full_sid = format!("{}:{}", pid, sid_raw);
                        let cover = self.proxy_image_if_needed(&plugin, &str_field(it.get("cover")), None, None);
                        let ep = it.get("episodeNumber").and_then(|v| v.as_u64()).unwrap_or(1).max(1) as usize;
                        let sec = it.get("positionMs").and_then(|v| v.as_f64()).unwrap_or(0.0) / 1000.0;
                        let dur = it.get("durationMs").and_then(|v| v.as_f64()).unwrap_or(0.0) / 1000.0;
                        let raw_upd = it.get("updatedAtMs").and_then(|v| v.as_i64()).unwrap_or(0);
                        let upd = if raw_upd > 1_000_000_000_000 {
                            raw_upd
                        } else if raw_upd > 1_000_000_000 {
                            raw_upd * 1000
                        } else if raw_upd > 0 {
                            raw_upd
                        } else {
                            (total.min(999).saturating_sub(idx)).max(1) as i64
                        };
                        let entry = WatchProgress {
                            sid: full_sid,
                            plugin_id: pid.to_string(),
                            title: if title.is_empty() { sid_raw.clone() } else { title },
                            cover,
                            ep_index: ep.saturating_sub(1),
                            ep,
                            sec,
                            dur,
                            updated_at_ms: upd,
                            ep_title: Some(format!("第{}集", ep)),
                            ep_group: None,
                        };
                        incoming_entries.push((sid_raw, entry));
                    }
                    let mut s = self.store.write();
                    for (sid_raw, mut entry) in incoming_entries {
                        if let Some(ex) = s.state.history.iter_mut().find(|h| h.sid == entry.sid) {
                            let incoming_title_placeholder =
                                entry.title.trim().is_empty() || entry.title.trim() == sid_raw;
                            let existing_title_placeholder =
                                ex.title.trim().is_empty() || ex.title.trim() == sid_raw;
                            let incoming_wins = if (1..=999).contains(&ex.updated_at_ms)
                                && (1..=999).contains(&entry.updated_at_ms)
                            {
                                true
                            } else {
                                entry.updated_at_ms >= ex.updated_at_ms
                            };
                            if incoming_wins {
                                if incoming_title_placeholder && !existing_title_placeholder {
                                    entry.title = ex.title.clone();
                                }
                                if entry.cover.trim().is_empty() && !ex.cover.trim().is_empty() {
                                    entry.cover = ex.cover.clone();
                                }
                                *ex = entry;
                            } else {
                                if existing_title_placeholder && !incoming_title_placeholder {
                                    ex.title = entry.title;
                                }
                                if ex.cover.trim().is_empty() && !entry.cover.trim().is_empty() {
                                    ex.cover = entry.cover;
                                }
                            }
                        } else {
                            s.state.history.push(entry);
                        }
                        synced_hist += 1;
                    }
                    s.state.history.sort_by(|a, b| b.updated_at_ms.cmp(&a.updated_at_ms));
                    s.state.history.truncate(200);
                    let _ = s.save();
                }
            }
        }

        if plugin.manifest.capabilities.iter().any(|c| c == "accountFavorites") {
            if let Ok(raw) = invoke_idj1(
                plugin.clone(),
                script,
                dir,
                "accountFavorites".into(),
                json!({ "page": 1 }),
                self.log_sink(),
            )
            .await
            {
                if let Some(arr) = raw.get("items").and_then(|v| v.as_array()) {
                    let fav_total = arr.len().min(200);
                    let mut incoming_favs: Vec<FavoriteMedia> = Vec::new();
                    for (idx, it) in arr.iter().take(200).enumerate() {
                        let sid_raw = str_field(it.get("id").or_else(|| it.get("seriesId")));
                        let title = str_field(it.get("title"));
                        if sid_raw.is_empty() || title.is_empty() {
                            continue;
                        }
                        let full_sid = format!("{}:{}", pid, sid_raw);
                        let cover = self.proxy_image_if_needed(&plugin, &str_field(it.get("cover")), None, None);
                        let raw_upd = it.get("updatedAtMs").and_then(|v| v.as_i64()).unwrap_or(0);
                        let upd = if raw_upd > 1_000_000_000_000 {
                            raw_upd
                        } else if raw_upd > 1_000_000_000 {
                            raw_upd * 1000
                        } else if raw_upd > 0 {
                            raw_upd
                        } else {
                            (fav_total.min(999).saturating_sub(idx)).max(1) as i64
                        };
                        incoming_favs.push(FavoriteMedia {
                            sid: full_sid,
                            plugin_id: pid.to_string(),
                            title,
                            cover,
                            updated_at_ms: upd,
                        });
                    }
                    let mut s = self.store.write();
                    for fav in incoming_favs.into_iter().rev() {
                        if let Some(ex) = s.state.favorites.iter_mut().find(|f| f.sid == fav.sid) {
                            if ex.cover.trim().is_empty() && !fav.cover.trim().is_empty() {
                                ex.cover = fav.cover;
                            }
                        } else {
                            s.state.favorites.insert(0, fav);
                        }
                        synced_fav += 1;
                    }
                    let _ = s.save();
                }
            }
        }
        let mut synced_playlists = 0usize;
        if plugin.manifest.capabilities.iter().any(|c| c == "accountPlaylists") {
            if let Ok((_, script_p, dir_p)) = self.load_plugin_bundle(pid) {
                if let Ok(raw) = invoke_idj1(
                    plugin.clone(),
                    script_p,
                    dir_p,
                    "accountPlaylists".into(),
                    json!({}),
                    self.log_sink(),
                )
                .await
                {
                    let arr = raw
                        .get("items")
                        .and_then(|v| v.as_array())
                        .or_else(|| raw.as_array());
                    if let Some(list) = arr {
                        synced_playlists = list.len();
                    }
                }
            }
        }
        let now_ms = chrono::Utc::now().timestamp_millis();
        let mut note_parts: Vec<String> = Vec::new();
        if synced_hist > 0 {
            note_parts.push(format!("历史 {} 条", synced_hist));
        }
        if synced_fav > 0 {
            note_parts.push(format!("收藏 {} 条", synced_fav));
        }
        if synced_playlists > 0 {
            note_parts.push(format!("云歌单 {} 个", synced_playlists));
        }
        let note = if note_parts.is_empty() {
            "云端数据已是最新".to_string()
        } else {
            format!("已同步 {}", note_parts.join(" · "))
        };
        {
            let mut s = self.store.write();
            if let Some(prof) = s.state.account_profiles.get_mut(pid) {
                prof.last_synced_at_ms = Some(now_ms);
                prof.last_sync_note = note.clone();
                if synced_playlists > 0 {
                    prof.playlist_count = Some(synced_playlists);
                }
            }
            let _ = s.save();
        }
        Ok(json!({
            "historySynced": synced_hist,
            "favoritesSynced": synced_fav,
            "playlistsSynced": synced_playlists,
            "note": note
        }))
    }

    async fn run_account_report_progress(
        &self,
        pid: &str,
        arg: Value,
    ) -> Result<Value, (String, String)> {
        if !self.store.read().state.account_profiles.contains_key(pid) {
            return Ok(json!({ "skipped": true }));
        }
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        if !plugin
            .manifest
            .capabilities
            .iter()
            .any(|c| c == "accountReportProgress")
        {
            return Ok(json!({ "skipped": true }));
        }
        let _ = invoke_idj1(
            plugin,
            script,
            dir,
            "accountReportProgress".into(),
            arg,
            self.log_sink(),
        )
        .await;
        Ok(json!({ "ok": true }))
    }

    async fn run_account_set_favorite(
        &self,
        pid: &str,
        arg: Value,
    ) -> Result<Value, (String, String)> {
        if !self.store.read().state.account_profiles.contains_key(pid) {
            return Ok(json!({ "skipped": true }));
        }
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        if !plugin
            .manifest
            .capabilities
            .iter()
            .any(|c| c == "accountSetFavorite")
        {
            return Ok(json!({ "skipped": true }));
        }
        let _ = invoke_idj1(
            plugin,
            script,
            dir,
            "accountSetFavorite".into(),
            arg,
            self.log_sink(),
        )
        .await;
        Ok(json!({ "ok": true }))
    }

    async fn run_account_logout(&self, pid: &str) -> Result<Value, (String, String)> {
        if let Ok((plugin, script, dir)) = self.load_plugin_bundle(pid) {
            if plugin.manifest.capabilities.iter().any(|c| c == "accountLogout") {
                let _ = invoke_idj1(
                    plugin,
                    script,
                    dir.clone(),
                    "accountLogout".into(),
                    json!({}),
                    self.log_sink(),
                )
                .await;
            }
            clear_plugin_cookies(&dir);
        }
        let mut s = self.store.write();
        s.state.account_profiles.remove(pid);
        s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
        Ok(json!(true))
    }

    // ==================== Unified Music Hub ====================

    fn list_music_sources(&self) -> Value {
        let s = self.store.read();
        let mut out = Vec::new();
        for p in &s.state.plugins {
            if p.manifest.kind != PluginType::Music {
                continue;
            }
            let prof = s.state.account_profiles.get(&p.id);
            out.push(json!({
                "id": p.id,
                "name": p.manifest.name,
                "protocol": "idj1",
                "version": p.manifest.version,
                "author": p.manifest.author.name,
                "enabled": p.enabled,
                "capabilities": p.manifest.capabilities,
                "allowsLogin": p.manifest.permissions.login.unwrap_or(false),
                "supportsQrLogin": p.manifest.permissions.login.unwrap_or(false)
                    && p.manifest.capabilities.iter().any(|c| c == "authQrStart")
                    && p.manifest.capabilities.iter().any(|c| c == "authQrPoll"),
                "profile": prof
            }));
        }
        for m in &s.state.music_plugins {
            out.push(json!({
                "id": m.id,
                "name": m.name,
                "protocol": m.protocol,
                "version": m.version,
                "author": m.author,
                "enabled": m.enabled,
                "capabilities": m.capabilities,
                "allowsLogin": false,
                "supportsQrLogin": false,
                "profile": Value::Null
            }));
        }
        json!({ "sources": out })
    }

    fn enabled_idj1_music_plugins(&self, cap: &str, filter_pid: Option<&str>) -> Vec<InstalledPlugin> {
        let s = self.store.read();
        s.state
            .plugins
            .iter()
            .filter(|p| {
                p.enabled
                    && p.manifest.kind == PluginType::Music
                    && (filter_pid.is_none() || filter_pid == Some(p.id.as_str()))
                    && (cap.is_empty() || p.manifest.capabilities.iter().any(|c| c == cap))
            })
            .cloned()
            .collect()
    }

    fn parse_idj1_tracks(
        &self,
        raw: Option<&Value>,
        plugin: &InstalledPlugin,
        limit: usize,
    ) -> Vec<MusicTrack> {
        let mut out = Vec::new();
        let mut seen = HashSet::new();
        let Some(arr) = raw.and_then(|v| v.as_array()) else {
            return out;
        };
        for o in arr.iter().take(limit) {
            let sid = str_field(o.get("id"));
            let title = str_field(o.get("title").or_else(|| o.get("name")));
            if sid.is_empty() || title.is_empty() || !seen.insert(sid.clone()) {
                continue;
            }
            let artist = opt_str_field(o.get("artist").or_else(|| o.get("singer")))
                .unwrap_or_else(|| "未知歌手".to_string());
            let album = str_field(o.get("album").or_else(|| o.get("albumName")));
            let raw_cover = str_field(
                o.get("cover")
                    .or_else(|| o.get("artwork"))
                    .or_else(|| o.get("picUrl"))
                    .or_else(|| o.get("pic"))
                    .or_else(|| o.get("img"))
                    .or_else(|| o.get("coverUrl"))
                    .or_else(|| o.get("albumPic")),
            );
            let cover = self.proxy_image_if_needed(&plugin, &raw_cover, None, None);
            let dur_raw = o.get("duration").and_then(|v| v.as_f64()).unwrap_or(0.0);
            let duration_ms = if dur_raw > 10_000.0 {
                dur_raw as i64
            } else {
                (dur_raw * 1000.0) as i64
            };
            let quality_label = opt_str_field(o.get("quality")).unwrap_or_else(|| "标准".to_string());
            let ent = str_field(o.get("entitlement")).to_ascii_lowercase();
            let entitlement = if ent == "preview" || ent == "unavailable" {
                ent
            } else {
                "full".to_string()
            };
            let mut stream_headers = HashMap::new();
            if let Some(h) = o.get("headers").and_then(|v| v.as_object()) {
                for (k, v) in h {
                    if let Some(vs) = v.as_str() {
                        stream_headers.insert(k.clone(), vs.to_string());
                    }
                }
            }
            out.push(MusicTrack {
                id: sid,
                plugin_id: plugin.id.clone(),
                platform: plugin.manifest.name.clone(),
                title,
                artist,
                album,
                cover,
                duration_ms,
                quality_label,
                entitlement,
                extra_hash: opt_str_field(o.get("extraHash")),
                artist_id: opt_str_field(o.get("artistId")),
                album_id: opt_str_field(o.get("albumId")),
                lx_platform: opt_str_field(o.get("lxPlatform")).map(|s| s.to_ascii_lowercase()),
                stream_url: opt_str_field(o.get("url")),
                stream_headers,
                raw: Some(o.clone()),
            });
        }
        out
    }

    async fn music_charts(&self, filter_pid: Option<&str>) -> Result<Value, (String, String)> {
        let targets = self.enabled_idj1_music_plugins("charts", filter_pid);
        let futs = targets.into_iter().map(|pl| async move {
            let Ok((_, script, dir)) = self.load_plugin_bundle(&pl.id) else {
                return Vec::new();
            };
            let Ok(raw) = invoke_idj1(
                pl.clone(),
                script,
                dir,
                "charts".into(),
                json!({ "limit": 10 }),
                self.log_sink(),
            )
            .await
            else {
                return Vec::new();
            };
            let arr = raw
                .get("items")
                .and_then(|v| v.as_array())
                .or_else(|| raw.as_array())
                .cloned()
                .unwrap_or_default();
            let mut charts = Vec::new();
            for o in arr.iter().take(10) {
                let cid = str_field(o.get("id"));
                let name = str_field(o.get("name"));
                if cid.is_empty() || name.is_empty() {
                    continue;
                }
                let tracks = self.parse_idj1_tracks(o.get("tracks"), &pl, 100);
                let mut covers = Vec::new();
                let main_cov = self.proxy_image_if_needed(&pl, &str_field(o.get("cover")), None, None);
                if !main_cov.is_empty() {
                    covers.push(main_cov);
                }
                for t in &tracks {
                    if !t.cover.is_empty() && !covers.contains(&t.cover) {
                        covers.push(t.cover.clone());
                        if covers.len() >= 4 {
                            break;
                        }
                    }
                }
                charts.push(MusicChart {
                    id: cid,
                    plugin_id: pl.id.clone(),
                    plugin_name: pl.manifest.name.clone(),
                    name,
                    subtitle: opt_str_field(o.get("subtitle").or_else(|| o.get("updateFrequency")))
                        .unwrap_or_else(|| pl.manifest.name.clone()),
                    updated_label: opt_str_field(o.get("updatedLabel"))
                        .unwrap_or_else(|| "实时更新".to_string()),
                    covers,
                    tracks,
                });
            }
            charts
        });
        let all: Vec<MusicChart> = join_all(futs).await.into_iter().flatten().collect();
        Ok(json!({ "charts": all }))
    }

    async fn music_playlists(&self, filter_pid: Option<&str>) -> Result<Value, (String, String)> {
        let targets = self.enabled_idj1_music_plugins("playlists", filter_pid);
        let futs = targets.into_iter().map(|pl| async move {
            let Ok((_, script, dir)) = self.load_plugin_bundle(&pl.id) else {
                return (Vec::new(), false);
            };
            let Ok(raw) = invoke_idj1(
                pl.clone(),
                script,
                dir,
                "playlists".into(),
                json!({ "limit": 12 }),
                self.log_sink(),
            )
            .await
            else {
                return (Vec::new(), false);
            };
            let personalized = raw.get("personalized").and_then(|v| v.as_bool()).unwrap_or(false);
            let arr = raw
                .get("items")
                .and_then(|v| v.as_array())
                .or_else(|| raw.as_array())
                .cloned()
                .unwrap_or_default();
            let mut list = Vec::new();
            for item in arr.iter().take(12) {
                let rid = str_field(item.get("id"));
                let name = str_field(item.get("name"));
                if rid.is_empty() || name.is_empty() {
                    continue;
                }
                let tracks = self.parse_idj1_tracks(item.get("tracks"), &pl, 200);
                let cnt = item
                    .get("trackCount")
                    .and_then(|v| v.as_u64())
                    .map(|n| n as usize)
                    .unwrap_or(tracks.len());
                let play_count_text = str_field(item.get("playCountText"));
                let subtitle = opt_str_field(item.get("subtitle")).unwrap_or_else(|| {
                    if play_count_text.is_empty() {
                        pl.manifest.name.clone()
                    } else {
                        format!("{} · {}", pl.manifest.name, play_count_text)
                    }
                });
                list.push(MusicPlaylist {
                    id: rid,
                    plugin_id: pl.id.clone(),
                    plugin_name: pl.manifest.name.clone(),
                    name,
                    subtitle,
                    cover: self.proxy_image_if_needed(&pl, &str_field(item.get("cover")), None, None),
                    track_count: cnt,
                    play_count_text,
                    is_subscribed: item
                        .get("isSubscribed")
                        .and_then(|v| v.as_bool())
                        .unwrap_or(false),
                    tracks,
                });
            }
            (list, personalized)
        });
        let res = join_all(futs).await;
        let mut playlists = Vec::new();
        let mut personalized = false;
        for (l, p) in res {
            playlists.extend(l);
            personalized |= p;
        }
        Ok(json!({ "playlists": playlists, "personalized": personalized }))
    }

    async fn music_playlist_detail(
        &self,
        pid: &str,
        id: &str,
    ) -> Result<Value, (String, String)> {
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let raw = invoke_idj1(
            plugin.clone(),
            script,
            dir,
            "playlistDetail".into(),
            json!({ "id": id }),
            self.log_sink(),
        )
        .await?;
        let arr_val = raw
            .get("tracks")
            .or_else(|| raw.get("items"))
            .or(Some(&raw));
        let tracks = self.parse_idj1_tracks(arr_val, &plugin, 500);
        Ok(json!({ "tracks": tracks }))
    }

    async fn music_daily(&self) -> Result<Value, (String, String)> {
        let targets = self.enabled_idj1_music_plugins("daily", None);
        for pl in targets {
            if let Ok((_, script, dir)) = self.load_plugin_bundle(&pl.id) {
                if let Ok(raw) = invoke_idj1(
                    pl.clone(),
                    script,
                    dir,
                    "daily".into(),
                    json!({ "limit": 30 }),
                    self.log_sink(),
                )
                .await
                {
                    let tracks = self.parse_idj1_tracks(raw.get("items"), &pl, 30);
                    if !tracks.is_empty() {
                        let personalized = raw
                            .get("personalized")
                            .and_then(|v| v.as_bool())
                            .unwrap_or(false);
                        return Ok(json!({
                            "tracks": tracks,
                            "personalized": personalized,
                            "pluginName": pl.manifest.name
                        }));
                    }
                }
            }
        }
        Ok(json!({ "tracks": [], "personalized": false, "pluginName": "" }))
    }

    async fn music_fm(&self) -> Result<Value, (String, String)> {
        let targets = self.enabled_idj1_music_plugins("fm", None);
        for pl in targets {
            if let Ok((_, script, dir)) = self.load_plugin_bundle(&pl.id) {
                if let Ok(raw) = invoke_idj1(
                    pl.clone(),
                    script,
                    dir,
                    "fm".into(),
                    json!({ "limit": 15 }),
                    self.log_sink(),
                )
                .await
                {
                    let tracks = self.parse_idj1_tracks(raw.get("items"), &pl, 15);
                    if !tracks.is_empty() {
                        let personalized = raw
                            .get("personalized")
                            .and_then(|v| v.as_bool())
                            .unwrap_or(false);
                        let label = opt_str_field(raw.get("sourceLabel"))
                            .unwrap_or_else(|| format!("{} 私人 FM", pl.manifest.name));
                        return Ok(json!({
                            "tracks": tracks,
                            "personalized": personalized,
                            "sourceLabel": label
                        }));
                    }
                }
            }
        }
        Ok(json!({ "tracks": [], "personalized": false, "sourceLabel": "私人 FM" }))
    }

    async fn music_account_playlists(&self) -> Result<Value, (String, String)> {
        let targets = self.enabled_idj1_music_plugins("accountPlaylists", None);
        let mut all = Vec::new();
        for pl in targets {
            if !self.store.read().state.account_profiles.contains_key(&pl.id) {
                continue;
            }
            if let Ok((_, script, dir)) = self.load_plugin_bundle(&pl.id) {
                if let Ok(raw) = invoke_idj1(
                    pl.clone(),
                    script,
                    dir,
                    "accountPlaylists".into(),
                    json!({}),
                    self.log_sink(),
                )
                .await
                {
                    let arr = raw
                        .get("items")
                        .and_then(|v| v.as_array())
                        .or_else(|| raw.as_array())
                        .cloned()
                        .unwrap_or_default();
                    for item in arr.iter().take(60) {
                        let rid = str_field(item.get("id"));
                        let name = str_field(item.get("name"));
                        if rid.is_empty() || name.is_empty() {
                            continue;
                        }
                        let tracks = self.parse_idj1_tracks(item.get("tracks"), &pl, 200);
                        let cnt = item
                            .get("trackCount")
                            .and_then(|v| v.as_u64())
                            .map(|n| n as usize)
                            .unwrap_or(tracks.len());
                        all.push(MusicPlaylist {
                            id: rid,
                            plugin_id: pl.id.clone(),
                            plugin_name: pl.manifest.name.clone(),
                            name,
                            subtitle: format!("{} · 云端歌单 · {} 首", pl.manifest.name, cnt),
                            cover: self.proxy_image_if_needed(&pl, &str_field(item.get("cover")), None, None),
                            track_count: cnt,
                            play_count_text: String::new(),
                            is_subscribed: item
                                .get("isSubscribed")
                                .and_then(|v| v.as_bool())
                                .unwrap_or(false),
                            tracks,
                        });
                    }
                }
            }
        }
        Ok(json!({ "playlists": all }))
    }

    async fn music_artist(
        &self,
        pid: &str,
        id: &str,
        name: &str,
    ) -> Result<Value, (String, String)> {
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let raw = invoke_idj1(
            plugin.clone(),
            script,
            dir,
            "artist".into(),
            json!({ "id": id, "name": name }),
            self.log_sink(),
        )
        .await?;
        let songs = self.parse_idj1_tracks(raw.get("hotSongs").or_else(|| raw.get("tracks")), &plugin, 100);
        Ok(json!({
            "id": opt_str_field(raw.get("id")).unwrap_or_else(|| id.to_string()),
            "name": opt_str_field(raw.get("name")).unwrap_or_else(|| name.to_string()),
            "cover": str_field(raw.get("cover")),
            "bio": str_field(raw.get("bio")),
            "hotSongs": songs,
            "albums": raw.get("albums").cloned().unwrap_or(json!([]))
        }))
    }

    async fn music_album(
        &self,
        pid: &str,
        id: &str,
        name: &str,
        artist: &str,
    ) -> Result<Value, (String, String)> {
        let (plugin, script, dir) = self.load_plugin_bundle(pid)?;
        let raw = invoke_idj1(
            plugin.clone(),
            script,
            dir,
            "album".into(),
            json!({ "id": id, "name": name, "artist": artist }),
            self.log_sink(),
        )
        .await?;
        let tracks = self.parse_idj1_tracks(raw.get("tracks").or_else(|| raw.get("items")), &plugin, 200);
        Ok(json!({
            "id": opt_str_field(raw.get("id")).unwrap_or_else(|| id.to_string()),
            "name": opt_str_field(raw.get("name")).unwrap_or_else(|| name.to_string()),
            "artist": opt_str_field(raw.get("artist")).unwrap_or_else(|| artist.to_string()),
            "cover": str_field(raw.get("cover")),
            "releaseDate": str_field(raw.get("releaseDate")),
            "description": str_field(raw.get("description")),
            "tracks": tracks
        }))
    }

    async fn import_music_url(&self, url_str: &str) -> Result<Value, (String, String)> {
        let parsed =
            Url::parse(url_str).map_err(|_| ("E_PARSE".into(), "音乐源链接无效".into()))?;
        if is_blocked_private_host(parsed.host_str().unwrap_or("")) {
            return Err(("E_PERMISSION".into(), "禁止内网地址".into()));
        }
        let client = reqwest::Client::builder()
            .connect_timeout(std::time::Duration::from_secs(10))
            .timeout(std::time::Duration::from_secs(25))
            .build()
            .map_err(|e| ("E_INTERNAL".into(), e.to_string()))?;
        let text = client
            .get(parsed)
            .send()
            .await
            .map_err(|e| ("E_NETWORK".into(), e.to_string()))?
            .text()
            .await
            .map_err(|e| ("E_NETWORK".into(), e.to_string()))?;

        // Check if it's an idj1 music `.idjplugin` archive or subscription first
        if let Ok(val) = serde_json::from_str::<Value>(&text) {
            if val.get("manifest").is_some() && val.get("files").is_some() {
                return self.install_plugin_archive_text(&text, Some(url_str.to_string()));
            }
            if let Some(arr) = val.get("plugins").and_then(|v| v.as_array()) {
                let mut imported = Vec::new();
                for item in arr {
                    if let Some(u) = item.get("url").and_then(|v| v.as_str()) {
                        if let Ok(js_resp) = client.get(u).send().await {
                            if let Ok(js_text) = js_resp.text().await {
                                if let Ok(cfg) = self
                                    .install_music_script(&js_text, "musicfree", Some(u.to_string()))
                                    .await
                                {
                                    imported.push(cfg);
                                }
                            }
                        }
                    }
                }
                return Ok(json!({ "imported": imported }));
            }
        }
        let protocol = if text.contains("globalThis.lx") || text.contains("lx.on") {
            "lx"
        } else {
            "musicfree"
        };
        let one = self
            .install_music_script(&text, protocol, Some(url_str.to_string()))
            .await?;
        Ok(json!({ "imported": [one] }))
    }

    async fn install_music_script(
        &self,
        script: &str,
        protocol: &str,
        source_url: Option<String>,
    ) -> Result<Value, (String, String)> {
        let cfg = if protocol == "lx" {
            let (name, ver, author, _) = parse_lx_header(script, "洛雪自定义音源");
            MusicPluginConfig {
                id: format!("lx_{}", uuid::Uuid::new_v4().simple()),
                protocol: "lx".into(),
                name,
                version: if ver.is_empty() { "1.0.0".into() } else { ver },
                author,
                source_url,
                script: script.to_string(),
                enabled: true,
                capabilities: vec!["mediaSource".into()],
                nas_config: None,
                added_at_ms: chrono::Utc::now().timestamp_millis(),
                last_error: None,
            }
        } else {
            let probe = MusicPluginConfig {
                id: format!("mf_{}", uuid::Uuid::new_v4().simple()),
                protocol: "musicfree".into(),
                name: "MusicFree 音源".into(),
                version: "1.0.0".into(),
                author: String::new(),
                source_url: source_url.clone(),
                script: script.to_string(),
                enabled: true,
                capabilities: vec![],
                nas_config: None,
                added_at_ms: chrono::Utc::now().timestamp_millis(),
                last_error: None,
            };
            let meta = invoke_musicfree(probe.clone(), "inspect".into(), json!({}))
                .await
                .map_err(|e| ("E_PARSE".into(), e))?;
            MusicPluginConfig {
                name: meta
                    .get("platform")
                    .and_then(|v| v.as_str())
                    .filter(|s| !s.is_empty())
                    .unwrap_or("MusicFree 音源")
                    .to_string(),
                version: meta
                    .get("version")
                    .and_then(|v| v.as_str())
                    .unwrap_or("1.0.0")
                    .to_string(),
                author: meta
                    .get("author")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string(),
                capabilities: str_vec(meta.get("capabilities")),
                ..probe
            }
        };
        let mut s = self.store.write();
        s.state.music_plugins.push(cfg.clone());
        s.save().map_err(|e| ("E_INTERNAL".into(), e))?;
        self.push_log(
            "music",
            "OK",
            &format!("安装音乐源 {} ({})", cfg.name, cfg.protocol),
        );
        Ok(json!(cfg))
    }

    async fn search_music(
        &self,
        query: &str,
        filter_pid: Option<&str>,
    ) -> Result<Value, (String, String)> {
        if query.is_empty() {
            return Ok(json!({ "tracks": [] }));
        }
        // 1) All enabled idj1 `type: "music"` plugins concurrently
        let idj_targets = self.enabled_idj1_music_plugins("search", filter_pid);
        let idj_futs = idj_targets.into_iter().map(|pl| {
            let q = query.to_string();
            async move {
                let Ok((_, script, dir)) = self.load_plugin_bundle(&pl.id) else {
                    return Vec::new();
                };
                match invoke_idj1(
                    pl.clone(),
                    script,
                    dir,
                    "search".into(),
                    json!({ "keyword": q, "page": 1, "limit": 20 }),
                    self.log_sink(),
                )
                .await
                {
                    Ok(raw) => {
                        let arr = raw.get("items").or(Some(&raw));
                        self.parse_idj1_tracks(arr, &pl, 20)
                    }
                    Err(_) => Vec::new(),
                }
            }
        });

        // 2) MusicFree & Navidrome NAS concurrently
        let legacy_sources: Vec<MusicPluginConfig> = self
            .store
            .read()
            .state
            .music_plugins
            .iter()
            .filter(|m| m.enabled && (filter_pid.is_none() || filter_pid == Some(m.id.as_str())))
            .cloned()
            .collect();
        let legacy_futs = legacy_sources.into_iter().map(|src| {
            let q = query.to_string();
            async move {
                let mut tracks = Vec::new();
                if src.protocol == "nas" {
                    if let Some(ref ncfg) = src.nas_config {
                        if let Ok(mut list) = nas_fetch_tracks(ncfg, Some(&q), &src.id).await {
                            self.proxy_nas_track_covers(&mut list);
                            tracks.extend(list);
                        }
                    }
                } else if src.protocol == "musicfree"
                    && src.capabilities.iter().any(|c| c == "search")
                {
                    if let Ok(res) = invoke_musicfree(
                        src.clone(),
                        "search".into(),
                        json!({ "query": q, "page": 1, "type": "music" }),
                    )
                    .await
                    {
                        if let Some(arr) = res.get("data").and_then(|v| v.as_array()) {
                            for t in arr {
                                let id = str_field(t.get("id"));
                                let title = str_field(t.get("title"));
                                if id.is_empty() || title.is_empty() {
                                    continue;
                                }
                                tracks.push(MusicTrack {
                                    id,
                                    plugin_id: src.id.clone(),
                                    platform: src.name.clone(),
                                    title,
                                    artist: str_field(t.get("artist")),
                                    album: str_field(t.get("album")),
                                    cover: {
                                        let raw_c = str_field(
                                            t.get("artwork")
                                                .or_else(|| t.get("cover"))
                                                .or_else(|| t.get("picUrl"))
                                                .or_else(|| t.get("pic"))
                                                .or_else(|| t.get("img")),
                                        );
                                        if raw_c.starts_with("http://") || raw_c.starts_with("https://") {
                                            let mut hdrs = HashMap::new();
                                            hdrs.insert("User-Agent".into(), "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36".into());
                                            self.proxy.register_image(ProxyTicket {
                                                url: raw_c,
                                                headers: hdrs,
                                                ..Default::default()
                                            })
                                        } else {
                                            raw_c
                                        }
                                    },
                                    duration_ms: t
                                        .get("duration")
                                        .and_then(|v| v.as_i64())
                                        .unwrap_or(0)
                                        * 1000,
                                    quality_label: "标准".into(),
                                    entitlement: "full".into(),
                                    raw: Some(t.clone()),
                                    ..Default::default()
                                });
                            }
                        }
                    }
                }
                tracks
            }
        });

        let (idj_res, legacy_res) = futures_util::future::join(join_all(idj_futs), join_all(legacy_futs)).await;
        let mut tracks: Vec<MusicTrack> = Vec::new();
        for batch in idj_res {
            tracks.extend(batch);
        }
        for batch in legacy_res {
            tracks.extend(batch);
        }
        Ok(json!({ "tracks": tracks }))
    }

    fn proxy_nas_track_covers(&self, tracks: &mut [MusicTrack]) {
        for t in tracks.iter_mut() {
            if !t.stream_headers.is_empty()
                && (t.cover.starts_with("http://") || t.cover.starts_with("https://"))
            {
                t.cover = self.proxy.register_image(ProxyTicket {
                    url: t.cover.clone(),
                    headers: t.stream_headers.clone(),
                    ..Default::default()
                });
            }
        }
    }

    async fn resolve_idj1_music_once(
        &self,
        plugin: &InstalledPlugin,
        song_id: &str,
        title: &str,
        artist: &str,
        quality: &str,
        extra_hash: &str,
    ) -> Option<MusicResolveResult> {
        if !plugin.manifest.capabilities.iter().any(|c| c == "play") {
            return None;
        }
        let (_, script, dir) = self.load_plugin_bundle(&plugin.id).ok()?;
        let raw = invoke_idj1(
            plugin.clone(),
            script,
            dir,
            "play".into(),
            json!({
                "id": song_id,
                "title": title,
                "artist": artist,
                "quality": quality,
                "extraHash": extra_hash
            }),
            self.log_sink(),
        )
        .await
        .ok()?;

        let mut cands: Vec<(String, HashMap<String, String>, String, String)> = Vec::new();
        let top_u = str_field(raw.get("url"));
        if !top_u.is_empty() {
            cands.push((
                top_u,
                extract_headers_map(raw.get("headers")),
                str_field(raw.get("quality")),
                str_field(raw.get("entitlement")).to_ascii_lowercase(),
            ));
        }
        if let Some(arr) = raw.get("streams").and_then(|v| v.as_array()) {
            for st in arr.iter().take(6) {
                let u = str_field(st.get("url"));
                if !u.is_empty() {
                    cands.push((
                        u,
                        extract_headers_map(st.get("headers")),
                        str_field(st.get("quality").or_else(|| st.get("name"))),
                        str_field(st.get("entitlement")).to_ascii_lowercase(),
                    ));
                }
            }
        }
        for (url, headers, q, ent) in cands {
            if !is_safe_playback_url(&url, true) {
                self.push_log(&plugin.id, "WARN", &format!("丢弃非公网/非法音乐流地址：{}", url));
                continue;
            }
            let proxied_url = if headers.is_empty() {
                Some(url.clone())
            } else {
                Some(self.proxy.register_stream(ProxyTicket {
                    url: url.clone(),
                    headers: headers.clone(),
                    format: "audio".into(),
                    ..Default::default()
                }))
            };
            let entitlement = if ent == "preview" { "preview" } else { "full" }.to_string();
            let q_label = if q.is_empty() {
                format!("{} · {}", quality, plugin.manifest.name)
            } else {
                format!("{} · {}", q, plugin.manifest.name)
            };
            let resolved_cover = opt_str_field(
                raw.get("cover")
                    .or_else(|| raw.get("artwork"))
                    .or_else(|| raw.get("picUrl"))
                    .or_else(|| raw.get("pic")),
            )
            .map(|c| self.proxy_image_if_needed(plugin, &c, None, None));
            let resolved_album = opt_str_field(raw.get("album").or_else(|| raw.get("albumName")));
            return Some(MusicResolveResult {
                url,
                proxied_url,
                headers,
                quality: q_label,
                entitlement,
                actual_source: plugin.manifest.name.clone(),
                cover: resolved_cover,
                album: resolved_album,
            });
        }
        None
    }

    async fn resolve_music(
        &self,
        plugin_id: &str,
        track: Value,
        quality: String,
    ) -> Result<Value, (String, String)> {
        let song_id = str_field(track.get("id"));
        let title = str_field(track.get("title"));
        let artist = str_field(track.get("artist"));
        let extra_hash = str_field(track.get("extraHash"));
        let lx_platform = str_field(track.get("lxPlatform")).to_ascii_lowercase();

        // Fast-path: track already includes a direct streamUrl
        let direct_url = str_field(track.get("streamUrl"));
        if direct_url.starts_with("http://") || direct_url.starts_with("https://") {
            let hdrs = extract_headers_map(track.get("streamHeaders"));
            let proxied = if hdrs.is_empty() {
                Some(direct_url.clone())
            } else {
                Some(self.proxy.register_stream(ProxyTicket {
                    url: direct_url.clone(),
                    headers: hdrs.clone(),
                    format: "audio".into(),
                    ..Default::default()
                }))
            };
            return Ok(json!(MusicResolveResult {
                url: direct_url,
                proxied_url: proxied,
                headers: hdrs,
                quality: opt_str_field(track.get("qualityLabel")).unwrap_or(quality),
                entitlement: opt_str_field(track.get("entitlement")).unwrap_or_else(|| "full".into()),
                actual_source: str_field(track.get("platform")),
                cover: opt_str_field(track.get("cover")),
                album: opt_str_field(track.get("album")),
            }));
        }

        let mut best_preview: Option<MusicResolveResult> = None;

        // 1) Try native idj1 `type: "music"` plugin first
        let idj_pl = self
            .store
            .read()
            .state
            .plugins
            .iter()
            .find(|p| p.id == plugin_id && p.manifest.kind == PluginType::Music)
            .cloned();
        if let Some(pl) = idj_pl {
            if let Some(res) = self
                .resolve_idj1_music_once(&pl, &song_id, &title, &artist, &quality, &extra_hash)
                .await
            {
                if res.entitlement == "full" {
                    return Ok(json!(res));
                }
                best_preview = Some(res);
            }
        }

        // 2) Try legacy `music_plugins` (NAS / MusicFree) if matched by plugin_id
        let legacy_pl = self
            .store
            .read()
            .state
            .music_plugins
            .iter()
            .find(|m| m.id == plugin_id)
            .cloned();
        if let Some(src) = legacy_pl {
            if src.protocol == "nas" {
                let ncfg = src
                    .nas_config
                    .as_ref()
                    .ok_or(("E_CONFIG".into(), "缺少 NAS 配置".into()))?;
                let mut res = nas_resolve_stream(ncfg, &song_id)
                    .await
                    .map_err(|e| ("E_INTERNAL".into(), e))?;
                if !res.headers.is_empty() {
                    res.proxied_url = Some(self.proxy.register_stream(ProxyTicket {
                        url: res.url.clone(),
                        headers: res.headers.clone(),
                        format: "audio".into(),
                        ..Default::default()
                    }));
                }
                return Ok(json!(res));
            } else if src.protocol == "musicfree" {
                let raw_track = track.get("raw").cloned().unwrap_or(track.clone());
                if let Ok(res) = invoke_musicfree(
                    src.clone(),
                    "mediaSource".into(),
                    json!({ "track": raw_track, "quality": quality }),
                )
                .await
                {
                    let url = str_field(res.get("url"));
                    if !url.is_empty() {
                        let headers = extract_headers_map(res.get("headers"));
                        let proxied_url = if headers.is_empty() {
                            Some(url.clone())
                        } else {
                            Some(self.proxy.register_stream(ProxyTicket {
                                url: url.clone(),
                                headers: headers.clone(),
                                format: "audio".into(),
                                ..Default::default()
                            }))
                        };
                        return Ok(json!(MusicResolveResult {
                            url,
                            proxied_url,
                            headers,
                            quality: format!("{} · {}", quality, src.name),
                            entitlement: "full".into(),
                            actual_source: src.name,
                            cover: opt_str_field(res.get("artwork").or_else(|| res.get("cover"))),
                            album: opt_str_field(res.get("album")),
                        }));
                    }
                }
            }
        }

        // 3) Try installed enabled LX custom JS scripts (pairs seamlessly with `com.iduanju.music.catalog`)
        let lx_scripts: Vec<MusicPluginConfig> = self
            .store
            .read()
            .state
            .music_plugins
            .iter()
            .filter(|m| m.enabled && m.protocol == "lx")
            .cloned()
            .collect();
        if !lx_scripts.is_empty() {
            let platform_code = if !lx_platform.is_empty() {
                lx_platform.clone()
            } else if plugin_id.contains("netease") {
                "wy".to_string()
            } else if plugin_id.contains("qq") {
                "tx".to_string()
            } else if plugin_id.contains("kugou") {
                "kg".to_string()
            } else {
                "wy".to_string()
            };
            let lx_quality = match quality.as_str() {
                "lossless" | "flac" => "flac",
                "high" => "320k",
                _ => "128k",
            };
            let song_info = json!({
                "songmid": song_id,
                "id": song_id,
                "hash": if extra_hash.is_empty() { &song_id } else { &extra_hash },
                "name": title,
                "singer": artist
            });
            for lx in lx_scripts {
                if let Ok(u) = invoke_lx_source(
                    lx.script.clone(),
                    platform_code.clone(),
                    song_info.clone(),
                    lx_quality.to_string(),
                )
                .await
                {
                    return Ok(json!(MusicResolveResult {
                        url: u.clone(),
                        proxied_url: Some(u),
                        headers: HashMap::new(),
                        quality: format!("{} · {}", lx_quality, lx.name),
                        entitlement: "full".into(),
                        actual_source: lx.name,
                        cover: None,
                        album: None,
                    }));
                }
            }
        }

        // 4) Cross-source automatic fallback: prioritize LOGGED-IN music plugins first, then qishui -> netease -> qq -> kugou
        if !title.is_empty() {
            let logged_in_ids: HashSet<String> = self
                .store
                .read()
                .state
                .account_profiles
                .keys()
                .cloned()
                .collect();
            let mut others = self.enabled_idj1_music_plugins("play", None);
            others.retain(|p| p.id != plugin_id && !p.id.contains("catalog"));
            others.sort_by_key(|p| {
                let auth_tier = if logged_in_ids.contains(&p.id) { 0 } else { 1 };
                let plat_tier = if p.id.contains("qishui") {
                    0
                } else if p.id.contains("netease") {
                    1
                } else if p.id.contains("qq") {
                    2
                } else {
                    3
                };
                (auth_tier, plat_tier)
            });
            let kw = if artist.is_empty() || artist == "未知歌手" {
                title.clone()
            } else {
                format!("{} {}", title, artist)
            };
            for alt in others {
                if !alt.manifest.capabilities.iter().any(|c| c == "search") {
                    continue;
                }
                let Ok((_, script, dir)) = self.load_plugin_bundle(&alt.id) else {
                    continue;
                };
                let Ok(sraw) = invoke_idj1(
                    alt.clone(),
                    script,
                    dir,
                    "search".into(),
                    json!({ "keyword": kw, "page": 1, "limit": 5 }),
                    self.log_sink(),
                )
                .await
                else {
                    continue;
                };
                let cand_tracks = self.parse_idj1_tracks(sraw.get("items").or(Some(&sraw)), &alt, 5);
                let title_l = title.to_ascii_lowercase();
                let picked = cand_tracks
                    .iter()
                    .find(|t| t.title.to_ascii_lowercase().contains(&title_l))
                    .or_else(|| cand_tracks.first());
                if let Some(pt) = picked {
                    if let Some(res) = self
                        .resolve_idj1_music_once(
                            &alt,
                            &pt.id,
                            &pt.title,
                            &pt.artist,
                            &quality,
                            pt.extra_hash.as_deref().unwrap_or(""),
                        )
                        .await
                    {
                        if res.entitlement == "full" {
                            self.push_log(
                                "music",
                                "OK",
                                &format!("自动跨源换源成功：{} -> {}", title, alt.manifest.name),
                            );
                            return Ok(json!(res));
                        }
                        if best_preview.is_none() {
                            best_preview = Some(res);
                        }
                    }
                }
            }
        }

        if let Some(prev) = best_preview {
            return Ok(json!(prev));
        }
        Err((
            "E_NOT_FOUND".into(),
            "当前音源未能解析出可播放音频（可尝试在「音源」登录对应平台或导入洛雪音源）".into(),
        ))
    }

    async fn fetch_music_lyrics(
        &self,
        plugin_id: &str,
        song_id: &str,
        title: &str,
        artist: &str,
        extra_hash: &str,
    ) -> Result<Value, (String, String)> {
        // 1) Try track's native idj1 music plugin
        if !plugin_id.is_empty() && !song_id.is_empty() {
            if let Ok((pl, script, dir)) = self.load_plugin_bundle(plugin_id) {
                if pl.manifest.kind == PluginType::Music
                    && pl.manifest.capabilities.iter().any(|c| c == "lyrics")
                {
                    if let Ok(raw) = invoke_idj1(
                        pl.clone(),
                        script,
                        dir,
                        "lyrics".into(),
                        json!({
                            "id": song_id,
                            "title": title,
                            "artist": artist,
                            "extraHash": extra_hash
                        }),
                        self.log_sink(),
                    )
                    .await
                    {
                        if let Some(lrc_res) = parse_lyrics_value(&raw, &pl.manifest.name) {
                            return Ok(json!(lrc_res));
                        }
                    }
                }
            }
        }
        // 2) Fallback to LRCLIB
        fetch_lrclib_lyrics(title, artist)
            .await
            .map(|l| json!(l))
            .map_err(|e| ("E_NOT_FOUND".into(), e))
    }

    pub(crate) fn load_plugin_bundle(
        &self,
        pid: &str,
    ) -> Result<(InstalledPlugin, String, PathBuf), (String, String)> {
        let s = self.store.read();
        let pl = s
            .state
            .plugins
            .iter()
            .find(|x| x.id == pid)
            .cloned()
            .ok_or(("E_NOT_FOUND".into(), format!("插件 {} 不存在", pid)))?;
        let script = s.read_plugin_entry(&pl).map_err(|e| ("E_IO".into(), e))?;
        let dir = s.plugin_dir(&pl.id);
        Ok((pl, script, dir))
    }
}

fn str_field(val: Option<&Value>) -> String {
    match val {
        Some(Value::String(s)) => s.trim().to_string(),
        Some(Value::Number(n)) => n.to_string(),
        _ => String::new(),
    }
}

fn opt_str_field(val: Option<&Value>) -> Option<String> {
    let s = str_field(val);
    if s.is_empty() {
        None
    } else {
        Some(s)
    }
}

fn str_vec(val: Option<&Value>) -> Vec<String> {
    val.and_then(|v| v.as_array())
        .map(|a| {
            a.iter()
                .filter_map(|x| x.as_str().map(|s| s.trim().to_string()))
                .filter(|s| !s.is_empty())
                .collect()
        })
        .unwrap_or_default()
}

fn extract_headers_map(val: Option<&Value>) -> HashMap<String, String> {
    let mut headers = HashMap::new();
    if let Some(obj) = val.and_then(|v| v.as_object()) {
        for (k, v) in obj {
            if let Some(vs) = v.as_str() {
                headers.insert(k.clone(), vs.to_string());
            }
        }
    }
    headers
}

fn infer_actor_gender(intro: &str) -> String {
    if intro.contains("女演员") || intro.contains("女星") || intro.contains("女主角") || intro.contains("她") {
        "female".to_string()
    } else if intro.contains("男演员") || intro.contains("男星") || intro.contains("男主角") || intro.contains("他") {
        "male".to_string()
    } else {
        "all".to_string()
    }
}

fn parse_lyrics_value(raw: &Value, source: &str) -> Option<LyricsResult> {
    if let Some(s) = raw.as_str() {
        if !s.trim().is_empty() {
            return Some(LyricsResult {
                lrc: s.to_string(),
                trans: None,
                roma: None,
                source: source.to_string(),
            });
        }
    }
    if let Some(o) = raw.as_object() {
        let lrc = o
            .get("lrc")
            .or_else(|| o.get("lyric"))
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .trim()
            .to_string();
        if !lrc.is_empty() {
            let trans = o
                .get("tlyric")
                .or_else(|| o.get("tlrc"))
                .or_else(|| o.get("trans"))
                .and_then(|v| v.as_str())
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty());
            let roma = o
                .get("romalrc")
                .and_then(|v| v.as_str())
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty());
            return Some(LyricsResult {
                lrc,
                trans,
                roma,
                source: source.to_string(),
            });
        }
    }
    None
}

fn parse_danmaku_value(val: Option<&Value>) -> Vec<DanmakuItem> {
    let mut items = Vec::new();
    let Some(v) = val else { return items };
    let arr = v
        .get("items")
        .and_then(|x| x.as_array())
        .or_else(|| v.as_array());
    if let Some(list) = arr {
        for x in list.iter().take(12_000) {
            let text = x
                .get("text")
                .and_then(|t| t.as_str())
                .unwrap_or("")
                .trim()
                .to_string();
            if text.is_empty() {
                continue;
            }
            let time = x
                .get("time")
                .and_then(|t| t.as_f64())
                .or_else(|| {
                    x.get("progress")
                        .and_then(|p| p.as_f64())
                        .map(|ms| ms / 1000.0)
                })
                .unwrap_or(0.0);
            let color = match x.get("color") {
                Some(Value::String(s)) if !s.is_empty() => s.clone(),
                Some(Value::Number(n)) => {
                    format!("#{:06X}", n.as_u64().unwrap_or(0xFFFFFF) & 0xFFFFFF)
                }
                _ => "#FFFFFF".to_string(),
            };
            let mode = match x.get("mode") {
                Some(Value::String(s)) => s.clone(),
                Some(Value::Number(n)) => match n.as_i64() {
                    Some(5) => "top".into(),
                    Some(4) => "bottom".into(),
                    _ => "scroll".into(),
                },
                _ => "scroll".into(),
            };
            let likes = x.get("likes").and_then(|l| l.as_i64()).unwrap_or(0);
            items.push(DanmakuItem {
                time,
                text,
                color,
                mode,
                likes,
            });
        }
    }
    items.sort_by(|a, b| {
        a.time
            .partial_cmp(&b.time)
            .unwrap_or(std::cmp::Ordering::Equal)
    });
    items
}

fn parse_danmaku_xml(xml: &str) -> Vec<DanmakuItem> {
    let mut items = Vec::new();
    let Ok(re) = Regex::new(r#"<d\s+p="([^"]+)">([^<]+)</d>"#) else {
        return items;
    };
    for cap in re.captures_iter(xml).take(12_000) {
        let p = &cap[1];
        let text = cap[2]
            .replace("&amp;", "&")
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&quot;", "\"")
            .trim()
            .to_string();
        if text.is_empty() {
            continue;
        }
        let parts: Vec<&str> = p.split(',').collect();
        let time = parts
            .first()
            .and_then(|s| s.parse::<f64>().ok())
            .unwrap_or(0.0);
        let mode_num = parts
            .get(1)
            .and_then(|s| s.parse::<i64>().ok())
            .unwrap_or(1);
        let mode = match mode_num {
            5 => "top",
            4 => "bottom",
            _ => "scroll",
        }
        .to_string();
        let color_num = parts
            .get(3)
            .and_then(|s| s.parse::<u64>().ok())
            .unwrap_or(0xFFFFFF);
        items.push(DanmakuItem {
            time,
            text,
            color: format!("#{:06X}", color_num & 0xFFFFFF),
            mode,
            likes: 0,
        });
    }
    items.sort_by(|a, b| {
        a.time
            .partial_cmp(&b.time)
            .unwrap_or(std::cmp::Ordering::Equal)
    });
    items
}
