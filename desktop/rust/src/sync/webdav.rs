//! WebDAV 读写：GET 记下强 ETag，PUT 带 `If-Match` / `If-None-Match: *`，412 交给上层整轮重来。

use crate::models::WebDavConfig;
use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
use reqwest::{header, Client, StatusCode};
use std::time::Duration;

const REQUEST_TIMEOUT: Duration = Duration::from_secs(25);
const WEAK_ETAG_PREFIX: &str = "W/";

pub struct RemoteFile {
    pub bytes: Vec<u8>,
    /// 强 ETag；服务器没给或只给弱 ETag 时为 `None`。
    pub etag: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum WritePrecondition {
    /// 云端文件未被改动才写入。
    IfMatch(String),
    /// 云端还没有文件才写入。
    IfAbsent,
    /// 服务器不提供强 ETag，只能直接覆盖。
    Unconditional,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PutOutcome {
    Stored,
    /// HTTP 412：云端在本轮同步期间被别的设备改过。
    Conflict,
}

pub struct WebDavRemote {
    client: Client,
    target: String,
    authorization: String,
}

/// 根据 GET 结果决定 PUT 的前置条件。
pub fn precondition_for(remote: Option<&RemoteFile>) -> WritePrecondition {
    match remote {
        None => WritePrecondition::IfAbsent,
        Some(RemoteFile { etag: Some(tag), .. }) => WritePrecondition::IfMatch(tag.clone()),
        Some(_) => WritePrecondition::Unconditional,
    }
}

fn strong_etag(headers: &header::HeaderMap) -> Option<String> {
    let raw = headers.get(header::ETAG)?.to_str().ok()?.trim();
    (!raw.is_empty() && !raw.starts_with(WEAK_ETAG_PREFIX)).then(|| raw.to_string())
}

impl WebDavRemote {
    pub fn new(cfg: &WebDavConfig) -> Result<Self, String> {
        let client = Client::builder()
            .timeout(REQUEST_TIMEOUT)
            .build()
            .map_err(|e| format!("创建 WebDAV 客户端失败：{}", e))?;
        Ok(Self {
            client,
            target: format!("{}/{}", cfg.url.trim_end_matches('/'), cfg.remote_path.trim_start_matches('/')),
            authorization: format!("Basic {}", B64.encode(format!("{}:{}", cfg.username, cfg.password))),
        })
    }

    /// 拉取云端文件；404 返回 `None`。
    pub async fn fetch(&self) -> Result<Option<RemoteFile>, String> {
        let resp = self
            .client
            .get(&self.target)
            .header(header::AUTHORIZATION, &self.authorization)
            .send()
            .await
            .map_err(|e| format!("WebDAV 拉取失败：{}", e))?;
        if resp.status() == StatusCode::NOT_FOUND {
            return Ok(None);
        }
        if !resp.status().is_success() {
            return Err(format!("WebDAV 拉取返回 HTTP {}", resp.status()));
        }
        let etag = strong_etag(resp.headers());
        let bytes = resp.bytes().await.map_err(|e| format!("WebDAV 读取响应失败：{}", e))?;
        Ok(Some(RemoteFile { bytes: bytes.to_vec(), etag }))
    }

    /// 上传；前置条件不满足时返回 `Conflict`。
    pub async fn store(&self, payload: Vec<u8>, precondition: &WritePrecondition) -> Result<PutOutcome, String> {
        let mut req = self
            .client
            .put(&self.target)
            .header(header::AUTHORIZATION, &self.authorization)
            .header(header::CONTENT_TYPE, "application/octet-stream");
        req = match precondition {
            WritePrecondition::IfMatch(tag) => req.header(header::IF_MATCH, tag),
            WritePrecondition::IfAbsent => req.header(header::IF_NONE_MATCH, "*"),
            WritePrecondition::Unconditional => req,
        };
        let resp = req.body(payload).send().await.map_err(|e| format!("WebDAV 上传失败：{}", e))?;
        if resp.status() == StatusCode::PRECONDITION_FAILED {
            return Ok(PutOutcome::Conflict);
        }
        if !resp.status().is_success() {
            return Err(format!("WebDAV 上传返回 HTTP {}", resp.status()));
        }
        Ok(PutOutcome::Stored)
    }
}
