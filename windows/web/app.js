/*
 * 灵魂便签管理器（Windows Tauri 页面）。
 *
 * 业务状态只来自 Rust 核心的 notes-snapshot / CommandView；页面不读写 notes.json。
 * 编辑采用 420ms 防抖保存，任何切换/删除/归档动作前都会先把当前草稿写完。
 */
(function () {
  'use strict';

  const tauri = window.__TAURI__ || {};
  const invoke = tauri.core && typeof tauri.core.invoke === 'function' ? tauri.core.invoke.bind(tauri.core) : null;
  const listen = tauri.event && typeof tauri.event.listen === 'function' ? tauri.event.listen.bind(tauri.event) : null;
  const saveGate = window.SoulNoteSaveGate || null;

  const $ = (selector, root = document) => root.querySelector(selector);
  const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];
  const icon = (name) => `<svg class="icon" aria-hidden="true"><use href="#i-${name}"></use></svg>`;
  const escapeHtml = (value = '') => String(value).replace(/[&<>"']/g, (char) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
  }[char]));

  const COLORS = ['amber', 'sage', 'sky', 'rose', 'lilac'];
  const COLOR_LABELS = { amber: '暖纸', sage: '苔绿', sky: '天青', rose: '蔷薇', lilac: '藤紫' };
  const PLACEMENT_LABELS = { desktop: '桌面', float: '悬浮', hidden: '隐藏' };
  const PLACEMENT_ICONS = { desktop: 'monitor', float: 'float', hidden: 'hidden' };
  const PLACEMENT_TITLES = {
    desktop: '留在桌面层，不挡其他应用；点击编辑时临时浮起',
    float: '始终显示在其他应用上方',
    hidden: '不显示桌面窗口，只在管理器里保留',
  };
  const FILTERS = {
    all: { title: '全部便签', icon: 'note' },
    desktop: { title: '桌面上的', icon: 'monitor' },
    archived: { title: '已归档', icon: 'archive' },
    trash: { title: '回收站', icon: 'trash' },
  };
  const DAY = 24 * 60 * 60 * 1000;

  const state = {
    notes: [],
    counts: { all: 0, desktop: 0, archived: 0, trash: 0 },
    revision: 0,
    filter: 'all',
    query: '',
    visibleIds: [],
    selectedId: null,
    dirtyId: null,
    savingId: null,
    saveErrorId: null,
    saveTimer: null,
    searchTimer: null,
    viewRequest: 0,
    pendingRefresh: false,
    modal: null,
    loading: true,
    errorKind: null,
    errorMessage: '',
    toastTimer: null,
  };

  let savePromise = null;

  function nowMs() {
    return Date.now();
  }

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

  function formatWhen(timestamp) {
    const date = new Date(timestamp);
    const now = new Date();
    const dayStart = (value) => new Date(value.getFullYear(), value.getMonth(), value.getDate()).getTime();
    const difference = Math.floor((dayStart(now) - dayStart(date)) / DAY);
    if (difference === 0) return `今天 ${timeOnly(timestamp)}`;
    if (difference === 1) return `昨天 ${timeOnly(timestamp)}`;
    if (date.getFullYear() === now.getFullYear()) return `${date.getMonth() + 1}月${date.getDate()}日`;
    return `${date.getFullYear()}年${date.getMonth() + 1}月${date.getDate()}日`;
  }

  const getNote = (id) => state.notes.find((note) => String(note.id) === String(id));
  const selectedNote = () => getNote(state.selectedId);
  const displayTitle = (note) => (note.title || '').trim() || '无标题便签';
  const snippet = (note) => (note.body || '').replace(/\s+/g, ' ').trim() || '还没有内容';

  function syncSelection() {
    if (!state.visibleIds.some((id) => String(id) === String(state.selectedId))) {
      state.selectedId = state.visibleIds.length ? state.visibleIds[0] : null;
    }
  }

  function saveStateOf(note) {
    if (state.saveErrorId === note.id) return { status: 'error', text: '保存失败' };
    if (state.dirtyId === note.id || state.savingId === note.id) return { status: 'saving', text: '保存中…' };
    return { status: 'saved', text: `已保存 ${timeOnly(note.updatedAt)}` };
  }

  function savePillHTML(note) {
    const save = saveStateOf(note);
    return `<span class="save-pill ${save.status === 'saving' ? 'is-saving' : ''}${save.status === 'error' ? ' is-error' : ''}" id="editorSaveState">
      <span class="save-dot"></span><span id="editorSaveText">${escapeHtml(save.text)}</span>
    </span>`;
  }

  function showToast(message) {
    const toast = $('#toast');
    toast.textContent = message;
    toast.classList.add('is-visible');
    if (state.toastTimer) clearTimeout(state.toastTimer);
    state.toastTimer = setTimeout(() => toast.classList.remove('is-visible'), 2100);
  }

  function showError(message, kind) {
    state.errorKind = kind;
    state.errorMessage = message;
    $('#fatalText').textContent = message;
    $('#fatalBanner').hidden = false;
    const discard = $('#fatalDiscard');
    if (discard) discard.hidden = kind !== 'save' && kind !== 'flush';
  }

  function clearError(kind) {
    if (kind && state.errorKind !== kind) return;
    state.errorKind = null;
    state.errorMessage = '';
    $('#fatalBanner').hidden = true;
    const discard = $('#fatalDiscard');
    if (discard) discard.hidden = true;
  }

  function syncSearchUI() {
    const input = $('#searchInput');
    if (input.value !== state.query) input.value = state.query;
    $('#searchClear').hidden = !state.query;
  }

  /* ------------------------------------------------------------------ */
  /* rendering                                                           */
  /* ------------------------------------------------------------------ */

  function renderSidebar() {
    const numbers = state.counts || {};
    $('#nav').innerHTML = Object.entries(FILTERS).map(([key, meta]) => `
      <button type="button" class="nav-item ${state.filter === key ? 'is-active' : ''}" data-filter="${key}">
        ${icon(meta.icon)}
        <span>${meta.title}</span>
        <span class="nav-count">${Number.isFinite(numbers[key]) ? numbers[key] : 0}</span>
      </button>
    `).join('');
  }

  function listCardHTML(note) {
    const placement = note.placement !== 'hidden'
      ? `<span class="placement-mini">${icon(PLACEMENT_ICONS[note.placement])}${PLACEMENT_LABELS[note.placement]}</span>`
      : '';
    return `
      <button type="button" class="list-card ${String(note.id) === String(state.selectedId) ? 'is-selected' : ''}" data-note-id="${escapeHtml(note.id)}">
        <span class="list-title-row">
          <span class="note-dot tone-${escapeHtml(note.color)}"></span>
          <span class="list-title">${escapeHtml(displayTitle(note))}</span>
        </span>
        <span class="list-snippet">${escapeHtml(snippet(note))}</span>
        <span class="list-meta">
          <span>${escapeHtml(formatWhen(note.updatedAt))}</span>
          ${placement}
        </span>
      </button>
    `;
  }

  function emptyListHTML() {
    if (state.loading) {
      return `<div class="empty-list"><strong>正在读取便签…</strong><span>数据只存放在这台电脑上。</span></div>`;
    }
    if (state.errorKind === 'load' && state.notes.length === 0) {
      return `<div class="empty-list">${icon('note')}<strong>无法读取本地便签</strong><span>${escapeHtml(state.errorMessage)}</span></div>`;
    }
    const query = state.query.trim();
    if (query) {
      return `<div class="empty-list">${icon('search')}<strong>没有匹配的便签</strong><span>没有找到包含“${escapeHtml(query)}”的便签。</span></div>`;
    }
    const activeCount = state.counts.all;
    let title;
    let text;
    if (state.filter === 'all') {
      if (activeCount === 0 && (state.counts.archived > 0 || state.counts.trash > 0)) {
        title = '没有正在使用的便签';
        text = '已归档和回收站里的便签不在这里。';
      } else {
        title = '还没有便签';
        text = '写下一句话，它会出现在桌面上。';
      }
    } else if (state.filter === 'desktop') {
      title = '桌面上还没有便签';
      text = '新建一张，或把隐藏的便签显示在桌面上。';
    } else if (state.filter === 'archived') {
      title = '没有已归档的便签';
      text = '归档的便签会出现在这里，内容不会被删除。';
    } else {
      title = '回收站是空的';
      text = '移到回收站的便签会留在这里，直到你恢复或永久删除。';
    }
    return `<div class="empty-list">${icon(FILTERS[state.filter].icon)}<strong>${title}</strong><span>${text}</span></div>`;
  }

  function renderList() {
    const notes = state.visibleIds.map((id) => getNote(id)).filter(Boolean);
    const meta = FILTERS[state.filter];
    $('#listTitle').textContent = meta.title;
    $('#listCount').textContent = state.loading
      ? '读取中…'
      : `${notes.length} 条${state.query.trim() ? '匹配' : ''}`;
    $('#noteList').innerHTML = notes.length ? notes.map(listCardHTML).join('') : emptyListHTML();
  }

  function editorEmptyState() {
    if (state.errorKind === 'load' && state.notes.length === 0) {
      return { icon: 'note', title: '无法读取本地便签', text: '请检查数据文件后重试；当前不会覆盖已有内容。', action: 'retry', actionLabel: '重试' };
    }
    const query = state.query.trim();
    if (query) {
      return { icon: 'search', title: `没有找到“${query}”`, text: '换个关键词，或清除搜索。', action: 'clear-search', actionLabel: '清除搜索' };
    }
    const activeCount = state.counts.all;
    if (state.filter === 'all') {
      if (activeCount > 0) return { icon: 'note', title: '选择一条便签', text: '从左侧列表选一条，或新建一条。', action: 'new', actionLabel: '新建便签' };
      if (state.counts.archived > 0 || state.counts.trash > 0) return { icon: 'note', title: '没有正在使用的便签', text: '已归档和回收站里的便签不在这里。', action: 'new', actionLabel: '新建便签' };
      return { icon: 'note', title: '还没有便签', text: '写下一句话，它会出现在桌面上。', action: 'new', actionLabel: '写第一条' };
    }
    if (state.filter === 'desktop') return { icon: 'monitor', title: '桌面上还没有便签', text: '新建一张，或把隐藏的便签显示在桌面上。', action: 'new', actionLabel: '新建便签' };
    const meta = FILTERS[state.filter];
    return { icon: meta.icon, title: state.filter === 'archived' ? '没有已归档的便签' : '回收站是空的', text: state.filter === 'archived' ? '归档的便签会出现在这里，内容不会被删除。' : '移到回收站的便签会留在这里，直到你恢复或永久删除。', action: null, actionLabel: '' };
  }

  function editorEmptyHTML() {
    const empty = editorEmptyState();
    return `
      <div class="editor-empty">
        ${icon(empty.icon)}
        <h3>${escapeHtml(empty.title)}</h3>
        <p>${escapeHtml(empty.text)}</p>
        ${empty.action ? `<button type="button" class="ghost-btn" data-empty-action="${empty.action}">${escapeHtml(empty.actionLabel)}</button>` : ''}
      </div>
    `;
  }

  function bannerHTML(note) {
    if (note.deleted) {
      return `
        <div class="editor-banner is-trash">
          <span class="banner-text">${icon('trash')}在回收站里，可随时恢复</span>
          <span class="banner-actions">
            <button type="button" class="banner-btn" data-editor-action="restore">恢复</button>
            <button type="button" class="banner-btn danger" data-editor-action="delete-forever">永久删除</button>
          </span>
        </div>
      `;
    }
    if (note.archived) {
      return `
        <div class="editor-banner">
          <span class="banner-text">${icon('archive')}已归档，桌面不会显示它</span>
          <span class="banner-actions">
            <button type="button" class="banner-btn" data-editor-action="unarchive">取回</button>
          </span>
        </div>
      `;
    }
    return '';
  }

  function toolbarHTML(note) {
    return `
      <div class="editor-toolbar">
        <div class="display-control">
          <div class="mini-seg" role="group" aria-label="显示位置">
            ${['desktop', 'float', 'hidden'].map((placement) => `
              <button type="button" data-placement="${placement}" class="${note.placement === placement ? 'is-active' : ''}" title="${escapeHtml(PLACEMENT_TITLES[placement])}" aria-pressed="${note.placement === placement}">
                ${icon(PLACEMENT_ICONS[placement])}${PLACEMENT_LABELS[placement]}
              </button>
            `).join('')}
          </div>
        </div>
        <div class="editor-actions">
          <button type="button" class="mini-btn" data-editor-action="archive" title="从列表和桌面移除，可在已归档里取回">${icon('archive')}归档</button>
          <button type="button" class="mini-btn danger" data-editor-action="trash" title="移到回收站，可以恢复">${icon('trash')}移到回收站</button>
        </div>
      </div>
    `;
  }

  function paletteHTML(note) {
    return `
      <div class="palette" role="group" aria-label="便签颜色">
        ${COLORS.map((color) => `
          <button type="button" class="swatch tone-${color} ${note.color === color ? 'is-active' : ''}" data-color="${color}" title="${COLOR_LABELS[color]}" aria-label="${COLOR_LABELS[color]}" aria-pressed="${note.color === color}"></button>
        `).join('')}
      </div>
    `;
  }

  function renderEditor() {
    const pane = $('#editorPane');
    const note = selectedNote();
    if (!note) {
      pane.innerHTML = editorEmptyHTML();
      return;
    }
    const locked = note.archived || note.deleted;
    pane.innerHTML = `
      <div class="editor-shell ${locked ? 'is-locked' : ''}" data-note-id="${escapeHtml(note.id)}">
        <input class="title-input" id="titleInput" type="text" value="${escapeHtml(note.title)}" placeholder="无标题便签" aria-label="便签标题" ${locked ? 'readonly' : ''}>
        <div class="editor-meta">
          <span id="updatedLabel">最近编辑：${escapeHtml(formatWhen(note.updatedAt))}</span>
          ${savePillHTML(note)}
        </div>
        ${bannerHTML(note)}
        <textarea class="body-input" id="bodyInput" placeholder="写下来，之后能搜到。" aria-label="便签正文" ${locked ? 'readonly' : ''}>${escapeHtml(note.body)}</textarea>
        ${locked ? '' : toolbarHTML(note)}
        <div class="editor-footer">
          ${locked ? '' : paletteHTML(note)}
          <span class="auto-hint">${locked ? '内容仍可选中复制' : '修改会自动保存'}</span>
        </div>
      </div>
    `;
  }

  function updateEditorMetaOnly() {
    const note = selectedNote();
    if (!note) return;
    const updated = $('#updatedLabel');
    if (updated) updated.textContent = `最近编辑：${formatWhen(note.updatedAt)}`;
    const pill = $('#editorSaveState');
    if (pill) {
      const save = saveStateOf(note);
      pill.classList.toggle('is-saving', save.status === 'saving');
      pill.classList.toggle('is-error', save.status === 'error');
      const text = $('#editorSaveText');
      if (text) text.textContent = save.text;
    }
  }

  function applyManagerSnapshot(payload, options = {}) {
    const view = payload && payload.view ? payload.view : { notes: [], counts: state.counts, revision: state.revision };
    const preserveId = state.dirtyId != null ? state.dirtyId : state.savingId;
    const preserved = preserveId != null ? getNote(preserveId) : null;
    const preservedCopy = preserved ? { title: preserved.title, body: preserved.body, updatedAt: preserved.updatedAt } : null;
    const nextNotes = Array.isArray(view.notes) ? view.notes : [];
    state.notes = nextNotes;
    state.counts = view.counts || state.counts;
    state.revision = view.revision != null ? view.revision : state.revision;
    state.visibleIds = Array.isArray(payload && payload.visibleIds) ? payload.visibleIds : [];
    if (preserveId != null && preservedCopy) {
      const target = state.notes.find((note) => String(note.id) === String(preserveId));
      if (target) {
        Object.assign(target, preservedCopy);
      } else if (state.dirtyId === preserveId) {
        state.dirtyId = null;
        state.saveErrorId = null;
      }
    }
    if (options.selectId !== undefined) state.selectedId = options.selectId;
    if (options.syncSelection !== false) syncSelection();
    state.loading = false;
    if (state.errorKind === 'load') clearError('load');
    renderSidebar();
    renderList();
    if (options.keepEditor === true) updateEditorMetaOnly();
    else renderEditor();
  }

  /* ------------------------------------------------------------------ */
  /* loading + saving                                                    */
  /* ------------------------------------------------------------------ */

  async function refreshFromDisk(options = {}) {
    const request = (state.viewRequest += 1);
    try {
      const payload = await invoke('manager_snapshot', {
        filter: state.filter,
        query: state.query || null,
      });
      if (request !== state.viewRequest) return false;
      state.pendingRefresh = false;
      applyManagerSnapshot(payload, options);
      return true;
    } catch (error) {
      if (request !== state.viewRequest) return false;
      state.loading = false;
      showError(`读取便签失败：${errorText(error)}`, 'load');
      syncSelection();
      renderSidebar();
      renderList();
      renderEditor();
      return false;
    }
  }

  function scheduleSave() {
    if (state.saveTimer) clearTimeout(state.saveTimer);
    state.saveTimer = setTimeout(() => {
      state.saveTimer = null;
      void saveNow();
    }, 420);
  }

  function cancelSearchTimer() {
    if (state.searchTimer) {
      clearTimeout(state.searchTimer);
      state.searchTimer = null;
    }
  }

  async function saveNow() {
    if (state.saveTimer) {
      clearTimeout(state.saveTimer);
      state.saveTimer = null;
    }
    while (state.dirtyId != null) {
      if (savePromise) {
        try {
          await savePromise;
        } catch {
          return false;
        }
        continue;
      }
      const id = state.dirtyId;
      const note = getNote(id);
      if (!note) {
        state.dirtyId = null;
        break;
      }
      const title = note.title;
      const body = note.body;
      state.dirtyId = null;
      state.savingId = id;
      const current = (async () => {
        try {
          await invoke('update_note_text', { id, title, body });
          state.saveErrorId = null;
          state.savingId = null;
          clearError('save');
          await refreshFromDisk({ keepEditor: true, syncSelection: false });
          return true;
        } catch (error) {
          state.savingId = null;
          if (isConflict(error)) {
            // 外部归档/回收站：无法写入的草稿不能一直留着挡住轮询和后续操作。
            state.saveErrorId = null;
            state.dirtyId = null;
            state.pendingRefresh = false;
            await refreshFromDisk();
            showError('这张便签已在外部被归档或移到回收站，未保存的修改没有写入。', 'conflict');
            showToast('便签已在外部归档或移到回收站，正在显示最新状态');
            // 草稿已丢弃并载入外部最新状态，这次保存算处理完成，flush 不再误报失败。
            return true;
          }
          state.saveErrorId = id;
          if (state.dirtyId == null) state.dirtyId = id;
          showError(`保存失败：${errorText(error)}`, 'save');
          updateEditorMetaOnly();
          showToast('保存失败，请稍后重试');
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
    if (state.pendingRefresh && state.dirtyId == null) {
      state.pendingRefresh = false;
      await refreshFromDisk();
    }
    return true;
  }

  async function ensureSaved() {
    return flushDraft();
  }

  /// flush 入口：先等在途保存（含页面刚清掉 dirtyId 但 invoke 还没回来的情况），再决定是否还要保存。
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
      isSaving: () => state.savingId != null,
      save: saveNow,
    });
  }

  /* ------------------------------------------------------------------ */
  /* commands                                                           */
  /* ------------------------------------------------------------------ */

  async function newNote() {
    if (!(await ensureSaved())) return;
    try {
      const result = await invoke('create_note', { title: null, body: null, color: null, placement: null });
      state.filter = 'all';
      state.query = '';
      cancelSearchTimer();
      syncSearchUI();
      await refreshFromDisk({ selectId: result.note ? result.note.id : undefined });
      showToast('已新建便签，并贴到桌面');
    } catch (error) {
      showToast(`新建失败：${errorText(error)}`);
    }
  }

  async function setColor(noteId, color) {
    if (!(await ensureSaved())) return;
    try {
      await invoke('set_note_color', { id: noteId, color });
      await refreshFromDisk();
      showToast(`已换成「${COLOR_LABELS[color] || color}」`);
    } catch (error) {
      showToast(`换色失败：${errorText(error)}`);
    }
  }

  async function setPlacement(noteId, placement) {
    if (!(await ensureSaved())) return;
    try {
      await invoke('set_note_placement', { id: noteId, placement });
      await refreshFromDisk();
      showToast(placement === 'desktop' ? '已放到桌面层' : placement === 'float' ? '已设为悬浮' : '已隐藏这张便签');
    } catch (error) {
      showToast(`切换显示位置失败：${errorText(error)}`);
    }
  }

  async function changeArchive(noteId, archived) {
    if (!(await ensureSaved())) return;
    try {
      await invoke('archive_note', { id: noteId, archived });
      if (!archived) {
        state.filter = 'all';
        state.query = '';
        cancelSearchTimer();
        syncSearchUI();
      }
      await refreshFromDisk(archived ? {} : { selectId: noteId });
      showToast(archived ? '已归档，可在「已归档」里取回' : '已取回；显示位置已重置为隐藏');
    } catch (error) {
      showToast(`归档操作失败：${errorText(error)}`);
    }
  }

  async function trashNote(noteId) {
    if (!(await ensureSaved())) return;
    try {
      await invoke('trash_note', { id: noteId });
      await refreshFromDisk();
      showToast('已移到回收站，可以恢复');
    } catch (error) {
      showToast(`移到回收站失败：${errorText(error)}`);
    }
  }

  async function restoreNote(noteId) {
    if (!(await ensureSaved())) return;
    try {
      await invoke('restore_note', { id: noteId });
      state.filter = 'all';
      state.query = '';
      cancelSearchTimer();
      syncSearchUI();
      await refreshFromDisk({ selectId: noteId });
      showToast('已恢复；请重新选择显示位置');
    } catch (error) {
      showToast(`恢复失败：${errorText(error)}`);
    }
  }

  async function deleteForever(noteId) {
    try {
      await invoke('delete_note', { id: noteId });
      state.modal = null;
      renderModal();
      await refreshFromDisk();
      showToast('已永久删除');
    } catch (error) {
      showToast(`永久删除失败：${errorText(error)}`);
    }
  }

  /* ------------------------------------------------------------------ */
  /* modal                                                               */
  /* ------------------------------------------------------------------ */

  function openDeleteModal(noteId) {
    state.modal = { type: 'delete-forever', noteId };
    renderModal();
  }

  function closeModal() {
    state.modal = null;
    renderModal();
  }

  function renderModal() {
    const layer = $('#modalLayer');
    const shell = $('.manager-shell');
    if (!state.modal) {
      layer.hidden = true;
      layer.innerHTML = '';
      shell.inert = false;
      return;
    }
    const note = getNote(state.modal.noteId);
    const title = note ? displayTitle(note) : '这张便签';
    layer.hidden = false;
    layer.innerHTML = `
      <div class="modal-card" role="dialog" aria-modal="true" aria-labelledby="modalTitle" aria-describedby="modalText">
        <div class="modal-icon">${icon('trash')}</div>
        <h2 id="modalTitle">永久删除这张便签？</h2>
        <p id="modalText">“${escapeHtml(title)}”将被永久删除，之后无法恢复，内容也不会再保留。</p>
        <div class="modal-actions">
          <button type="button" class="btn-secondary" data-modal-action="cancel">取消</button>
          <button type="button" class="btn-danger" data-modal-action="confirm">永久删除</button>
        </div>
      </div>
    `;
    shell.inert = true;
    const cancel = layer.querySelector('[data-modal-action="cancel"]');
    if (cancel) cancel.focus();
  }

  /* ------------------------------------------------------------------ */
  /* events                                                              */
  /* ------------------------------------------------------------------ */

  function attachWindowListeners() {
    if (!listen) return;
    listen('notes-changed', (event) => {
      const source = event && event.payload && event.payload.source;
      if (source === 'manager') return;
      if (state.dirtyId != null || savePromise) {
        state.pendingRefresh = true;
        return;
      }
      void refreshFromDisk();
    }).catch((error) => {
      showToast(`无法监听便签变化：${errorText(error)}`);
    });
    listen('focus-note', (event) => {
      const id = event && event.payload && event.payload.id;
      if (id == null) return;
      void (async () => {
        if (!(await ensureSaved())) return;
        state.filter = 'all';
        state.query = '';
        state.selectedId = id;
        cancelSearchTimer();
        syncSearchUI();
        await refreshFromDisk({ selectId: id });
      })();
    }).catch(() => {});
    listen('flush-draft', (event) => {
      const token = event && event.payload && event.payload.token;
      if (token == null) return;
      void (async () => {
        let ok = false;
        let message = null;
        try {
          ok = await flushDraft();
          if (!ok) message = state.errorMessage || '草稿未保存';
        } catch (error) {
          message = errorText(error);
        }
        try {
          await invoke('report_draft_flush', { token, ok, error: message });
        } catch {
          // 主进程按超时处理；页面此时无法再回报。
        }
      })();
    }).catch(() => {});
    listen('flush-failed', (event) => {
      const message = (event && event.payload && event.payload.message) || '保存草稿失败';
      showError(message, state.dirtyId != null || state.savingId != null ? 'save' : 'flush');
      showToast(message);
    }).catch(() => {});
  }

  async function handleNav(filter) {
    if (state.filter === filter) return;
    if (!(await ensureSaved())) return;
    state.filter = filter;
    state.query = '';
    cancelSearchTimer();
    syncSearchUI();
    await refreshFromDisk();
  }

  async function selectNote(id) {
    if (String(state.selectedId) === String(id)) return;
    if (!(await ensureSaved())) return;
    if (!getNote(id)) return;
    state.selectedId = id;
    renderList();
    renderEditor();
  }

  async function clearSearch() {
    state.query = '';
    cancelSearchTimer();
    syncSearchUI();
    await refreshFromDisk();
    $('#searchInput').focus();
  }

  function onEditorInput(target) {
    const note = selectedNote();
    if (!note || note.archived || note.deleted) return;
    const field = target.id === 'titleInput' ? 'title' : 'body';
    note[field] = target.value;
    note.updatedAt = nowMs();
    state.dirtyId = note.id;
    state.saveErrorId = null;
    if (state.errorKind === 'save') clearError('save');
    scheduleSave();
    renderList();
    updateEditorMetaOnly();
  }

  function onEditorAction(action, note) {
    if (!note) return;
    if (action === 'archive') void changeArchive(note.id, true);
    if (action === 'unarchive') void changeArchive(note.id, false);
    if (action === 'trash') void trashNote(note.id);
    if (action === 'restore') void restoreNote(note.id);
    if (action === 'delete-forever') {
      void (async () => {
        if (!(await ensureSaved())) return;
        openDeleteModal(note.id);
      })();
    }
  }

  function bindStaticEvents() {
    $('#newNoteBtn').addEventListener('click', () => void newNote());
    $('#nav').addEventListener('click', (event) => {
      const filter = event.target.closest('[data-filter]') && event.target.closest('[data-filter]').dataset.filter;
      if (filter) void handleNav(filter);
    });
    $('#searchInput').addEventListener('input', (event) => {
      state.query = event.target.value;
      $('#searchClear').hidden = !state.query;
      cancelSearchTimer();
      state.searchTimer = setTimeout(() => {
        state.searchTimer = null;
        void refreshFromDisk({ syncSelection: state.dirtyId == null && !savePromise });
      }, 120);
    });
    $('#searchInput').addEventListener('keydown', (event) => {
      if (event.key === 'Escape' && state.query) {
        event.preventDefault();
        void clearSearch();
      }
    });
    $('#searchClear').addEventListener('click', () => void clearSearch());
    $('#noteList').addEventListener('click', (event) => {
      const card = event.target.closest('[data-note-id]');
      if (card) void selectNote(card.dataset.noteId);
    });
    $('#editorPane').addEventListener('input', (event) => {
      if (event.target.id === 'titleInput' || event.target.id === 'bodyInput') onEditorInput(event.target);
    });
    $('#editorPane').addEventListener('click', (event) => {
      const note = selectedNote();
      if (!note) {
        const action = event.target.closest('[data-empty-action]') && event.target.closest('[data-empty-action]').dataset.emptyAction;
        if (action === 'new') void newNote();
        if (action === 'clear-search') void clearSearch();
        if (action === 'retry') void refreshFromDisk();
        return;
      }
      const emptyAction = event.target.closest('[data-empty-action]');
      if (emptyAction) {
        if (emptyAction.dataset.emptyAction === 'new') void newNote();
        if (emptyAction.dataset.emptyAction === 'clear-search') void clearSearch();
        if (emptyAction.dataset.emptyAction === 'retry') void refreshFromDisk();
        return;
      }
      const placementButton = event.target.closest('[data-placement]');
      if (placementButton) {
        void setPlacement(note.id, placementButton.dataset.placement);
        return;
      }
      const colorButton = event.target.closest('[data-color]');
      if (colorButton) {
        if (!note.archived && !note.deleted) void setColor(note.id, colorButton.dataset.color);
        return;
      }
      const actionButton = event.target.closest('[data-editor-action]');
      if (actionButton) onEditorAction(actionButton.dataset.editorAction, note);
    });
    $('#modalLayer').addEventListener('click', (event) => {
      if (event.target === $('#modalLayer')) {
        closeModal();
        return;
      }
      const action = event.target.closest('[data-modal-action]') && event.target.closest('[data-modal-action]').dataset.modalAction;
      if (!action) return;
      if (action === 'cancel') {
        closeModal();
        return;
      }
      if (action === 'confirm' && state.modal && state.modal.type === 'delete-forever') {
        const noteId = state.modal.noteId;
        void deleteForever(noteId);
      }
    });
    $('#fatalRetry').addEventListener('click', () => {
      if (state.errorKind === 'save') {
        void saveNow();
        return;
      }
      if (state.errorKind === 'conflict' || state.errorKind === 'flush') clearError();
      void refreshFromDisk();
    });
    $('#fatalDiscard').addEventListener('click', () => {
      const button = $('#fatalDiscard');
      if (button) button.disabled = true;
      void invoke('force_quit').catch((error) => {
        if (button) button.disabled = false;
        showToast(`强制退出失败：${errorText(error)}`);
      });
    });
    document.addEventListener('keydown', (event) => {
      if (event.key === 'Escape') {
        if (state.modal) {
          closeModal();
          return;
        }
        if (state.query) {
          void clearSearch();
          return;
        }
      }
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'n' && !state.modal) {
        event.preventDefault();
        void newNote();
      }
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'f' && !state.modal) {
        event.preventDefault();
        $('#searchInput').focus();
      }
    });
    window.addEventListener('blur', () => {
      if (state.dirtyId != null) void saveNow();
    });
    window.addEventListener('focus', () => {
      if (state.dirtyId == null && !savePromise && !state.modal) void refreshFromDisk();
    });
  }

  async function boot() {
    renderSidebar();
    if (!invoke) {
      state.loading = false;
      showError('此页面只能在灵魂便签应用里打开。', 'load');
      renderSidebar();
      renderList();
      renderEditor();
      return;
    }
    bindStaticEvents();
    attachWindowListeners();
    await refreshFromDisk();
  }

  void boot();
})();
