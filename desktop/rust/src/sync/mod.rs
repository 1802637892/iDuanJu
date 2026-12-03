//! WebDAV 配置三方合并（规格见 `shared/sync/README.md`）。
//!
//! - `doc` / `merge`：与平台无关的文档模型和合并引擎，三端共用 `three-way-cases.json`；
//! - `view` / `fragment` / `apply`：桌面适配层，只处理 `portable` 段；
//! - `base` / `webdav` / `flow`：基线文件、带 ETag 的读写和同步流程；
//! - `music`：音乐收藏与音源的便携格式。

pub mod apply;
mod apply_plugins;
pub mod base;
pub mod doc;
pub mod flow;
pub mod fragment;
pub mod merge;
pub mod music;
pub mod view;
pub mod webdav;

#[cfg(test)]
mod desktop_tests;
#[cfg(test)]
mod export_tests;
#[cfg(test)]
mod flow_tests;
#[cfg(test)]
mod test_support;
