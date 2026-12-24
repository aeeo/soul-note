/*
 * 桌面便签窗口（Windows Tauri 页面）。
 *
 * 窗口 label 是 note-<id>；数据只来自 Rust 核心，窗口层级由 Rust 同步线程管理，
 * 这里只负责正文编辑、防抖保存、菜单动作，以及自绘顶栏的拖动/缩放。
 */
(function () {
  'use strict';

  const tauri = window.__TAURI__ || {};
  const invoke = tauri.core && typeof tauri.core.invoke === 'function' ? tauri.core.invoke.bind(tauri.core) : null;
  const listen = tauri.event && typeof tauri.event.listen === 'function' ? tauri.event.listen.bind(tauri.event) : null;
  const saveGate = window.SoulNoteSaveGate || null;
  const appWindow = tauri.window && typeof tauri.window.getCurrentWindow === 'function'
    ? tauri.window.getCurrentWindow()
    : null;
  const label = appWindow ? String(appWindow.label || '') : '';
  const noteId = Number(label.replace(/^note-/, ''));
  const validWindow = Number.isInteger(noteId) && noteId > 0;

  const $ = (selector) => document.querySelector(selector);
  const PLACEMENT_LABELS = { desktop: '桌面', float: '悬浮', hidden: '隐藏' };
  const PLACEMENT_ICONS = { desktop: 'monitor', float: 'float', hidden: 'hidden' };
  const DAY = 24 * 60 * 60 * 1000;

  const els = {
    root: $('#noteRoot'),
    fatal: $('#noteFatal'),
    fatalText: $('#noteFatalText'),
    title: $('#noteTitle'),
    body: $('#noteBody'),
    save: $('#noteSave'),
    mode: $('#noteMode'),
    menu: $('#noteMenu'),
    menuButton: $('#menuButton'),
    drag: $('#noteDrag'),
    resize: $('#noteResize'),
    openManager: $('#openManagerBtn'),
    menuManager: $('#menuManager'),
    menuNew: $('#menuNew'),
    menuArchive: $('#menuArchive'),
    menuTrash: $('#menuTrash'),
    toast: $('#toast'),
  };

  const state = {
    note: null,
    revision: 0,
    dirty: false,
    saving: false,
    saveError: null,
    saveTimer: null,
    pendingRefresh: false,
    menuOpen: false,
    loading: true,
    fatal: false,
    toastTimer: null,
  };

  let savePromise = null;

  function errorText(error) {
    if (error == null) return '未知错误';
    if (typeof error === 'string') return error;
    if (typeof error.message === 'string') return error.message;
    try {
      return JSON.stringify(error);
    } catch {
      return String(error);
    }
  }

  function isConflict(error) {
    return Boolean(error && typeof error === 'object' && error.code === 'conflict');
  }

  function timeOnly(timestamp) {
    const date = new Date(timestamp);
    return `${String(date.getHours()).padStart(2, '0')}:${String(date.getMinutes()).padStart(2, '0')}`;
  }

  function showToast(message) {
    if (!els.toast) return;
    els.toast.textContent = message;
    els.toast.classList.add('is-visible');
    if (state.toastTimer) clearTimeout(state.toastTimer);
    state.toastTimer = setTimeout(() => els.toast.classList.remove('is-visible'), 1900);
  }

  function saveText() {
    if (state.saveError) return '保存失败';
    if (state.dirty || state.saving) return '保存中…';
    if (!state.note) return '读取中…';
    return `已保存 ${timeOnly(state.note.updatedAt)}`;
  }

  function renderSave() {
    if (!els.save) return;
    els.save.textContent = saveText();
    els.save.classList.toggle('is-saving', !state.saveError && (state.dirty || state.saving));
    els.save.classList.toggle('is-error', Boolean(state.saveError));
  }

  function renderMode(note) {
    if (!els.mode) return;
    const placement = note.placement || 'desktop';
    els.mode.innerHTML = `<svg class="icon" aria-hidden="true"><use href="#i-${PLACEMENT_ICONS[placement]}"></use></svg>${PLACEMENT_LABELS[placement] || placement}`;
    const buttons = els.menu ? els.menu.querySelectorAll('[data-placement]') : [];
    buttons.forEach((button) => {
      const checked = button.dataset.placement === placement;
      button.classList.toggle('is-checked', checked);
      button.setAttribute('aria-checked', checked ? 'true' : 'false');
    });
  }

  function showFatal(message) {
    state.fatal = true;
    state.loading = false;
    if (els.root) els.root.hidden = true;
    if (els.fatalText) els.fatalText.textContent = message;
    els.fatal.hidden = false;
  }

  function setNote(note, revision, options = {}) {
    if (!note) {
      showFatal('这张便签已不存在，可能已被永久删除。');
      return;
    }
    const previous = state.note;
    state.note = note;
    state.revision = revision;
    state.loading = false;
    state.fatal = false;
    if (options.preserveDraft && state.dirty && previous) {
      state.note.title = previous.title;
      state.note.body = previous.body;
      state.note.updatedAt = previous.updatedAt;
    }
    els.root.hidden = false;
    els.fatal.hidden = true;
    els.root.className = `note-window tone-${state.note.color}`;
    els.root.dataset.currentPlacement = state.note.placement;
    if (document.activeElement !== els.title || options.force) els.title.value = state.note.title || '';
    if (document.activeElement !== els.body || options.force) els.body.value = state.note.body || '';
    renderMode(state.note);
    renderSave();
    if (options.focusNew && !state.note.title && !state.note.body) {
      els.title.focus();
    }
  }

  function applyView(view, options = {}) {
    const found = (view.notes || []).find((note) => Number(note.id) === noteId);
    if (!found) {
      showFatal('这张便签已不存在，可能已被永久删除。');
      return;
    }
    setNote(found, view.revision, options);
  }

  async function refreshNote(options = {}) {
    if (!invoke) return;
    try {
      const view = await invoke('notes_snapshot');
      state.pendingRefresh = false;
      applyView(view, options);
    } catch (error) {
      showFatal(`读取便签失败：${errorText(error)}`);
    }
  }

  /// 外部归档/回收站导致保存冲突：丢弃无法写入的草稿，载入外部最新状态并明确提示。
  async function recoverConflict() {
    state.dirty = false;
    state.saveError = null;
    state.pendingRefresh = false;
    await refreshNote();
    if (state.fatal) {
      if (els.fatalText) {
        els.fatalText.textContent = '这张便签已被外部删除、归档或移到回收站，未保存的修改没有写入。';
      }
      return;
    }
    if (state.note && (state.note.archived || state.note.deleted)) {
      showFatal('这张便签已被外部归档或移到回收站，未保存的修改没有写入。');
      return;
    }
    showToast('已载入外部最新内容');
  }

  function closeMenu() {
    state.menuOpen = false;
    if (els.menu) els.menu.hidden = true;
    if (els.menuButton) els.menuButton.setAttribute('aria-expanded', 'false');
  }

  function toggleMenu() {
    state.menuOpen = !state.menuOpen;
    if (els.menu) els.menu.hidden = !state.menuOpen;
    if (els.menuButton) els.menuButton.setAttribute('aria-expanded', state.menuOpen ? 'true' : 'false');
  }

  function scheduleSave() {
    if (state.saveTimer) clearTimeout(state.saveTimer);
    state.saveTimer = setTimeout(() => {
      state.saveTimer = null;
      void saveNow();
    }, 420);
  }

  async function saveNow() {
    if (state.saveTimer) {
      clearTimeout(state.saveTimer);
      state.saveTimer = null;
    }
    while (state.dirty && state.note) {
      if (savePromise) {
        try {
          await savePromise;
        } catch {
          return false;
        }
        continue;
      }
      const title = state.note.title;
      const body = state.note.body;
      state.dirty = false;
      state.saving = true;
      state.saveError = null;
      renderSave();
      const current = (async () => {
        try {
          const result = await invoke('update_note_text', { id: noteId, title, body });
          state.saving = false;
          state.saveError = null;
          applyView(result.view, { preserveDraft: true });
          return true;
        } catch (error) {
          state.saving = false;
          if (isConflict(error)) {
            await recoverConflict();
            // 草稿已丢弃并载入外部最新状态，这次保存算处理完成，flush 不再误报失败。
            return true;
          }
          state.saveError = errorText(error);
          state.dirty = true;
          renderSave();
          showToast('保存失败，稍后会重试');
          return false;
        }
      })();
      savePromise = current;
      let ok = false;
      try {
        ok = await current;
      } finally {
        if (savePromise === current) savePromise = null;
      }
      if (!ok) return false;
    }
    if (state.pendingRefresh && !state.dirty) {
      state.pendingRefresh = false;
      await refreshNote();
    }
    return true;
  }

  async function ensureSaved() {
    return flushDraft();
  }

  /// flush 入口：先等在途保存（含页面刚清掉 dirty 但 invoke 还没回来的情况），再决定是否还要保存。
  async function flushDraft() {
    if (!saveGate) {
      if (savePromise) {
        try {
          await savePromise;
        } catch {
          return false;
        }
      }
      return saveNow();
    }
    return saveGate.flushDraft({
      getSavePromise: () => savePromise,
      isSaving: () => state.saving,
      save: saveNow,
    });
  }

  async function setPlacement(placement) {
    closeMenu();
    if (!(await ensureSaved())) return;
    try {
      const result = await invoke('set_note_placement', { id: noteId, placement });
      applyView(result.view, { preserveDraft: true });
      showToast(placement === 'desktop' ? '已放到桌面层' : placement === 'float' ? '已设为悬浮' : '已隐藏这张便签');
    } catch (error) {
      showToast(`切换显示位置失败：${errorText(error)}`);
    }
  }

  async function archiveNote() {
    closeMenu();
    if (!(await ensureSaved())) return;
    try {
      const result = await invoke('archive_note', { id: noteId, archived: true });
      applyView(result.view, { preserveDraft: true });
    } catch (error) {
      showToast(`归档失败：${errorText(error)}`);
    }
  }

  async function trashNote() {
    closeMenu();
    if (!(await ensureSaved())) return;
    try {
      const result = await invoke('trash_note', { id: noteId });
      applyView(result.view, { preserveDraft: true });
    } catch (error) {
      showToast(`移到回收站失败：${errorText(error)}`);
    }
  }

  async function openManager() {
    closeMenu();
    if (!(await ensureSaved())) return;
    try {
      await invoke('open_manager', { noteId });
    } catch (error) {
      showToast(`打开管理器失败：${errorText(error)}`);
    }
  }

  async function newNote() {
    closeMenu();
    if (!(await ensureSaved())) return;
    try {
      await invoke('create_note', { title: null, body: null, color: null, placement: null });
    } catch (error) {
      showToast(`新建失败：${errorText(error)}`);
    }
  }

  function onInput() {
    if (!state.note || state.fatal) return;
    state.note.title = els.title.value;
    state.note.body = els.body.value;
    state.note.updatedAt = Date.now();
    state.dirty = true;
    state.saveError = null;
    scheduleSave();
    renderSave();
  }

  async function startDragging() {
    if (!appWindow || typeof appWindow.startDragging !== 'function') return;
    try {
      await appWindow.startDragging();
    } catch {
      // 拖动失败时页面仍然可以编辑；不打断用户。
    }
  }

  async function startResizing() {
    if (!appWindow || typeof appWindow.startResizeDragging !== 'function') return;
    try {
      await appWindow.startResizeDragging('SouthEast');
    } catch {
      // 缩放失败时保留原尺寸。
    }
  }

  function bindEvents() {
    if (els.title) els.title.addEventListener('input', onInput);
    if (els.body) els.body.addEventListener('input', onInput);
    if (els.menuButton) {
      els.menuButton.addEventListener('click', (event) => {
        event.stopPropagation();
        toggleMenu();
      });
    }
    if (els.menu) {
      els.menu.addEventListener('click', (event) => {
        const placement = event.target.closest('button[data-placement]');
        if (placement) {
          void setPlacement(placement.dataset.placement);
          return;
        }
        if (event.target.closest('#menuNew')) void newNote();
        if (event.target.closest('#menuManager')) void openManager();
        if (event.target.closest('#menuArchive')) void archiveNote();
        if (event.target.closest('#menuTrash')) void trashNote();
      });
    }
    if (els.openManager) els.openManager.addEventListener('click', () => void openManager());
    if (els.drag) {
      els.drag.addEventListener('mousedown', (event) => {
        if (event.button !== 0) return;
        event.preventDefault();
        closeMenu();
        void startDragging();
      });
    }
    if (els.resize) {
      els.resize.addEventListener('mousedown', (event) => {
        if (event.button !== 0) return;
        event.preventDefault();
        void startResizing();
      });
    }
    document.addEventListener('click', (event) => {
      if (!state.menuOpen) return;
      if (event.target.closest('#noteMenu') || event.target.closest('#menuButton')) return;
      closeMenu();
    });
    document.addEventListener('keydown', (event) => {
      if (event.key === 'Escape' && state.menuOpen) closeMenu();
    });
    window.addEventListener('blur', () => {
      if (state.dirty) void saveNow();
    });
    window.addEventListener('focus', () => {
      if (!state.dirty && !savePromise) void refreshNote();
    });
  }

  async function subscribe(eventName, handler, failureText) {
    try {
      await listen(eventName, handler);
    } catch (error) {
      showToast(`${failureText}：${errorText(error)}`);
    }
  }

  async function registerListeners() {
    if (!listen) return;
    // 每个监听独立注册：notes-changed 失败也不能挡住 flush-draft。
    await Promise.all([
      subscribe('notes-changed', (event) => {
        const source = event && event.payload && event.payload.source;
        if (source === label) return;
        if (state.dirty || savePromise) {
          state.pendingRefresh = true;
          return;
        }
        void refreshNote();
      }, '无法监听便签变化'),
      subscribe('flush-draft', (event) => {
        const token = event && event.payload && event.payload.token;
        if (token == null) return;
        void (async () => {
          let ok = false;
          let message = null;
          try {
            ok = await flushDraft();
            if (!ok) message = state.saveError || '草稿未保存';
          } catch (error) {
            message = errorText(error);
          }
          try {
            await invoke('report_draft_flush', { token, ok, error: message });
          } catch {
            // 主进程按超时处理；页面此时无法再回报。
          }
        })();
      }, '无法监听保存请求'),
    ]);
  }

  async function boot() {
    if (!invoke || !appWindow || !validWindow) {
      showFatal('这个窗口无法识别对应的便签。');
      return;
    }
    bindEvents();
    await registerListeners();
    const view = await (async () => {
      try {
        return await invoke('notes_snapshot');
      } catch (error) {
        showFatal(`读取便签失败：${errorText(error)}`);
        return null;
      }
    })();
    if (!view) return;
    const found = (view.notes || []).find((note) => Number(note.id) === noteId);
    if (!found) {
      showFatal('这张便签已不存在，可能已被永久删除。');
      return;
    }
    const recent = Date.now() - found.updatedAt < 5000;
    setNote(found, view.revision, { force: true, focusNew: recent });
  }

  void boot();
})();
