//! 同步流程：用进程内的假 WebDAV 服务验证 ETag / If-Match、412 重来和基线读写。

use super::base::{load_base, sync_target, BASE_FILE_NAME};
use super::flow::{run_webdav_sync, SyncError, MAX_SYNC_ATTEMPTS};
use super::test_support::{cms, phone_archive, temp_store};
use crate::library::{decode_idjbackup, encode_idjbackup, LibraryStore};
use crate::models::WebDavConfig;
use axum::{body::Bytes, extract::State, http::HeaderMap, http::StatusCode, routing::get, Router};
use parking_lot::{Mutex, RwLock};
use serde_json::json;
use std::sync::Arc;

const REMOTE_PATH: &str = "iDuanJu/sync.idjbackup";

#[derive(Default)]
struct FakeDav {
    body: Option<Vec<u8>>,
    version: u64,
    /// 接下来几次 PUT 之前，模拟别的设备先写了一版。
    foreign_writes: usize,
    put_headers: Vec<HeaderMap>,
}

type Shared = Arc<Mutex<FakeDav>>;

fn etag(version: u64) -> String {
    format!("\"v{version}\"")
}

async fn handle_get(State(dav): State<Shared>) -> (StatusCode, HeaderMap, Vec<u8>) {
    let dav = dav.lock();
    let mut headers = HeaderMap::new();
    let Some(body) = dav.body.clone() else { return (StatusCode::NOT_FOUND, headers, Vec::new()) };
    headers.insert("etag", etag(dav.version).parse().unwrap());
    (StatusCode::OK, headers, body)
}

async fn handle_put(State(dav): State<Shared>, headers: HeaderMap, body: Bytes) -> StatusCode {
    let mut dav = dav.lock();
    dav.put_headers.push(headers.clone());
    if dav.foreign_writes > 0 {
        dav.foreign_writes -= 1;
        dav.version += 1;
    }
    let header = |name: &str| headers.get(name).and_then(|v| v.to_str().ok()).map(str::to_string);
    let current = dav.body.as_ref().map(|_| etag(dav.version));
    let match_failed = header("if-match").is_some_and(|tag| Some(tag) != current);
    let absent_failed = header("if-none-match").as_deref() == Some("*") && current.is_some();
    if match_failed || absent_failed {
        return StatusCode::PRECONDITION_FAILED;
    }
    dav.body = Some(body.to_vec());
    dav.version += 1;
    StatusCode::CREATED
}

async fn start_server(dav: Shared) -> String {
    let app = Router::new()
        .route(&format!("/{REMOTE_PATH}"), get(handle_get).put(handle_put))
        .with_state(dav);
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await });
    format!("http://{addr}")
}

fn config(url: &str) -> WebDavConfig {
    WebDavConfig {
        url: url.to_string(),
        username: "u".into(),
        password: "p".into(),
        remote_path: REMOTE_PATH.into(),
        last_sync_ms: None,
    }
}

/// 同步守卫是进程级的，测试之间串行执行。
static SERIAL: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

#[tokio::test(flavor = "multi_thread")]
async fn first_upload_uses_if_none_match_and_writes_base() {
    let _serial = SERIAL.lock().await;
    let t = temp_store("flow_first");
    let dav: Shared = Arc::default();
    let cfg = config(&start_server(dav.clone()).await);
    let store = RwLock::new(LibraryStore::open(t.store.data_dir.clone()).unwrap());
    store.write().state.maccms_sites = vec![cms("a", "A")];

    run_webdav_sync(&store, &cfg).await.unwrap();

    let dav = dav.lock();
    assert_eq!(dav.put_headers[0].get("if-none-match").unwrap(), "*");
    let uploaded = decode_idjbackup(dav.body.as_ref().unwrap()).unwrap();
    assert_eq!(uploaded["portable"]["cmsSites"][0]["key"], json!("a"));
    let base = load_base(&t.store.data_dir, &sync_target(&cfg)).expect("上传成功后写基线");
    assert!(base.collections["cmsSites"].contains_key("a"));
    assert!(load_base(&t.store.data_dir, "other|target|u").is_none(), "target 不一致视为没有基线");
}

#[tokio::test(flavor = "multi_thread")]
async fn conflict_retries_whole_round_with_if_match() {
    let _serial = SERIAL.lock().await;
    let t = temp_store("flow_retry");
    let dav: Shared = Arc::default();
    dav.lock().body = Some(encode_idjbackup(&phone_archive(json!({ "cmsSites": [] }))).unwrap());
    dav.lock().foreign_writes = 1;
    let cfg = config(&start_server(dav.clone()).await);
    let store = RwLock::new(LibraryStore::open(t.store.data_dir.clone()).unwrap());

    run_webdav_sync(&store, &cfg).await.unwrap();

    let dav = dav.lock();
    assert_eq!(dav.put_headers.len(), 2, "412 之后整轮重来一次");
    assert_eq!(dav.put_headers[0].get("if-match").unwrap(), &etag(0));
    assert_eq!(dav.put_headers[1].get("if-match").unwrap(), &etag(1));
    assert!(t.store.data_dir.join(BASE_FILE_NAME).exists());
}

#[tokio::test(flavor = "multi_thread")]
async fn gives_up_after_max_attempts() {
    let _serial = SERIAL.lock().await;
    let t = temp_store("flow_giveup");
    let dav: Shared = Arc::default();
    dav.lock().body = Some(encode_idjbackup(&phone_archive(json!({}))).unwrap());
    dav.lock().foreign_writes = usize::MAX;
    let cfg = config(&start_server(dav.clone()).await);
    let store = RwLock::new(LibraryStore::open(t.store.data_dir.clone()).unwrap());

    let err = run_webdav_sync(&store, &cfg).await.unwrap_err();
    assert!(matches!(err, SyncError::Conflict(n) if n == MAX_SYNC_ATTEMPTS));
    assert_eq!(dav.lock().put_headers.len(), MAX_SYNC_ATTEMPTS);
    assert!(!t.store.data_dir.join(BASE_FILE_NAME).exists(), "没上传成功就不写基线");
}
