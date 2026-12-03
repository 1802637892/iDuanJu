//! 「立即双向同步」流程（规格见 `shared/sync/README.md` 的「同步流程」）。
//!
//! GET（记 ETag）→ 本机 / 基线 / 云端三方合并 → 写回本机 → 导出并 PUT（带前置条件）
//! → 412 整轮重来 → 成功后写基线。

use super::base::{load_base, save_base, sync_target};
use super::doc::{hash_doc, SyncDoc};
use super::fragment::{desktop_fragment, local_view};
use super::merge::merge;
use super::view::project_portable;
use super::webdav::{precondition_for, PutOutcome, RemoteFile, WebDavRemote, WritePrecondition};
use crate::library::{decode_idjbackup, encode_idjbackup, LibraryStore};
use crate::models::WebDavConfig;
use once_cell::sync::Lazy;
use parking_lot::RwLock;
use serde_json::Value;

/// 遇到 412 时最多整轮尝试的次数。
pub const MAX_SYNC_ATTEMPTS: usize = 3;

/// 同一时间只允许一轮同步。
static SYNC_GUARD: Lazy<tokio::sync::Mutex<()>> = Lazy::new(|| tokio::sync::Mutex::new(()));

#[derive(Debug, thiserror::Error)]
pub enum SyncError {
    #[error("已有一次 WebDAV 同步正在进行，请稍后再试")]
    Busy,
    #[error("{0}")]
    Network(String),
    #[error("{0}")]
    Parse(String),
    #[error("{0}")]
    Internal(String),
    #[error("云端文件在同步期间被其他设备修改，已重试 {0} 次仍冲突，请稍后再试")]
    Conflict(usize),
}

impl SyncError {
    pub fn code(&self) -> &'static str {
        match self {
            SyncError::Busy => "E_BUSY",
            SyncError::Network(_) => "E_NETWORK",
            SyncError::Parse(_) => "E_PARSE",
            SyncError::Internal(_) => "E_INTERNAL",
            SyncError::Conflict(_) => "E_CONFLICT",
        }
    }
}

/// 一轮同步准备好的上传内容。
struct Round {
    payload: Vec<u8>,
    precondition: WritePrecondition,
    /// 上传成功后写入的哈希化基线。
    base: SyncDoc,
    pulled: Value,
}

/// 执行一次双向同步，返回从云端合并进来的条目统计。
pub async fn run_webdav_sync(store: &RwLock<LibraryStore>, cfg: &WebDavConfig) -> Result<Value, SyncError> {
    let _guard = SYNC_GUARD.try_lock().map_err(|_| SyncError::Busy)?;
    let remote_store = WebDavRemote::new(cfg).map_err(SyncError::Network)?;
    let target = sync_target(cfg);
    let data_dir = store.read().data_dir.clone();
    let base = load_base(&data_dir, &target);
    // 412 重来时沿用第一轮的本机文档，避免把上一轮拉下来的云端改动误当成本机改动
    let mut local_snapshot: Option<SyncDoc> = None;
    for _ in 0..MAX_SYNC_ATTEMPTS {
        let remote = remote_store.fetch().await.map_err(SyncError::Network)?;
        let round = prepare_round(&mut store.write(), remote.as_ref(), base.as_ref(), &mut local_snapshot)?;
        let outcome = remote_store.store(round.payload, &round.precondition).await.map_err(SyncError::Network)?;
        if outcome == PutOutcome::Stored {
            save_base(&data_dir, &target, &round.base).map_err(SyncError::Internal)?;
            return Ok(round.pulled);
        }
    }
    Err(SyncError::Conflict(MAX_SYNC_ATTEMPTS))
}

/// 在写锁内完成合并、写回和导出，保证与 `settings.update` 等调用互斥。
fn prepare_round(
    store: &mut LibraryStore,
    remote: Option<&RemoteFile>,
    base: Option<&SyncDoc>,
    local_snapshot: &mut Option<SyncDoc>,
) -> Result<Round, SyncError> {
    let local = local_snapshot.get_or_insert_with(|| local_view(store)).clone();
    let archive = remote.map(|f| decode_idjbackup(&f.bytes)).transpose().map_err(SyncError::Parse)?;
    let merged = merge_round(store, archive.as_ref(), base, &local).map_err(SyncError::Internal)?;
    let payload = encode_idjbackup(&merged.upload).map_err(SyncError::Internal)?;
    Ok(Round { payload, precondition: precondition_for(remote), base: merged.base, pulled: merged.pulled })
}

/// 一轮合并的产物。
pub(crate) struct MergedRound {
    /// 待上传的归档。
    pub upload: Value,
    /// 上传成功后写入的哈希化基线：上传内容的桌面视图 + 删除记录。
    pub base: SyncDoc,
    pub pulled: Value,
}

/// 三方合并并写回本机，再以云端归档为底导出。云端没有文件时按「仅上传」处理，只生成本机删除对应的删除记录。
pub(crate) fn merge_round(
    store: &mut LibraryStore,
    remote: Option<&Value>,
    base: Option<&SyncDoc>,
    local: &SyncDoc,
) -> Result<MergedRound, String> {
    let (merged, pulled) = match remote {
        Some(archive) => {
            let (pulled, merged) = store.restore_archive(archive, local, base)?;
            (merged, pulled)
        }
        None => (merge(local, base, local, chrono::Utc::now().timestamp_millis()), Value::Null),
    };
    let fragment = desktop_fragment(store);
    let upload = store.build_archive(remote, &fragment, &merged.tombstones);
    let mut uploaded_view = project_portable(&fragment);
    uploaded_view.tombstones = merged.tombstones;
    Ok(MergedRound { upload, base: hash_doc(&uploaded_view), pulled })
}
