use crate::models::APP_VERSION;
use crate::security::is_blocked_private_host;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::cmp::Ordering;
use std::net::IpAddr;
use url::Url;

pub const GITHUB_REPO: &str = "my-name-is-alan/iDuanJu";
pub const GITHUB_RELEASES_API: &str =
    "https://api.github.com/repos/my-name-is-alan/iDuanJu/releases?per_page=30";
pub const AUTO_CHECK_INTERVAL_MS: i64 = 6 * 60 * 60 * 1000;

const GITHUB_HOSTS: &[&str] = &[
    "github.com",
    "api.github.com",
    "objects.githubusercontent.com",
    "release-assets.githubusercontent.com",
    "raw.githubusercontent.com",
];

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct DesktopRelease {
    pub tag: String,
    pub version: String,
    pub name: String,
    pub notes: String,
    pub asset_url: String,
    pub download_url: String,
    pub asset_name: String,
    pub asset_size: u64,
    pub sha256: Option<String>,
    pub html_url: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateCheckOutcome {
    pub current_version: String,
    pub has_update: bool,
    pub skipped: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub release: Option<DesktopRelease>,
}

/// Validates and normalizes a user-supplied GitHub mirror prefix (`https://gh-proxy.com/#` -> `https://gh-proxy.com/`).
/// Blank input returns `Ok("")` (direct GitHub). Rejects non-HTTPS, non-443, IP literals, private hosts, and credentials.
pub fn normalize_mirror_prefix(raw: &str) -> Result<String, String> {
    let cleaned = raw.trim().trim_end_matches('#').trim();
    if cleaned.is_empty() {
        return Ok(String::new());
    }
    let u = Url::parse(cleaned).map_err(|_| "更新加速镜像地址格式无效（需以 https:// 开头）".to_string())?;
    if u.scheme() != "https"
        || u.port().is_some_and(|p| p != 443)
        || !u.username().is_empty()
        || u.password().is_some()
        || u.query().is_some()
        || u.fragment().is_some()
    {
        return Err("更新加速镜像仅支持无凭证的公网 https:// 域名（443 端口）".to_string());
    }
    let Some(host) = u.host_str() else {
        return Err("更新加速镜像地址缺少有效域名".to_string());
    };
    let clean_host = host.trim_matches(|c| c == '[' || c == ']');
    if clean_host.is_empty() || is_blocked_private_host(clean_host) || clean_host.parse::<IpAddr>().is_ok() {
        return Err("更新加速镜像仅支持无凭证的公网 https:// 域名（443 端口）".to_string());
    }
    let mut base = u.to_string();
    if !base.ends_with('/') {
        base.push('/');
    }
    Ok(base)
}

/// Rewrites official GitHub HTTPS URLs through a validated mirror prefix; non-GitHub URLs stay untouched.
pub fn apply_mirror(target_url: &str, mirror_prefix: &str) -> String {
    let prefix = mirror_prefix.trim();
    if prefix.is_empty() {
        return target_url.to_string();
    }
    let Ok(u) = Url::parse(target_url) else {
        return target_url.to_string();
    };
    let host_ok = u.scheme() == "https"
        && u.host_str()
            .map(|h| GITHUB_HOSTS.contains(&h.to_ascii_lowercase().as_str()))
            .unwrap_or(false);
    if !host_ok {
        return target_url.to_string();
    }
    if prefix.ends_with('/') {
        format!("{}{}", prefix, target_url)
    } else {
        format!("{}/{}", prefix, target_url)
    }
}

/// Parses leading numeric version segments: `"v1.0.19-release"` / `"1.0.19"` -> `Some([1, 0, 19])`.
pub fn parse_version(raw: &str) -> Option<Vec<u64>> {
    let trimmed = raw.trim();
    let rest = trimmed
        .strip_prefix('v')
        .or_else(|| trimmed.strip_prefix('V'))
        .unwrap_or(trimmed);
    let prefix: String = rest
        .chars()
        .take_while(|c| c.is_ascii_digit() || *c == '.')
        .collect();
    let clean = prefix.trim_end_matches('.');
    if clean.is_empty() || !clean.as_bytes()[0].is_ascii_digit() {
        return None;
    }
    let mut parts = Vec::new();
    for seg in clean.split('.') {
        if seg.is_empty() {
            return None;
        }
        parts.push(seg.parse::<u64>().ok()?);
    }
    Some(parts)
}

pub fn compare_versions(a: &[u64], b: &[u64]) -> Ordering {
    let len = a.len().max(b.len());
    for i in 0..len {
        let av = a.get(i).copied().unwrap_or(0);
        let bv = b.get(i).copied().unwrap_or(0);
        match av.cmp(&bv) {
            Ordering::Equal => continue,
            ord => return ord,
        }
    }
    Ordering::Equal
}

pub fn should_auto_check(
    auto_check_enabled: bool,
    last_check_ms: i64,
    now_ms: i64,
    interval_ms: i64,
) -> bool {
    auto_check_enabled && (now_ms.saturating_sub(last_check_ms) >= interval_ms)
}

pub fn plain_notes(md: &str) -> String {
    let base = md.split("### 校验").next().unwrap_or(md);
    let lines: Vec<String> = base
        .lines()
        .filter(|l| !l.trim().starts_with("```"))
        .map(|l| {
            let s = l.trim_start_matches('#');
            let s = if l.starts_with('#') { s.trim_start() } else { s };
            let s = s.strip_prefix("> ").or_else(|| s.strip_prefix('>')).unwrap_or(s);
            s.replace("**", "")
        })
        .collect();
    let mut out = lines.join("\n");
    while out.contains("\n\n\n") {
        out = out.replace("\n\n\n", "\n\n");
    }
    out.trim().to_string()
}

fn select_platform_asset<'a>(assets: &'a [Value], target_os: &str) -> Option<&'a Value> {
    let os = target_os.trim().to_ascii_lowercase();
    match os.as_str() {
        "macos" => assets.iter().find(|a| {
            a.get("name")
                .and_then(|v| v.as_str())
                .is_some_and(|n| n.to_ascii_lowercase().ends_with(".dmg"))
        }),
        "windows" => assets
            .iter()
            .find(|a| {
                a.get("name").and_then(|v| v.as_str()).is_some_and(|n| {
                    let low = n.to_ascii_lowercase();
                    low.ends_with(".zip") && low.contains("win")
                })
            })
            .or_else(|| {
                assets.iter().find(|a| {
                    a.get("name")
                        .and_then(|v| v.as_str())
                        .is_some_and(|n| n.to_ascii_lowercase().ends_with(".zip"))
                })
            }),
        _ => assets.iter().find(|a| {
            a.get("name").and_then(|v| v.as_str()).is_some_and(|n| {
                let low = n.to_ascii_lowercase();
                low.ends_with(".appimage") || low.ends_with(".tar.gz")
            })
        }),
    }
}

/// Picks the newest non-draft, non-`-android` GitHub release carrying an installer for `target_os`.
pub fn newest_desktop_release(
    json_str: &str,
    target_os: &str,
    mirror_prefix: &str,
) -> Result<Option<DesktopRelease>, String> {
    let arr: Vec<Value> = serde_json::from_str(json_str).map_err(|e| format!("解析发布列表失败：{}", e))?;
    let mut best: Option<(Vec<u64>, DesktopRelease)> = None;
    for r in &arr {
        if r.get("draft").and_then(|v| v.as_bool()).unwrap_or(false) {
            continue;
        }
        let tag = r.get("tag_name").and_then(|v| v.as_str()).unwrap_or("").trim();
        if tag.is_empty() || tag.to_ascii_lowercase().ends_with("-android") {
            continue;
        }
        let Some(ver) = parse_version(tag) else {
            continue;
        };
        let Some(assets) = r.get("assets").and_then(|v| v.as_array()) else {
            continue;
        };
        let Some(asset) = select_platform_asset(assets, target_os) else {
            continue;
        };
        let asset_url = asset
            .get("browser_download_url")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .trim()
            .to_string();
        if asset_url.is_empty() {
            continue;
        }
        let asset_name = asset
            .get("name")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        let asset_size = asset.get("size").and_then(|v| v.as_u64()).unwrap_or(0);
        let sha256 = asset
            .get("digest")
            .and_then(|v| v.as_str())
            .and_then(|d| d.strip_prefix("sha256:"))
            .map(|s| s.to_ascii_lowercase());
        let name = r
            .get("name")
            .and_then(|v| v.as_str())
            .map(|s| s.trim())
            .filter(|s| !s.is_empty())
            .unwrap_or(tag)
            .to_string();
        let notes = plain_notes(r.get("body").and_then(|v| v.as_str()).unwrap_or(""));
        let html_url = r
            .get("html_url")
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .map(|s| s.to_string())
            .unwrap_or_else(|| format!("https://github.com/{}/releases/tag/{}", GITHUB_REPO, tag));
        let version_str = ver.iter().map(|n| n.to_string()).collect::<Vec<_>>().join(".");
        let download_url = apply_mirror(&asset_url, mirror_prefix);
        let candidate = DesktopRelease {
            tag: tag.to_string(),
            version: version_str,
            name,
            notes,
            asset_url,
            download_url,
            asset_name,
            asset_size,
            sha256,
            html_url,
        };
        let is_newer = best
            .as_ref()
            .map(|(cur_ver, _)| compare_versions(&ver, cur_ver) == Ordering::Greater)
            .unwrap_or(true);
        if is_newer {
            best = Some((ver, candidate));
        }
    }
    Ok(best.map(|(_, r)| r))
}

/// Queries GitHub Releases (with optional validated mirror fallback) and compares against `current_version`.
pub async fn fetch_newer_release(
    current_version: &str,
    target_os: &str,
    mirror_prefix: &str,
) -> Result<Option<DesktopRelease>, String> {
    let cur_ver = parse_version(current_version).unwrap_or_default();
    let client = crate::net_proxy::apply_proxy_policy(
        reqwest::Client::builder()
            .connect_timeout(std::time::Duration::from_secs(10))
            .timeout(std::time::Duration::from_secs(20)),
    )
    .build()
    .map_err(|e| format!("初始化网络客户端失败：{}", e))?;

    let mut urls = Vec::new();
    let norm_mirror = normalize_mirror_prefix(mirror_prefix).unwrap_or_default();
    if !norm_mirror.is_empty() {
        urls.push(apply_mirror(GITHUB_RELEASES_API, &norm_mirror));
    }
    if !urls.iter().any(|u| u == GITHUB_RELEASES_API) {
        urls.push(GITHUB_RELEASES_API.to_string());
    }

    let mut last_err = String::new();
    for url in urls {
        let resp = match client
            .get(&url)
            .header(reqwest::header::ACCEPT, "application/vnd.github+json")
            .header(
                reqwest::header::USER_AGENT,
                format!("iDuanJu-Desktop/{}", APP_VERSION),
            )
            .send()
            .await
        {
            Ok(r) => r,
            Err(e) => {
                last_err = format!("连接更新服务器失败：{}", e);
                continue;
            }
        };
        let status = resp.status().as_u16();
        if status == 403 || status == 429 {
            last_err = "GitHub 请求过于频繁，请稍后再试".to_string();
            continue;
        }
        if !resp.status().is_success() {
            last_err = format!("更新服务器返回 HTTP {}", status);
            continue;
        }
        let body = match resp.text().await {
            Ok(t) => t,
            Err(e) => {
                last_err = format!("读取更新列表失败：{}", e);
                continue;
            }
        };
        let latest = newest_desktop_release(&body, target_os, &norm_mirror)?;
        if let Some(rel) = latest {
            if let Some(rel_ver) = parse_version(&rel.tag) {
                if compare_versions(&rel_ver, &cur_ver) == Ordering::Greater {
                    return Ok(Some(rel));
                }
            }
        }
        return Ok(None);
    }

    Err(if last_err.is_empty() {
        "无法连接更新服务器".to_string()
    } else {
        last_err
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_releases_json() -> String {
        r####"[
            {
                "tag_name": "v1.0.21-android",
                "name": "Android 1.0.21",
                "draft": false,
                "body": "android only",
                "html_url": "https://github.com/my-name-is-alan/iDuanJu/releases/tag/v1.0.21-android",
                "assets": [
                    {"name": "iDuanJu-1.0.21-android.apk", "size": 100, "browser_download_url": "https://github.com/my-name-is-alan/iDuanJu/releases/download/v1.0.21-android/a.apk"}
                ]
            },
            {
                "tag_name": "v1.0.22",
                "name": "Draft 1.0.22",
                "draft": true,
                "body": "draft",
                "html_url": "https://github.com/my-name-is-alan/iDuanJu/releases/tag/v1.0.22",
                "assets": [
                    {"name": "iDuanJu-1.0.22-macos-arm64.dmg", "size": 100, "browser_download_url": "https://github.com/my-name-is-alan/iDuanJu/releases/download/v1.0.22/a.dmg"}
                ]
            },
            {
                "tag_name": "v1.0.19-release",
                "name": "i短剧 1.0.19",
                "draft": false,
                "body": "### 新增\n- **全端更新检测**\n\n### 校验\n```\nsha256\n```",
                "html_url": "https://github.com/my-name-is-alan/iDuanJu/releases/tag/v1.0.19-release",
                "assets": [
                    {"name": "iDuanJu-1.0.19.ipa", "size": 2000, "browser_download_url": "https://github.com/my-name-is-alan/iDuanJu/releases/download/v1.0.19-release/a.ipa"},
                    {"name": "iDuanJu-1.0.19-macos-arm64.dmg", "size": 45000000, "digest": "sha256:AABB", "browser_download_url": "https://github.com/my-name-is-alan/iDuanJu/releases/download/v1.0.19-release/iDuanJu-1.0.19-macos-arm64.dmg"},
                    {"name": "iDuanJu-1.0.19-windows-x64.zip", "size": 52000000, "digest": "sha256:CCDD", "browser_download_url": "https://github.com/my-name-is-alan/iDuanJu/releases/download/v1.0.19-release/iDuanJu-1.0.19-windows-x64.zip"}
                ]
            },
            {
                "tag_name": "v1.0.18",
                "name": "i短剧 1.0.18",
                "draft": false,
                "body": "old",
                "html_url": "https://github.com/my-name-is-alan/iDuanJu/releases/tag/v1.0.18",
                "assets": [
                    {"name": "iDuanJu-1.0.18-macos-arm64.dmg", "size": 44000000, "browser_download_url": "https://github.com/my-name-is-alan/iDuanJu/releases/download/v1.0.18/old.dmg"}
                ]
            }
        ]"####.to_string()
    }

    #[test]
    fn test_parse_and_compare_versions() {
        assert_eq!(parse_version("v1.0.19-release"), Some(vec![1, 0, 19]));
        assert_eq!(parse_version("1.2.3"), Some(vec![1, 2, 3]));
        assert_eq!(parse_version("nightly"), None);
        assert_eq!(compare_versions(&[1, 0, 19], &[1, 0, 18]), Ordering::Greater);
        assert_eq!(compare_versions(&[1, 0], &[1, 0, 0]), Ordering::Equal);
        assert_eq!(compare_versions(&[1, 0, 9], &[1, 0, 10]), Ordering::Less);
    }

    #[test]
    fn test_newest_desktop_release_picks_macos_and_windows_assets() {
        let json = sample_releases_json();
        let mac = newest_desktop_release(&json, "macos", "https://gh-proxy.com/")
            .unwrap()
            .expect("mac release");
        assert_eq!(mac.tag, "v1.0.19-release");
        assert_eq!(mac.version, "1.0.19");
        assert_eq!(mac.asset_name, "iDuanJu-1.0.19-macos-arm64.dmg");
        assert_eq!(mac.sha256.as_deref(), Some("aabb"));
        assert!(mac
            .download_url
            .starts_with("https://gh-proxy.com/https://github.com/"));
        assert_eq!(mac.notes, "新增\n- 全端更新检测");

        let win = newest_desktop_release(&json, "windows", "")
            .unwrap()
            .expect("win release");
        assert_eq!(win.asset_name, "iDuanJu-1.0.19-windows-x64.zip");
        assert_eq!(win.download_url, win.asset_url);
        assert_eq!(win.sha256.as_deref(), Some("ccdd"));
    }

    #[test]
    fn test_mirror_validation_and_auto_check_gate() {
        assert_eq!(normalize_mirror_prefix("  ").unwrap(), "");
        assert_eq!(
            normalize_mirror_prefix("https://gh-proxy.com/#").unwrap(),
            "https://gh-proxy.com/"
        );
        assert!(normalize_mirror_prefix("http://gh-proxy.com/").is_err());
        assert!(normalize_mirror_prefix("https://127.0.0.1/").is_err());
        assert!(normalize_mirror_prefix("https://localhost/").is_err());
        assert!(normalize_mirror_prefix("https://user:pass@gh-proxy.com/").is_err());

        assert!(!should_auto_check(
            false,
            0,
            AUTO_CHECK_INTERVAL_MS * 2,
            AUTO_CHECK_INTERVAL_MS
        ));
        assert!(!should_auto_check(
            true,
            1000,
            1000 + AUTO_CHECK_INTERVAL_MS - 1,
            AUTO_CHECK_INTERVAL_MS
        ));
        assert!(should_auto_check(
            true,
            0,
            AUTO_CHECK_INTERVAL_MS,
            AUTO_CHECK_INTERVAL_MS
        ));
    }

    #[test]
    fn test_rpc_check_update_respects_auto_check_toggle_and_mirror() {
        let dir = std::env::temp_dir().join(format!("idj_upd_test_{}", uuid::Uuid::new_v4().simple()));
        let eng = crate::state::CoreEngine::init(dir.clone()).expect("init core");

        // Turn off autoCheckUpdate via settings.update
        let upd = eng.invoke("settings.update", serde_json::json!({ "autoCheckUpdate": false }));
        assert!(upd.ok);

        // Automatic check must skip immediately without hitting network
        let res = eng.invoke("app.check_update", serde_json::json!({ "manual": false }));
        assert!(res.ok);
        let data = res.data.unwrap();
        assert_eq!(data.get("skipped").and_then(|v| v.as_bool()), Some(true));
        assert_eq!(data.get("reason").and_then(|v| v.as_str()), Some("disabled"));
        assert_eq!(data.get("hasUpdate").and_then(|v| v.as_bool()), Some(false));

        // Mirror validation & persistence
        let bad = eng.invoke(
            "app.set_update_mirror",
            serde_json::json!({ "mirror": "http://bad.test/" }),
        );
        assert!(!bad.ok);
        let ok = eng.invoke(
            "app.set_update_mirror",
            serde_json::json!({ "mirror": "https://gh-proxy.com/#" }),
        );
        assert!(ok.ok);
        assert_eq!(
            ok.data.unwrap().get("mirror").and_then(|v| v.as_str()),
            Some("https://gh-proxy.com/")
        );

        let _ = std::fs::remove_dir_all(&dir);
    }
}
