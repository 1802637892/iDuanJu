//! 导出格式：音乐收藏便携格式、透传数据不过期、导出集合不丢条目、Cookie 字段。

use super::music::PORTABLE_REQUIRED_TEXT;
use super::test_support::{bundle_text, bundle_text_of_type, cms, edit_portable, phone_archive, sync_round, temp_store};
use crate::library::{decode_idjbackup, encode_idjbackup};
use crate::models::MusicTrack;
use crate::plugin_runtime::{save_plugin_cookies, StoredCookie};
use serde_json::{json, Value};

fn assert_ios_track(item: &Value) {
    for key in PORTABLE_REQUIRED_TEXT {
        assert!(item.get(key).is_some_and(Value::is_string), "iOS MusicTrackItem 缺少 {key}: {item}");
    }
    assert!(item["durationSec"].is_number(), "iOS MusicTrackItem 缺少 durationSec: {item}");
}

fn desktop_track(id: &str) -> MusicTrack {
    MusicTrack {
        id: id.into(),
        plugin_id: "mf_demo".into(),
        platform: "QQ音乐".into(),
        title: "晴天".into(),
        artist: "周杰伦".into(),
        duration_ms: 269_000,
        entitlement: "full".into(),
        ..Default::default()
    }
}

#[test]
fn music_favorites_export_in_ios_shape_and_round_trip() {
    let mut t = temp_store("music");
    t.store.state.music_favorites = vec![desktop_track("0039MnYb0qxYhV")];
    let legacy = serde_json::to_value(desktop_track("legacy01")).unwrap();
    let phone_item = json!({ "id": "kugou:abc", "source": "kugou", "sourceTrackId": "abc", "title": "夜曲",
        "artist": "周杰伦", "album": "十一月的萧邦", "coverURL": "", "durationSec": 226.0, "streamURL": "https://x" });
    let remote = phone_archive(json!({ "music": { "favorites": [legacy, phone_item] } }));
    let round = sync_round(&mut t.store, Some(&remote), None);

    let favs = round.upload["portable"]["music"]["favorites"].as_array().unwrap();
    favs.iter().for_each(assert_ios_track);
    assert_eq!(favs.len(), 3);
    assert!(favs.iter().any(|f| f["streamURL"] == "https://x"), "手机端字段原样保留");
    assert!(favs.iter().any(|f| f["id"] == "mf_demo:0039MnYb0qxYhV" && f["sourceTrackId"] == "0039MnYb0qxYhV"));

    let before = t.store.state.music_favorites.len();
    sync_round(&mut t.store, Some(&round.upload), Some(&round.base));
    assert_eq!(t.store.state.music_favorites.len(), before, "再导入自己的导出不能产生重复收藏");
    assert!(t.store.state.music_favorites.iter().any(|f| f.id == "0039MnYb0qxYhV" && f.plugin_id == "mf_demo"));
}

#[test]
fn native_sections_only_come_from_the_same_round() {
    let mut t = temp_store("carry");
    let mut old = phone_archive(json!({}));
    old["defaultsPlistBase64"] = json!("T0xE");
    old["androidPrefsBase64"] = json!("T0xE");
    t.store.import_idjbackup(&encode_idjbackup(&old).unwrap()).unwrap();

    let manual = decode_idjbackup(&t.store.export_idjbackup().unwrap()).unwrap();
    assert!(manual.get("defaultsPlistBase64").is_none(), "手动导出不能带旧的手机原生段");
    assert!(manual.get("androidPrefsBase64").is_none());
    for key in ["pluginFiles", "tvboxFiles", "novelFiles"] {
        assert!(manual[key].is_object(), "{key} 必须是对象，旧版 iOS 才能解码");
    }
    let state_json = std::fs::read_to_string(&t.store.state_path).unwrap();
    assert!(!state_json.contains("remoteCarryover"), "透传数据不再持久化");

    let mut fresh = phone_archive(json!({}));
    fresh["defaultsPlistBase64"] = json!("TkVX");
    let with_remote = sync_round(&mut t.store, Some(&fresh), None);
    assert_eq!(with_remote.upload["defaultsPlistBase64"], json!("TkVX"), "同一轮 GET 的原生段原样带上");
    assert!(with_remote.upload.get("androidPrefsBase64").is_none());
    let without_remote = sync_round(&mut t.store, None, None);
    assert!(without_remote.upload.get("defaultsPlistBase64").is_none(), "云端没有文件时省略原生段");
}

#[test]
fn exported_collections_keep_remote_entries_and_unknown_fields() {
    let mut t = temp_store("passthru");
    t.store.state.maccms_sites = vec![cms("mine", "本机")];
    let foreign = json!({ "id": "ebook.x", "enabled": true, "bundleText": bundle_text_of_type("ebook.x", "1", "ebook") });
    let remote = phone_archive(json!({
        "pluginBundles": [foreign, { "id": "p1", "bundleText": bundle_text("p1", "1"), "futureField": 7 }],
        "cmsSites": [{ "key": "c1", "name": "C1", "api": "https://c1/api", "categories": [1, 2] }],
        "tgChannels": [{ "username": "chan" }],
        "homePrefs": { "homeFolders": [{ "id": "empty", "name": "空", "sourceKeys": [] }] },
        "music": { "lxSources": [{ "id": "lx1", "name": "LX", "script": "s", "enabled": true, "addedAtMs": 1,
            "sources": { "kw": {} }, "homepage": "https://lx", "description": "d" }] }
    }));
    let first = sync_round(&mut t.store, Some(&remote), None);
    let p = &first.upload["portable"];
    let ids = |key: &str, id: &str| -> Vec<String> {
        p[key].as_array().unwrap().iter().map(|v| v[id].as_str().unwrap_or("").to_string()).collect()
    };
    assert_eq!(ids("pluginBundles", "id"), vec!["p1", "ebook.x"], "桌面不支持的插件也要原样带上");
    assert_eq!(p["pluginBundles"][0]["futureField"], json!(7));
    assert_eq!(ids("cmsSites", "key"), vec!["mine", "c1"]);
    assert_eq!(p["cmsSites"][1]["categories"], json!([1, 2]), "未知字段原样保留");
    assert_eq!(p["tgChannels"], json!([{ "username": "chan" }]));
    assert_eq!(p["homePrefs"]["homeFolders"][0]["id"], json!("empty"));
    let lx = &p["music"]["lxSources"][0];
    assert_eq!((lx["homepage"].as_str(), lx["sources"].is_object()), (Some("https://lx"), true));

    let second = sync_round(&mut t.store, Some(&first.upload), Some(&first.base));
    assert!(second.upload["portable"].get("configTombstones").is_none(), "透传条目不能被当成本机删除");
    assert_eq!(second.upload["portable"]["pluginBundles"].as_array().unwrap().len(), 2);
}

#[test]
fn plugin_cookies_carry_expires_ms() {
    let mut t = temp_store("cookie");
    let remote = phone_archive(json!({ "pluginBundles": [{ "id": "p1", "bundleText": bundle_text("p1", "1") }] }));
    let first = sync_round(&mut t.store, Some(&remote), None);
    let cookie = StoredCookie {
        name: "sid".into(),
        value: "v".into(),
        domain: "example.com".into(),
        path: "/".into(),
        secure: true,
        expires_ms: Some(4_102_444_800_000),
    };
    save_plugin_cookies(&t.store.plugin_dir("p1"), &[cookie], true);
    let round = sync_round(&mut t.store, Some(&first.upload), Some(&first.base));
    let ck = &round.upload["portable"]["pluginBundles"][0]["cookies"][0];
    assert_eq!(ck["expiresMs"], json!(4_102_444_800_000_i64), "iOS PortableCookie 只读 expiresMs");
    assert!(ck["expiresEpoch"].is_number());
    let phone = edit_portable(&round.upload, |p| {
        p["pluginBundles"][0]["cookies"] = json!([]);
    });
    let third = sync_round(&mut t.store, Some(&phone), Some(&round.base));
    assert!(third.upload["portable"].get("configTombstones").is_none(), "Cookie 不参与三方比较");
}
