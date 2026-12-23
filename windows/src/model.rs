//! 便签数据结构、共享校验与查询语义。
//!
//! 字段名和枚举值要与 macOS Swift 侧保持一致；`notes.json` 与 CLI JSON 都是契约。

use serde::{Deserialize, Serialize};
use std::fmt;
use std::time::{SystemTime, UNIX_EPOCH};

pub const STORE_VERSION: u32 = 1;
pub const MAX_TITLE_SCALARS: usize = 200;
pub const MAX_BODY_SCALARS: usize = 100_000;

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum NoteColor {
    Amber,
    Sage,
    Sky,
    Rose,
    Lilac,
}

impl NoteColor {
    pub const ALL: [NoteColor; 5] = [
        NoteColor::Amber,
        NoteColor::Sage,
        NoteColor::Sky,
        NoteColor::Rose,
        NoteColor::Lilac,
    ];

    pub fn parse(value: &str) -> Result<Self, NoteError> {
        match value {
            "amber" => Ok(Self::Amber),
            "sage" => Ok(Self::Sage),
            "sky" => Ok(Self::Sky),
            "rose" => Ok(Self::Rose),
            "lilac" => Ok(Self::Lilac),
            _ => Err(NoteError::invalid(format!("未知便签颜色：{value}"))),
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Amber => "amber",
            Self::Sage => "sage",
            Self::Sky => "sky",
            Self::Rose => "rose",
            Self::Lilac => "lilac",
        }
    }
}

impl Default for NoteColor {
    fn default() -> Self {
        Self::Amber
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum NotePlacement {
    Desktop,
    Float,
    Hidden,
}

impl NotePlacement {
    pub fn parse(value: &str) -> Result<Self, NoteError> {
        match value {
            "desktop" => Ok(Self::Desktop),
            "float" => Ok(Self::Float),
            "hidden" => Ok(Self::Hidden),
            _ => Err(NoteError::invalid(format!("未知显示位置：{value}"))),
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Desktop => "desktop",
            Self::Float => "float",
            Self::Hidden => "hidden",
        }
    }
}

impl Default for NotePlacement {
    fn default() -> Self {
        Self::Desktop
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct NoteWindow {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl NoteWindow {
    pub fn validate(&self) -> Result<(), NoteError> {
        let values = [self.x, self.y, self.width, self.height];
        if values.iter().any(|value| !value.is_finite()) {
            return Err(NoteError::invalid("窗口位置必须是有限数值"));
        }
        if self.width < 1.0 || self.height < 1.0 {
            return Err(NoteError::invalid("窗口宽高必须大于 0"));
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Note {
    pub id: u64,
    pub title: String,
    pub body: String,
    pub color: NoteColor,
    pub placement: NotePlacement,
    pub archived: bool,
    pub deleted: bool,
    pub created_at: u64,
    pub updated_at: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub window: Option<NoteWindow>,
}

impl Note {
    pub fn is_active(&self) -> bool {
        !self.archived && !self.deleted
    }

    pub fn is_visible(&self) -> bool {
        self.is_active() && self.placement != NotePlacement::Hidden
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Store {
    pub version: u32,
    #[serde(default)]
    pub next_id: u64,
    #[serde(default)]
    pub revision: u64,
    #[serde(default)]
    pub notes: Vec<Note>,
}

impl Default for Store {
    fn default() -> Self {
        Self {
            version: STORE_VERSION,
            next_id: 0,
            revision: 0,
            notes: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Counts {
    pub all: usize,
    pub desktop: usize,
    pub archived: usize,
    pub trash: usize,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StoreView {
    pub revision: u64,
    pub counts: Counts,
    pub notes: Vec<Note>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NoteFilter {
    All,
    Desktop,
    Archived,
    Trash,
}

impl NoteFilter {
    pub fn parse(value: &str) -> Result<Self, NoteError> {
        match value {
            "all" => Ok(Self::All),
            "desktop" => Ok(Self::Desktop),
            "archived" => Ok(Self::Archived),
            "trash" => Ok(Self::Trash),
            _ => Err(NoteError::invalid(format!("未知筛选：{value}"))),
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::All => "all",
            Self::Desktop => "desktop",
            Self::Archived => "archived",
            Self::Trash => "trash",
        }
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct NoteError {
    pub code: &'static str,
    pub message: String,
}

impl NoteError {
    pub fn new(code: &'static str, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }

    pub fn bad_request(message: impl Into<String>) -> Self {
        Self::new("bad-request", message)
    }

    pub fn invalid(message: impl Into<String>) -> Self {
        Self::new("invalid", message)
    }

    pub fn not_found(message: impl Into<String>) -> Self {
        Self::new("not-found", message)
    }

    pub fn conflict(message: impl Into<String>) -> Self {
        Self::new("conflict", message)
    }

    pub fn io(message: impl Into<String>) -> Self {
        Self::new("io", message)
    }

    pub fn corrupt(message: impl Into<String>) -> Self {
        Self::new("corrupt", message)
    }

    pub fn unsupported(message: impl Into<String>) -> Self {
        Self::new("unsupported", message)
    }
}

impl fmt::Display for NoteError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(formatter, "{}: {}", self.code, self.message)
    }
}

impl std::error::Error for NoteError {}

pub fn validate_title(title: &str) -> Result<(), NoteError> {
    if title.chars().count() > MAX_TITLE_SCALARS {
        return Err(NoteError::invalid(format!(
            "标题最多 {MAX_TITLE_SCALARS} 个字符"
        )));
    }
    Ok(())
}

pub fn validate_body(body: &str) -> Result<(), NoteError> {
    if body.chars().count() > MAX_BODY_SCALARS {
        return Err(NoteError::invalid(format!(
            "正文最多 {MAX_BODY_SCALARS} 个字符"
        )));
    }
    Ok(())
}

pub fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| u64::try_from(duration.as_millis()).unwrap_or(u64::MAX))
        .unwrap_or(0)
}

pub fn counts_of(notes: &[Note]) -> Counts {
    Counts {
        all: notes.iter().filter(|note| note.is_active()).count(),
        desktop: notes.iter().filter(|note| note.is_visible()).count(),
        archived: notes
            .iter()
            .filter(|note| note.archived && !note.deleted)
            .count(),
        trash: notes.iter().filter(|note| note.deleted).count(),
    }
}

pub fn matches_filter(note: &Note, filter: NoteFilter) -> bool {
    match filter {
        NoteFilter::All => note.is_active(),
        NoteFilter::Desktop => note.is_visible(),
        NoteFilter::Archived => note.archived && !note.deleted,
        NoteFilter::Trash => note.deleted,
    }
}

/// 标题与正文都参与搜索；空格分隔的每个词都要命中，大小写不敏感。
pub fn matches_query(note: &Note, query: Option<&str>) -> bool {
    let Some(query) = query.map(str::trim).filter(|value| !value.is_empty()) else {
        return true;
    };
    let haystack = format!("{}\n{}", note.title, note.body).to_lowercase();
    query
        .split_whitespace()
        .all(|term| haystack.contains(&term.to_lowercase()))
}

pub fn filtered_notes(store: &Store, filter: NoteFilter, query: Option<&str>) -> Vec<Note> {
    let mut notes: Vec<Note> = store
        .notes
        .iter()
        .filter(|note| matches_filter(note, filter) && matches_query(note, query))
        .cloned()
        .collect();
    notes.sort_by(|left, right| {
        right
            .updated_at
            .cmp(&left.updated_at)
            .then_with(|| right.id.cmp(&left.id))
    });
    notes
}

pub fn sorted_notes(store: &Store) -> Vec<Note> {
    let mut notes = store.notes.clone();
    notes.sort_by(|left, right| {
        right
            .updated_at
            .cmp(&left.updated_at)
            .then_with(|| right.id.cmp(&left.id))
    });
    notes
}

pub fn full_view(store: &Store) -> StoreView {
    StoreView {
        revision: store.revision,
        counts: counts_of(&store.notes),
        notes: sorted_notes(store),
    }
}

pub fn view_of(store: &Store, filter: NoteFilter, query: Option<&str>) -> StoreView {
    StoreView {
        revision: store.revision,
        counts: counts_of(&store.notes),
        notes: filtered_notes(store, filter, query),
    }
}
