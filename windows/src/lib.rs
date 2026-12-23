//! SoulNote 的 Windows 实现核心。
//!
//! 数据存储、查询与变更只写一份：Tauri GUI、CLI、测试都调用这里。
//! macOS 由独立的 Swift 实现处理；两端共享 `notes.json` 数据结构和 CLI JSON 约定。

pub mod cli;
pub mod model;
pub mod store;

#[cfg(all(windows, feature = "gui"))]
pub mod app;

pub const APP_ID: &str = "space.soul.note";
pub const SHAPE: &str = "tauri";
pub const VERSION: &str = env!("SOUL_NOTE_VERSION");
