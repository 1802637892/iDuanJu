//! 音乐收藏与音源的便携格式。
//!
//! 收藏导出成 iOS `MusicTrackItem` / Android `toPortableTrackJson` 的字段集；
//! 导入兼容便携格式和旧版桌面直接序列化的 `MusicTrack`。

use crate::models::MusicTrack;
use serde_json::{json, Map, Value};
use std::collections::HashSet;

const MS_PER_SECOND: f64 = 1000.0;
/// iOS `MusicSourceKind` 的取值；其他平台名一律归为 `plugin`。
const PORTABLE_SOURCE_KINDS: [&str; 9] =
    ["netease", "qq", "kugou", "qishui", "navidrome", "emby", "fnos", "plugin", "itunes"];
const FALLBACK_SOURCE: &str = "plugin";
const DEFAULT_ENTITLEMENT: &str = "full";
const DEFAULT_PLATFORM: &str = "music";
const ID_SEPARATOR: char = ':';
/// iOS `MusicTrackItem` 必填的字符串字段（另有数值字段 `durationSec`）。
pub const PORTABLE_REQUIRED_TEXT: [&str; 7] = ["id", "source", "sourceTrackId", "title", "artist", "album", "coverURL"];

/// 跨端统一的曲目 id：手机端 id 自带 `来源:`，桌面原生曲目补上插件 id。
pub fn portable_track_id(t: &MusicTrack) -> String {
    if t.id.contains(ID_SEPARATOR) {
        t.id.clone()
    } else {
        format!("{}{}{}", t.plugin_id, ID_SEPARATOR, t.id)
    }
}

fn portable_source(platform: &str) -> String {
    let lower = platform.trim().to_ascii_lowercase();
    if PORTABLE_SOURCE_KINDS.contains(&lower.as_str()) {
        lower
    } else {
        FALLBACK_SOURCE.to_string()
    }
}

/// 桌面曲目 → 便携格式，包含 iOS 必填的 `id`、`source`、`sourceTrackId`、`title`、`artist`、`album`、`coverURL`、`durationSec`。
pub fn track_to_portable(t: &MusicTrack) -> Value {
    let source_track_id = t.id.rsplit(ID_SEPARATOR).next().unwrap_or(&t.id);
    let mut item = json!({
        "id": portable_track_id(t),
        "source": portable_source(&t.platform),
        "sourceTrackId": source_track_id,
        "title": t.title,
        "artist": t.artist,
        "album": t.album,
        "coverURL": t.cover,
        "durationSec": t.duration_ms as f64 / MS_PER_SECOND,
        "qualityLabel": t.quality_label,
        "entitlement": t.entitlement
    });
    if let Some(obj) = item.as_object_mut() {
        let optional = [
            ("artistId", t.artist_id.as_deref()),
            ("albumId", t.album_id.as_deref()),
            ("extraHash", t.extra_hash.as_deref()),
            ("pluginId", Some(t.plugin_id.as_str()).filter(|p| !p.is_empty() && *p != t.platform)),
        ];
        for (key, value) in optional {
            if let Some(v) = value {
                obj.insert(key.into(), json!(v));
            }
        }
    }
    item
}

fn text(item: &Value, keys: &[&str]) -> Option<String> {
    keys.iter().find_map(|k| item.get(*k).and_then(Value::as_str)).map(str::to_string)
}

/// 桌面原生曲目导出时 id 是 `pluginId:sourceTrackId`，导入时还原成原始 id；手机端曲目保留便携 id。
fn local_track_id(item: &Value, plugin_id: &str) -> Option<String> {
    let portable_id = text(item, &["id"]).filter(|s| !s.is_empty());
    let source_track_id = text(item, &["sourceTrackId", "sourceId"]).filter(|s| !s.is_empty());
    match (portable_id, source_track_id) {
        (Some(pid), Some(sid)) if pid == format!("{plugin_id}{ID_SEPARATOR}{sid}") => Some(sid),
        (Some(pid), _) => Some(pid),
        (None, sid) => sid,
    }
}

/// 便携格式 → 桌面曲目。
fn track_from_portable_item(item: &Value) -> Option<MusicTrack> {
    let title = text(item, &["title"]).filter(|s| !s.is_empty())?;
    let platform = text(item, &["source", "platform"]).unwrap_or_else(|| DEFAULT_PLATFORM.into());
    let plugin_id = text(item, &["pluginId"]).unwrap_or_else(|| platform.clone());
    let id = local_track_id(item, &plugin_id)?;
    let duration_ms = item.get("durationMs").and_then(Value::as_i64).or_else(|| {
        let sec = item.get("durationSec").and_then(Value::as_f64)?;
        Some((sec * MS_PER_SECOND) as i64)
    });
    Some(MusicTrack {
        id,
        plugin_id,
        platform,
        title,
        artist: text(item, &["artist"]).unwrap_or_default(),
        album: text(item, &["album"]).unwrap_or_default(),
        cover: text(item, &["coverURL", "cover"]).unwrap_or_default(),
        duration_ms: duration_ms.unwrap_or(0),
        quality_label: text(item, &["qualityLabel"]).unwrap_or_default(),
        entitlement: text(item, &["entitlement"]).unwrap_or_else(|| DEFAULT_ENTITLEMENT.into()),
        extra_hash: text(item, &["extraHash"]),
        artist_id: text(item, &["artistId"]),
        album_id: text(item, &["albumId"]),
        ..Default::default()
    })
}

/// 解析一条云端收藏：先按旧版桌面格式，再按便携格式。
pub fn track_from_portable(item: &Value) -> Option<MusicTrack> {
    serde_json::from_value::<MusicTrack>(item.clone()).ok().or_else(|| track_from_portable_item(item))
}

/// iOS `MusicTrackItem` 的必填字段是否齐全；缺一个整份归档都解不开。
fn is_portable_track(item: &Value) -> bool {
    let has_text = |k: &str| item.get(k).is_some_and(Value::is_string);
    PORTABLE_REQUIRED_TEXT.iter().all(|k| has_text(k)) && item.get("durationSec").is_some_and(Value::is_number)
}

/// 便携格式的云端条目原样保留（不丢手机端字段），旧版桌面格式转成便携格式，再追加桌面独有的曲目。
pub fn export_favorites(remote: Option<&Vec<Value>>, local: &[MusicTrack]) -> Vec<Value> {
    let remote = remote.map(Vec::as_slice).unwrap_or_default();
    let mut out: Vec<Value> = remote
        .iter()
        .filter_map(|v| {
            if is_portable_track(v) {
                Some(v.clone())
            } else {
                track_from_portable(v).map(|t| track_to_portable(&t))
            }
        })
        .collect();
    let remote_ids: HashSet<String> = out
        .iter()
        .filter_map(|v| v.get("id").and_then(Value::as_str).map(str::to_string))
        .collect();
    out.extend(
        local
            .iter()
            .filter(|t| !remote_ids.contains(&portable_track_id(t)))
            .map(track_to_portable),
    );
    out
}

/// 按 id 把桌面条目覆盖到云端同 id 条目上，保留桌面不认识的字段（如 LX 的 `sources`、`homepage`）；
/// 云端独有的条目原样保留。
pub fn overlay_by_id(remote: Option<&Vec<Value>>, local: Vec<Value>, id_key: &str) -> Vec<Value> {
    let remote = remote.map(Vec::as_slice).unwrap_or_default();
    let id_of = |v: &Value| v.get(id_key).and_then(Value::as_str).map(str::to_string);
    let local_ids: HashSet<String> = local.iter().filter_map(id_of).collect();
    let mut out: Vec<Value> = local
        .into_iter()
        .map(|item| {
            let id = id_of(&item);
            let found = remote.iter().find(|r| id.is_some() && id_of(r) == id);
            let mut merged: Map<String, Value> = found.and_then(Value::as_object).cloned().unwrap_or_default();
            merged.extend(item.as_object().cloned().unwrap_or_default());
            Value::Object(merged)
        })
        .collect();
    out.extend(remote.iter().filter(|r| id_of(r).is_none_or(|id| !local_ids.contains(&id))).cloned());
    out
}
