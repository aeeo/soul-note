//! Windows GUI：Tauri 2 管理器窗口 + 多张桌面便签窗口。
//!
//! - 管理器是普通窗口；关闭只是隐藏，退出用托盘菜单。
//! - 便签是独立无边框窗口：`desktop` 沉在桌面层、`float` 悬浮、`hidden` 不创建窗口。
//! - 一个后台同步线程按 notes.json 的真实状态新建/显示/隐藏窗口，并保存窗口几何。
//! - 同步线程也负责发现 CLI/MCP 的外部写入，发 notes-changed 事件给所有页面。

use crate::model::{
    full_view, view_of, Note, NoteColor, NoteError, NoteFilter, NotePlacement, NoteWindow,
    StoreView,
};
use crate::store::NoteStore;
use serde::Serialize;
use serde_json::json;
use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{mpsc, Mutex};
use std::thread;
use std::time::{Duration, Instant};
use tauri::menu::{Menu, MenuItem, PredefinedMenuItem};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{
    AppHandle, Emitter, Manager, State, WebviewUrl, WebviewWindow, WebviewWindowBuilder, Window,
    WindowEvent,
};

const MANAGER_LABEL: &str = "manager";
const NOTE_PREFIX: &str = "note-";
const TRAY_ID: &str = "soul-note-tray";
const DEFAULT_NOTE_WIDTH: f64 = 300.0;
const DEFAULT_NOTE_HEIGHT: f64 = 280.0;
const MIN_NOTE_WIDTH: f64 = 260.0;
const MIN_NOTE_HEIGHT: f64 = 200.0;
/// 页面保存草稿的最长等待时间；超时不会卡住关闭或退出。
const FLUSH_TIMEOUT: Duration = Duration::from_millis(3000);

pub struct AppState {
    store: NoteStore,
    last_revision: AtomicU64,
    pending_focus: Mutex<Option<u64>>,
    quitting: AtomicBool,
    force_exiting: AtomicBool,
    placements: Mutex<HashMap<String, NotePlacement>>,
    flushing: Mutex<HashSet<String>>,
    flush_waiters: Mutex<HashMap<u64, mpsc::Sender<FlushAnswer>>>,
    next_flush_token: AtomicU64,
}

impl AppState {
    fn new(store: NoteStore) -> Self {
        let revision = store.load().map(|state| state.revision).unwrap_or(0);
        Self {
            store,
            last_revision: AtomicU64::new(revision),
            pending_focus: Mutex::new(None),
            quitting: AtomicBool::new(false),
            force_exiting: AtomicBool::new(false),
            placements: Mutex::new(HashMap::new()),
            flushing: Mutex::new(HashSet::new()),
            flush_waiters: Mutex::new(HashMap::new()),
            next_flush_token: AtomicU64::new(1),
        }
    }
}

#[derive(Debug, Clone)]
struct FlushAnswer {
    ok: bool,
    error: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct NotesChanged {
    source: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct CommandView {
    note: Option<Note>,
    view: StoreView,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct ManagerSnapshot {
    view: StoreView,
    visible_ids: Vec<u64>,
}

fn parse_color(value: Option<String>) -> Result<NoteColor, NoteError> {
    match value {
        Some(value) => NoteColor::parse(&value),
        None => Ok(NoteColor::Amber),
    }
}

fn parse_placement(value: Option<String>) -> Result<NotePlacement, NoteError> {
    match value {
        Some(value) => NotePlacement::parse(&value),
        None => Ok(NotePlacement::Desktop),
    }
}

fn emit_changed(app: &AppHandle, state: &AppState, view: &StoreView, source: &str) {
    state.last_revision.store(view.revision, Ordering::SeqCst);
    let _ = app.emit(
        "notes-changed",
        NotesChanged {
            source: source.to_string(),
        },
    );
}

fn claim_flush(state: &AppState, label: &str) -> bool {
    state.flushing.lock().unwrap().insert(label.to_string())
}

fn release_flush(state: &AppState, label: &str) {
    state.flushing.lock().unwrap().remove(label);
}

/// 通知给定窗口的页面立即保存草稿，并在总时限内等待所有页面回报。
fn flush_windows(app: &AppHandle, labels: &[String]) -> Vec<String> {
    let state = app.state::<AppState>();
    let mut receivers = Vec::new();
    let mut failures = Vec::new();
    for label in labels {
        if app.get_webview_window(label.as_str()).is_none() {
            continue;
        }
        let token = state.next_flush_token.fetch_add(1, Ordering::SeqCst);
        let (sender, receiver) = mpsc::channel::<FlushAnswer>();
        state.flush_waiters.lock().unwrap().insert(token, sender);
        if let Err(error) = app.emit_to(label.as_str(), "flush-draft", json!({ "token": token })) {
            state.flush_waiters.lock().unwrap().remove(&token);
            failures.push(format!("{label}：无法通知页面保存草稿（{error}）"));
            continue;
        }
        receivers.push((label.clone(), token, receiver));
    }
    let deadline = Instant::now() + FLUSH_TIMEOUT;
    for (label, token, receiver) in receivers {
        let remaining = deadline.saturating_duration_since(Instant::now());
        match receiver.recv_timeout(remaining) {
            Ok(answer) if answer.ok => {}
            Ok(answer) => failures.push(format!(
                "{label}：{}",
                answer
                    .error
                    .unwrap_or_else(|| "页面报告保存失败".to_string())
            )),
            Err(_) => {
                state.flush_waiters.lock().unwrap().remove(&token);
                failures.push(format!("{label}：等待页面保存草稿超时"));
            }
        }
    }
    failures
}

fn report_window_failure(app: &AppHandle, message: &str) {
    eprintln!("[soul-note] {message}");
    show_manager_window(app);
    let _ = app.emit_to(MANAGER_LABEL, "flush-failed", json!({ "message": message }));
}

fn report_flush_failure(app: &AppHandle, failures: &[String]) {
    report_window_failure(app, &format!("保存草稿失败：{}", failures.join("；")));
}

fn note_label(id: u64) -> String {
    format!("{NOTE_PREFIX}{id}")
}

fn note_id_from_label(label: &str) -> Option<u64> {
    label.strip_prefix(NOTE_PREFIX)?.parse::<u64>().ok()
}

fn show_manager_window(app: &AppHandle) {
    if let Some(manager) = app.get_webview_window(MANAGER_LABEL) {
        let _ = manager.unminimize();
        let _ = manager.show();
        let _ = manager.set_focus();
    }
}

fn open_manager_window(app: &AppHandle, note_id: Option<u64>) {
    show_manager_window(app);
    if let Some(id) = note_id {
        let _ = app.emit_to(MANAGER_LABEL, "focus-note", json!({ "id": id }));
    }
}

/* ------------------------------------------------------------------ */
/* Tauri commands                                                      */
/* ------------------------------------------------------------------ */

#[tauri::command]
fn notes_snapshot(state: State<'_, AppState>) -> Result<StoreView, NoteError> {
    state.store.snapshot()
}

#[tauri::command]
fn manager_snapshot(
    state: State<'_, AppState>,
    filter: String,
    query: Option<String>,
) -> Result<ManagerSnapshot, NoteError> {
    let filter = NoteFilter::parse(&filter)?;
    let store = state.store.load()?;
    Ok(ManagerSnapshot {
        view: full_view(&store),
        visible_ids: view_of(&store, filter, query.as_deref())
            .notes
            .iter()
            .map(|note| note.id)
            .collect(),
    })
}

#[tauri::command]
fn create_note(
    window: Window,
    app: AppHandle,
    state: State<'_, AppState>,
    title: Option<String>,
    body: Option<String>,
    color: Option<String>,
    placement: Option<String>,
) -> Result<CommandView, NoteError> {
    let color = parse_color(color)?;
    let placement = parse_placement(placement)?;
    let (note, view) = state.store.create(
        title.as_deref().unwrap_or(""),
        body.as_deref().unwrap_or(""),
        color,
        placement,
    )?;
    *state.pending_focus.lock().unwrap() = Some(note.id);
    emit_changed(&app, state.inner(), &view, window.label());
    Ok(CommandView {
        note: Some(note),
        view,
    })
}

#[tauri::command]
fn update_note_text(
    window: Window,
    app: AppHandle,
    state: State<'_, AppState>,
    id: u64,
    title: Option<String>,
    body: Option<String>,
) -> Result<CommandView, NoteError> {
    let (note, view) = state
        .store
        .update_text(id, title.as_deref(), body.as_deref())?;
    emit_changed(&app, state.inner(), &view, window.label());
    Ok(CommandView {
        note: Some(note),
        view,
    })
}

#[tauri::command]
fn set_note_color(
    window: Window,
    app: AppHandle,
    state: State<'_, AppState>,
    id: u64,
    color: String,
) -> Result<CommandView, NoteError> {
    let color = NoteColor::parse(&color)?;
    let (note, view) = state.store.set_color(id, color)?;
    emit_changed(&app, state.inner(), &view, window.label());
    Ok(CommandView {
        note: Some(note),
        view,
    })
}

#[tauri::command]
fn set_note_placement(
    window: Window,
    app: AppHandle,
    state: State<'_, AppState>,
    id: u64,
    placement: String,
) -> Result<CommandView, NoteError> {
    let placement = NotePlacement::parse(&placement)?;
    let (note, view) = state.store.set_placement(id, placement)?;
    if placement != NotePlacement::Hidden {
        *state.pending_focus.lock().unwrap() = Some(id);
    }
    emit_changed(&app, state.inner(), &view, window.label());
    Ok(CommandView {
        note: Some(note),
        view,
    })
}

#[tauri::command]
fn archive_note(
    window: Window,
    app: AppHandle,
    state: State<'_, AppState>,
    id: u64,
    archived: bool,
) -> Result<CommandView, NoteError> {
    let (note, view) = state.store.set_archived(id, archived)?;
    emit_changed(&app, state.inner(), &view, window.label());
    Ok(CommandView {
        note: Some(note),
        view,
    })
}

#[tauri::command]
fn trash_note(
    window: Window,
    app: AppHandle,
    state: State<'_, AppState>,
    id: u64,
) -> Result<CommandView, NoteError> {
    let (note, view) = state.store.trash(id)?;
    emit_changed(&app, state.inner(), &view, window.label());
    Ok(CommandView {
        note: Some(note),
        view,
    })
}

#[tauri::command]
fn restore_note(
    window: Window,
    app: AppHandle,
    state: State<'_, AppState>,
    id: u64,
) -> Result<CommandView, NoteError> {
    let (note, view) = state.store.restore(id)?;
    emit_changed(&app, state.inner(), &view, window.label());
    Ok(CommandView {
        note: Some(note),
        view,
    })
}

#[tauri::command]
fn delete_note(
    window: Window,
    app: AppHandle,
    state: State<'_, AppState>,
    id: u64,
) -> Result<CommandView, NoteError> {
    let view = state.store.delete(id)?;
    emit_changed(&app, state.inner(), &view, window.label());
    Ok(CommandView { note: None, view })
}

#[tauri::command]
fn open_manager(app: AppHandle, note_id: Option<u64>) {
    open_manager_window(&app, note_id);
}

#[tauri::command]
fn report_draft_flush(state: State<'_, AppState>, token: u64, ok: bool, error: Option<String>) {
    if let Some(sender) = state.flush_waiters.lock().unwrap().remove(&token) {
        let _ = sender.send(FlushAnswer { ok, error });
    }
}

/// 保存一直失败或页面不回应的明确出口：放弃未保存草稿并直接退出。
fn force_quit_now(app: &AppHandle) {
    let state = app.state::<AppState>();
    if state.force_exiting.swap(true, Ordering::SeqCst) {
        return;
    }
    state.quitting.store(true, Ordering::SeqCst);
    state.flushing.lock().unwrap().clear();
    state.flush_waiters.lock().unwrap().clear();
    app.exit(0);
}

#[tauri::command]
fn force_quit(app: AppHandle) {
    force_quit_now(&app);
}

/* ------------------------------------------------------------------ */
/* window lifecycle                                                    */
/* ------------------------------------------------------------------ */

fn default_frame(app: &AppHandle, id: u64) -> NoteWindow {
    if let Ok(Some(monitor)) = app.primary_monitor() {
        let scale = monitor.scale_factor();
        let work = monitor.work_area();
        let left = work.position.x as f64 / scale;
        let top = work.position.y as f64 / scale;
        let width = work.size.width as f64 / scale;
        let height = work.size.height as f64 / scale;
        let offset = ((id.saturating_sub(1)) % 6) as f64 * 26.0;
        return NoteWindow {
            x: (left + width - DEFAULT_NOTE_WIDTH - 34.0 - offset).max(left),
            y: (top + height - DEFAULT_NOTE_HEIGHT - 92.0 - offset).max(top),
            width: DEFAULT_NOTE_WIDTH,
            height: DEFAULT_NOTE_HEIGHT,
        };
    }
    NoteWindow {
        x: 120.0,
        y: 120.0,
        width: DEFAULT_NOTE_WIDTH,
        height: DEFAULT_NOTE_HEIGHT,
    }
}

fn frame_hits_a_monitor(app: &AppHandle, frame: &NoteWindow) -> bool {
    let Ok(monitors) = app.available_monitors() else {
        return false;
    };
    for monitor in monitors {
        let scale = monitor.scale_factor();
        let left = monitor.position().x as f64 / scale;
        let top = monitor.position().y as f64 / scale;
        let width = monitor.size().width as f64 / scale;
        let height = monitor.size().height as f64 / scale;
        if frame.x + frame.width > left + 32.0
            && frame.x < left + width - 32.0
            && frame.y + frame.height > top + 32.0
            && frame.y < top + height - 32.0
        {
            return true;
        }
    }
    false
}

fn frame_for_note(app: &AppHandle, note: &Note) -> NoteWindow {
    if let Some(frame) = &note.window {
        if frame.width >= MIN_NOTE_WIDTH
            && frame.height >= MIN_NOTE_HEIGHT
            && frame.validate().is_ok()
            && frame_hits_a_monitor(app, frame)
        {
            return frame.clone();
        }
    }
    default_frame(app, note.id)
}

fn current_frame(window: &WebviewWindow) -> Option<NoteWindow> {
    let scale = window.scale_factor().ok()?;
    if scale <= 0.0 {
        return None;
    }
    let position = window.outer_position().ok()?;
    let size = window.inner_size().ok()?;
    Some(NoteWindow {
        x: position.x as f64 / scale,
        y: position.y as f64 / scale,
        width: size.width as f64 / scale,
        height: size.height as f64 / scale,
    })
}

fn frame_differs(left: &NoteWindow, right: &NoteWindow) -> bool {
    (left.x - right.x).abs() > 0.75
        || (left.y - right.y).abs() > 0.75
        || (left.width - right.width).abs() > 0.75
        || (left.height - right.height).abs() > 0.75
}

fn apply_note_level(window: &WebviewWindow, placement: NotePlacement) {
    match placement {
        NotePlacement::Desktop => {
            let _ = window.set_always_on_top(false);
            let _ = window.set_always_on_bottom(true);
        }
        NotePlacement::Float => {
            let _ = window.set_always_on_bottom(false);
            let _ = window.set_always_on_top(true);
        }
        NotePlacement::Hidden => {}
    }
}

fn attach_note_events(app: &AppHandle, window: &WebviewWindow, note_id: u64) {
    let label = window.label().to_string();
    let handle = app.clone();
    let window_for_event = window.clone();
    window.on_window_event(move |event| match event {
        WindowEvent::Focused(focused) => {
            let state = handle.state::<AppState>();
            let placement = state
                .store
                .get(note_id)
                .map(|note| note.placement)
                .unwrap_or(NotePlacement::Hidden);
            if placement == NotePlacement::Desktop {
                if *focused {
                    let _ = window_for_event.set_always_on_top(false);
                    let _ = window_for_event.set_always_on_bottom(false);
                } else {
                    let _ = window_for_event.set_always_on_bottom(true);
                }
            }
        }
        WindowEvent::CloseRequested { api, .. } => {
            api.prevent_close();
            let state = handle.state::<AppState>();
            if state.quitting.load(Ordering::SeqCst) {
                return;
            }
            if !claim_flush(&state, &label) {
                return;
            }
            let app_for_thread = handle.clone();
            let window_for_thread = window_for_event.clone();
            let flush_label = label.clone();
            thread::spawn(move || {
                let failures = flush_windows(&app_for_thread, std::slice::from_ref(&flush_label));
                let state = app_for_thread.state::<AppState>();
                release_flush(&state, &flush_label);
                if state.quitting.load(Ordering::SeqCst) {
                    return;
                }
                if !failures.is_empty() {
                    report_flush_failure(&app_for_thread, &failures);
                    return;
                }
                let may_close = match state.store.get(note_id) {
                    Ok(note) if note.is_active() && note.placement != NotePlacement::Hidden => {
                        match state.store.set_placement(note_id, NotePlacement::Hidden) {
                            Ok((_, view)) => {
                                emit_changed(&app_for_thread, state.inner(), &view, "window-close");
                                true
                            }
                            Err(error) => {
                                report_window_failure(
                                    &app_for_thread,
                                    &format!("关闭便签失败：更新显示位置失败（{}）", error.message),
                                );
                                false
                            }
                        }
                    }
                    _ => true,
                };
                if may_close {
                    let _ = window_for_thread.destroy();
                }
            });
        }
        WindowEvent::Destroyed => {
            let state = handle.state::<AppState>();
            state.placements.lock().unwrap().remove(&label);
        }
        _ => {}
    });
}

fn create_note_window(app: &AppHandle, note: &Note, focus: bool) -> Result<WebviewWindow, String> {
    let label = note_label(note.id);
    let frame = frame_for_note(app, note);
    let window = WebviewWindowBuilder::new(app, &label, WebviewUrl::App("note.html".into()))
        .title("灵魂便签")
        .inner_size(frame.width, frame.height)
        .position(frame.x, frame.y)
        .min_inner_size(MIN_NOTE_WIDTH, MIN_NOTE_HEIGHT)
        .decorations(false)
        .transparent(true)
        .shadow(true)
        .skip_taskbar(true)
        .resizable(true)
        .focused(false)
        .always_on_top(note.placement == NotePlacement::Float)
        .always_on_bottom(note.placement == NotePlacement::Desktop)
        .visible(false)
        .build()
        .map_err(|error| format!("创建便签窗口 {label} 失败：{error}"))?;
    attach_note_events(app, &window, note.id);
    window
        .show()
        .map_err(|error| format!("显示便签窗口 {label} 失败：{error}"))?;
    if focus {
        if note.placement == NotePlacement::Desktop {
            let _ = window.set_always_on_bottom(false);
        }
        let _ = window.set_focus();
    }
    Ok(window)
}

fn sync_note_windows(app: &AppHandle) {
    let state = app.state::<AppState>();
    if state.quitting.load(Ordering::SeqCst) {
        return;
    }
    let Ok(store) = state.store.load() else {
        return;
    };
    let pending_focus = state.pending_focus.lock().unwrap().take();
    let mut desired: HashMap<u64, Note> = store
        .notes
        .iter()
        .filter(|note| note.is_visible())
        .map(|note| (note.id, note.clone()))
        .collect();

    let existing: Vec<WebviewWindow> = app
        .webview_windows()
        .into_iter()
        .filter_map(|(label, window)| {
            if label.starts_with(NOTE_PREFIX) {
                Some(window)
            } else {
                None
            }
        })
        .collect();

    for window in &existing {
        let label = window.label().to_string();
        let Some(id) = note_id_from_label(&label) else {
            continue;
        };
        if desired.contains_key(&id) {
            continue;
        }
        let known = store.notes.iter().any(|note| note.id == id);
        if known {
            if window.is_visible().unwrap_or(false) {
                let _ = window.hide();
            }
        } else {
            state.placements.lock().unwrap().remove(&label);
            let _ = window.destroy();
        }
    }

    let notes: Vec<Note> = desired.drain().map(|(_, note)| note).collect();
    for note in notes {
        let label = note_label(note.id);
        let focused = pending_focus == Some(note.id);
        if let Some(window) = app.get_webview_window(&label) {
            if !window.is_visible().unwrap_or(false) {
                let _ = window.show();
            }
            let previous = state.placements.lock().unwrap().get(&label).copied();
            if previous != Some(note.placement) {
                apply_note_level(&window, note.placement);
                state
                    .placements
                    .lock()
                    .unwrap()
                    .insert(label.clone(), note.placement);
            }
            if focused {
                if note.placement == NotePlacement::Desktop {
                    let _ = window.set_always_on_bottom(false);
                }
                let _ = window.show();
                let _ = window.set_focus();
            }
        } else {
            match create_note_window(app, &note, focused) {
                Ok(_) => {
                    state
                        .placements
                        .lock()
                        .unwrap()
                        .insert(label, note.placement);
                }
                Err(error) => eprintln!("[soul-note] {error}"),
            }
        }
    }
}

fn persist_window_geometry(app: &AppHandle) {
    let state = app.state::<AppState>();
    if state.quitting.load(Ordering::SeqCst) {
        return;
    }
    let Ok(store) = state.store.load() else {
        return;
    };
    for note in store.notes.iter().filter(|note| note.is_visible()) {
        let Some(window) = app.get_webview_window(&note_label(note.id)) else {
            continue;
        };
        if !window.is_visible().unwrap_or(false) {
            continue;
        }
        let Some(frame) = current_frame(&window) else {
            continue;
        };
        let changed = note
            .window
            .as_ref()
            .map(|existing| frame_differs(existing, &frame))
            .unwrap_or(true);
        if changed {
            if let Err(error) = state.store.set_window(note.id, frame) {
                eprintln!("[soul-note] 保存窗口位置失败：{}", error.message);
            }
        }
    }
}

fn start_sync_thread(app: &AppHandle) {
    let handle = app.clone();
    thread::spawn(move || loop {
        thread::sleep(Duration::from_millis(500));
        let state = handle.state::<AppState>();
        if state.quitting.load(Ordering::SeqCst) {
            // 退出被保存失败中止时会恢复 quitting；同步线程不能永久退出。
            continue;
        }
        match state.store.load() {
            Ok(store) => {
                if store.revision != state.last_revision.load(Ordering::SeqCst) {
                    state.last_revision.store(store.revision, Ordering::SeqCst);
                    let _ = handle.emit(
                        "notes-changed",
                        NotesChanged {
                            source: "external".to_string(),
                        },
                    );
                }
            }
            Err(error) => {
                eprintln!("[soul-note] 读取状态失败：{}", error.message);
            }
        }
        sync_note_windows(&handle);
        persist_window_geometry(&handle);
    });
}

fn create_note_from_tray(app: &AppHandle) {
    let state = app.state::<AppState>();
    match state
        .store
        .create("", "", NoteColor::Amber, NotePlacement::Desktop)
    {
        Ok((note, view)) => {
            *state.pending_focus.lock().unwrap() = Some(note.id);
            emit_changed(app, state.inner(), &view, "tray");
        }
        Err(error) => eprintln!("[soul-note] 托盘新建便签失败：{}", error.message),
    }
}

fn running_note_count(state: &AppState) -> usize {
    state
        .store
        .snapshot()
        .map(|view| view.counts.desktop)
        .unwrap_or(0)
}

/// 托盘退出：先让所有页面保存草稿，全部成功后才退出；失败或超时则留在应用内并提示。
fn begin_quit(app: &AppHandle) {
    let state = app.state::<AppState>();
    if state.quitting.swap(true, Ordering::SeqCst) {
        return;
    }
    let app = app.clone();
    thread::spawn(move || {
        let labels: Vec<String> = app.webview_windows().keys().cloned().collect();
        let failures = flush_windows(&app, &labels);
        if failures.is_empty() {
            app.exit(0);
            return;
        }
        let state = app.state::<AppState>();
        if state.force_exiting.load(Ordering::SeqCst) {
            return;
        }
        state.quitting.store(false, Ordering::SeqCst);
        report_flush_failure(&app, &failures);
    });
}

/* ------------------------------------------------------------------ */
/* entry                                                               */
/* ------------------------------------------------------------------ */

pub fn run(_args: Vec<String>) {
    let setup_app = tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![
            notes_snapshot,
            manager_snapshot,
            create_note,
            update_note_text,
            set_note_color,
            set_note_placement,
            archive_note,
            trash_note,
            restore_note,
            delete_note,
            open_manager,
            report_draft_flush,
            force_quit
        ])
        .setup(|app| {
            let handle = app.handle().clone();
            let store = NoteStore::open()
                .map_err(|error| format!("打开本地便签存储失败：{}", error.message))?;
            let state = AppState::new(store);
            let revision = state.last_revision.load(Ordering::SeqCst);
            app.manage(state);

            if let Some(manager) = app.get_webview_window(MANAGER_LABEL) {
                let _ = manager.center();
                let manager_for_close = manager.clone();
                let app_for_close = handle.clone();
                manager.on_window_event(move |event| {
                    if let WindowEvent::CloseRequested { api, .. } = event {
                        api.prevent_close();
                        let state = manager_for_close.state::<AppState>();
                        if state.quitting.load(Ordering::SeqCst) {
                            return;
                        }
                        if !claim_flush(&state, MANAGER_LABEL) {
                            return;
                        }
                        let app_for_thread = app_for_close.clone();
                        let window_for_thread = manager_for_close.clone();
                        thread::spawn(move || {
                            let failures =
                                flush_windows(&app_for_thread, &[MANAGER_LABEL.to_string()]);
                            let state = app_for_thread.state::<AppState>();
                            release_flush(&state, MANAGER_LABEL);
                            if state.quitting.load(Ordering::SeqCst) {
                                return;
                            }
                            if failures.is_empty() {
                                let _ = window_for_thread.hide();
                            } else {
                                report_flush_failure(&app_for_thread, &failures);
                            }
                        });
                    }
                });
            }

            let _ = revision;
            let new_item = MenuItem::with_id(&handle, "new", "新建便签", true, None::<&str>)?;
            let manager_item =
                MenuItem::with_id(&handle, "manager", "打开管理器", true, None::<&str>)?;
            let separator = PredefinedMenuItem::separator(&handle)?;
            let quit_item = MenuItem::with_id(&handle, "quit", "退出", true, None::<&str>)?;
            let force_separator = PredefinedMenuItem::separator(&handle)?;
            let force_quit_item =
                MenuItem::with_id(&handle, "force-quit", "放弃草稿并退出", true, None::<&str>)?;
            let menu = Menu::with_items(
                &handle,
                &[
                    &new_item,
                    &manager_item,
                    &separator,
                    &quit_item,
                    &force_separator,
                    &force_quit_item,
                ],
            )?;

            TrayIconBuilder::with_id(TRAY_ID)
                .icon(tauri::include_image!("../Resources/AppIcon-32.png"))
                .tooltip("灵魂便签")
                .menu(&menu)
                .show_menu_on_left_click(false)
                .on_menu_event(|app, event| match event.id().as_ref() {
                    "new" => create_note_from_tray(app),
                    "manager" => show_manager_window(app),
                    "quit" => begin_quit(app),
                    "force-quit" => force_quit_now(app),
                    _ => {}
                })
                .on_tray_icon_event(|tray, event| {
                    if let TrayIconEvent::Click {
                        button: MouseButton::Left,
                        button_state: MouseButtonState::Up,
                        ..
                    } = event
                    {
                        show_manager_window(tray.app_handle());
                    }
                })
                .build(&handle)?;

            let _ = running_note_count(&handle.state::<AppState>());
            start_sync_thread(&handle);
            Ok(())
        })
        .build(tauri::generate_context!());

    match setup_app {
        Ok(app) => {
            app.run(|_handle, _event| {});
        }
        Err(error) => {
            eprintln!("[soul-note] 启动失败：{error}");
            std::process::exit(1);
        }
    }
}
