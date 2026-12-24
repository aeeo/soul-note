//! 本地 notes.json：文件锁 + 临时文件 + 原子替换。
//!
//! GUI、CLI 与测试共用这一份存储；macOS Swift 侧实现同一份文件格式。

use crate::model::{
    counts_of, filtered_notes, full_view, now_ms, validate_body, validate_title, view_of, Note,
    NoteColor, NoteError, NoteFilter, NotePlacement, NoteWindow, Store, StoreView, STORE_VERSION,
};
use fs2::FileExt;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

pub struct NoteStore {
    dir: PathBuf,
}

impl NoteStore {
    pub fn open() -> Result<Self, NoteError> {
        let dir = default_data_dir()?;
        Self::from_dir(dir)
    }

    pub fn from_dir(dir: impl Into<PathBuf>) -> Result<Self, NoteError> {
        let dir = dir.into();
        fs::create_dir_all(&dir).map_err(|error| {
            NoteError::io(format!("创建数据目录 {} 失败：{error}", dir.display()))
        })?;
        Ok(Self { dir })
    }

    pub fn data_dir(&self) -> &Path {
        &self.dir
    }

    pub fn store_path(&self) -> PathBuf {
        self.dir.join("notes.json")
    }

    fn lock_path(&self) -> PathBuf {
        self.dir.join("notes.lock")
    }

    pub fn load(&self) -> Result<Store, NoteError> {
        let path = self.store_path();
        if !path.exists() {
            return Ok(Store::default());
        }
        let data = fs::read(&path)
            .map_err(|error| NoteError::io(format!("读取 {} 失败：{error}", path.display())))?;
        let raw = String::from_utf8(data).map_err(|_| {
            NoteError::corrupt(format!("{} 不是合法 UTF-8；未覆盖", path.display()))
        })?;
        if raw.trim().is_empty() {
            return Err(NoteError::corrupt(format!(
                "{} 为空；未覆盖原文件",
                path.display()
            )));
        }
        let store: Store = serde_json::from_str(&raw).map_err(|error| {
            NoteError::corrupt(format!(
                "{} 不是合法状态文件（{error}）；未覆盖",
                path.display()
            ))
        })?;
        if store.version != STORE_VERSION {
            return Err(NoteError::unsupported(format!(
                "状态文件版本 {} 不受支持（需要 {STORE_VERSION}）；未覆盖",
                store.version
            )));
        }
        Ok(store)
    }

    fn write_store(&self, store: &Store) -> Result<(), NoteError> {
        let text = serde_json::to_string_pretty(store)
            .map_err(|error| NoteError::io(format!("序列化状态失败：{error}")))?;
        let path = self.store_path();
        let tmp = self.dir.join("notes.json.tmp");
        {
            let mut file = OpenOptions::new()
                .create(true)
                .write(true)
                .truncate(true)
                .open(&tmp)
                .map_err(|error| NoteError::io(format!("写入 {} 失败：{error}", tmp.display())))?;
            file.write_all(text.as_bytes())
                .and_then(|_| file.write_all(b"\n"))
                .map_err(|error| NoteError::io(format!("写入 {} 失败：{error}", tmp.display())))?;
            file.sync_all()
                .map_err(|error| NoteError::io(format!("同步 {} 失败：{error}", tmp.display())))?;
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&tmp, fs::Permissions::from_mode(0o600));
        }
        fs::rename(&tmp, &path)
            .map_err(|error| NoteError::io(format!("替换 {} 失败：{error}", path.display())))?;
        Ok(())
    }

    fn with_lock<T>(
        &self,
        bump_revision: bool,
        body: impl FnOnce(&mut Store) -> Result<T, NoteError>,
    ) -> Result<(T, Store), NoteError> {
        let lock_path = self.lock_path();
        let lock = OpenOptions::new()
            .create(true)
            .read(true)
            .write(true)
            .open(&lock_path)
            .map_err(|error| {
                NoteError::io(format!("打开锁文件 {} 失败：{error}", lock_path.display()))
            })?;
        lock.lock_exclusive()
            .map_err(|error| NoteError::io(format!("加锁失败：{error}")))?;

        let mut store = self.load()?;
        let value = body(&mut store)?;
        if bump_revision {
            store.revision = store.revision.saturating_add(1);
        }
        self.write_store(&store)?;
        // lock 在函数返回时释放。
        Ok((value, store))
    }

    pub fn snapshot(&self) -> Result<StoreView, NoteError> {
        Ok(full_view(&self.load()?))
    }

    pub fn list(&self, filter: NoteFilter, query: Option<&str>) -> Result<StoreView, NoteError> {
        let store = self.load()?;
        Ok(view_of(&store, filter, query))
    }

    pub fn get(&self, id: u64) -> Result<Note, NoteError> {
        let store = self.load()?;
        find_note(&store, id).cloned()
    }

    pub fn create(
        &self,
        title: &str,
        body: &str,
        color: NoteColor,
        placement: NotePlacement,
    ) -> Result<(Note, StoreView), NoteError> {
        validate_title(title)?;
        validate_body(body)?;
        let time = now_ms();
        let (note, store) = self.with_lock(true, |store| {
            let next_from_notes = store.notes.iter().map(|note| note.id).max().unwrap_or(0);
            let id = store
                .next_id
                .max(next_from_notes)
                .checked_add(1)
                .ok_or_else(|| NoteError::conflict("便签编号已用尽"))?;
            store.next_id = id;
            let note = Note {
                id,
                title: title.to_string(),
                body: body.to_string(),
                color,
                placement,
                archived: false,
                deleted: false,
                created_at: time,
                updated_at: time,
                window: None,
            };
            store.notes.push(note.clone());
            Ok(note)
        })?;
        Ok((note, full_view(&store)))
    }

    pub fn update_text(
        &self,
        id: u64,
        title: Option<&str>,
        body: Option<&str>,
    ) -> Result<(Note, StoreView), NoteError> {
        if title.is_none() && body.is_none() {
            return Err(NoteError::bad_request("至少提供 title 或 body"));
        }
        if let Some(title) = title {
            validate_title(title)?;
        }
        if let Some(body) = body {
            validate_body(body)?;
        }
        let time = now_ms();
        let (note, store) = self.with_lock(true, |store| {
            let note = find_note_mut(store, id)?;
            require_active(note)?;
            if let Some(title) = title {
                note.title = title.to_string();
            }
            if let Some(body) = body {
                note.body = body.to_string();
            }
            note.updated_at = time;
            Ok(note.clone())
        })?;
        Ok((note, full_view(&store)))
    }

    pub fn set_color(&self, id: u64, color: NoteColor) -> Result<(Note, StoreView), NoteError> {
        let (note, store) = self.with_lock(true, |store| {
            let note = find_note_mut(store, id)?;
            require_active(note)?;
            note.color = color;
            Ok(note.clone())
        })?;
        Ok((note, full_view(&store)))
    }

    pub fn set_placement(
        &self,
        id: u64,
        placement: NotePlacement,
    ) -> Result<(Note, StoreView), NoteError> {
        let (note, store) = self.with_lock(true, |store| {
            let note = find_note_mut(store, id)?;
            require_active(note)?;
            note.placement = placement;
            Ok(note.clone())
        })?;
        Ok((note, full_view(&store)))
    }

    /// CLI `update` 的事务式更新：一次持锁、一次 revision，字段要么全部生效要么全不生效。
    pub fn update(
        &self,
        id: u64,
        title: Option<&str>,
        body: Option<&str>,
        color: Option<NoteColor>,
        placement: Option<NotePlacement>,
    ) -> Result<(Note, StoreView), NoteError> {
        if title.is_none() && body.is_none() && color.is_none() && placement.is_none() {
            return Err(NoteError::bad_request(
                "至少提供 title、body、color 或 placement 之一",
            ));
        }
        if let Some(title) = title {
            validate_title(title)?;
        }
        if let Some(body) = body {
            validate_body(body)?;
        }
        let time = now_ms();
        let touches_text = title.is_some() || body.is_some();
        let (note, store) = self.with_lock(true, |store| {
            let note = find_note_mut(store, id)?;
            require_active(note)?;
            if let Some(title) = title {
                note.title = title.to_string();
            }
            if let Some(body) = body {
                note.body = body.to_string();
            }
            if let Some(color) = color {
                note.color = color;
            }
            if let Some(placement) = placement {
                note.placement = placement;
            }
            if touches_text {
                note.updated_at = time;
            }
            Ok(note.clone())
        })?;
        Ok((note, full_view(&store)))
    }

    pub fn set_archived(&self, id: u64, archived: bool) -> Result<(Note, StoreView), NoteError> {
        let (note, store) = self.with_lock(true, |store| {
            let note = find_note_mut(store, id)?;
            if note.deleted {
                return Err(NoteError::conflict("回收站里的便签不能直接归档或取回"));
            }
            if archived {
                note.archived = true;
                note.placement = NotePlacement::Hidden;
            } else {
                if !note.archived {
                    return Err(NoteError::conflict("这张便签没有被归档"));
                }
                note.archived = false;
                note.placement = NotePlacement::Hidden;
            }
            Ok(note.clone())
        })?;
        Ok((note, full_view(&store)))
    }

    pub fn trash(&self, id: u64) -> Result<(Note, StoreView), NoteError> {
        let (note, store) = self.with_lock(true, |store| {
            let note = find_note_mut(store, id)?;
            note.deleted = true;
            note.archived = false;
            note.placement = NotePlacement::Hidden;
            Ok(note.clone())
        })?;
        Ok((note, full_view(&store)))
    }

    pub fn restore(&self, id: u64) -> Result<(Note, StoreView), NoteError> {
        let (note, store) = self.with_lock(true, |store| {
            let note = find_note_mut(store, id)?;
            if !note.deleted {
                return Err(NoteError::conflict("这张便签不在回收站"));
            }
            note.deleted = false;
            note.archived = false;
            note.placement = NotePlacement::Hidden;
            Ok(note.clone())
        })?;
        Ok((note, full_view(&store)))
    }

    pub fn delete(&self, id: u64) -> Result<StoreView, NoteError> {
        let store = self
            .with_lock(true, |store| {
                let note = find_note(store, id)?.clone();
                if !note.deleted {
                    return Err(NoteError::conflict("永久删除前请先把便签移到回收站"));
                }
                store.notes.retain(|note| note.id != id);
                Ok(())
            })?
            .1;
        Ok(full_view(&store))
    }

    /// 几何信息是窗口副作用，不增加 revision；前端不需要因为拖动窗口而重载正文。
    pub fn set_window(&self, id: u64, window: NoteWindow) -> Result<Note, NoteError> {
        window.validate()?;
        let (note, _) = self.with_lock(false, |store| {
            let note = find_note_mut(store, id)?;
            note.window = Some(window);
            Ok(note.clone())
        })?;
        Ok(note)
    }

    pub fn counts(&self) -> Result<crate::model::Counts, NoteError> {
        Ok(counts_of(&self.load()?.notes))
    }
}

fn find_note(store: &Store, id: u64) -> Result<&Note, NoteError> {
    store
        .notes
        .iter()
        .find(|note| note.id == id)
        .ok_or_else(|| NoteError::not_found(format!("找不到便签 {id}")))
}

fn find_note_mut(store: &mut Store, id: u64) -> Result<&mut Note, NoteError> {
    store
        .notes
        .iter_mut()
        .find(|note| note.id == id)
        .ok_or_else(|| NoteError::not_found(format!("找不到便签 {id}")))
}

fn require_active(note: &Note) -> Result<(), NoteError> {
    if note.deleted {
        return Err(NoteError::conflict("回收站里的便签不能编辑"));
    }
    if note.archived {
        return Err(NoteError::conflict("已归档的便签请先取回"));
    }
    Ok(())
}

/// 数据目录：SOUL_NOTE_DATA_DIR 优先；Windows 用 %APPDATA%\SoulNote，
/// macOS 用 ~/Library/Application Support/SoulNote。CLI、GUI 与 MCP 都走这一处。
pub fn default_data_dir() -> Result<PathBuf, NoteError> {
    if let Ok(value) = std::env::var("SOUL_NOTE_DATA_DIR") {
        if !value.trim().is_empty() {
            return Ok(PathBuf::from(value));
        }
    }
    #[cfg(windows)]
    {
        let appdata = std::env::var("APPDATA")
            .map_err(|_| NoteError::io("找不到 APPDATA；设置 SOUL_NOTE_DATA_DIR 后重试"))?;
        return Ok(PathBuf::from(appdata).join("SoulNote"));
    }
    #[cfg(target_os = "macos")]
    {
        let home = std::env::var("HOME")
            .map_err(|_| NoteError::io("找不到 HOME；设置 SOUL_NOTE_DATA_DIR 后重试"))?;
        return Ok(PathBuf::from(home)
            .join("Library")
            .join("Application Support")
            .join("SoulNote"));
    }
    #[cfg(not(any(windows, target_os = "macos")))]
    {
        let home = std::env::var("HOME")
            .map_err(|_| NoteError::io("找不到 HOME；设置 SOUL_NOTE_DATA_DIR 后重试"))?;
        Ok(PathBuf::from(home)
            .join(".local")
            .join("share")
            .join("SoulNote"))
    }
}

/// CLI / 测试用：让输出里出现统一的筛选名。
pub fn filter_label(filter: NoteFilter) -> &'static str {
    filter.as_str()
}

/// 过滤后再排序的便签副本，供 CLI 与 GUI 共用。
pub fn notes_for(store: &Store, filter: NoteFilter, query: Option<&str>) -> Vec<Note> {
    filtered_notes(store, filter, query)
}
