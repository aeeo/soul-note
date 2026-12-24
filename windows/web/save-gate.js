/*
 * 保存门：flush 必须等在途保存结束后再看 dirty。
 *
 * 自动保存会在 await invoke 之前先清掉 dirty，此时另一个 flush 直接调用 saveNow
 * 会看到 dirty=false 并误报成功。页面以 classic script 加载，Node 测试可直接 require。
 */
(function (root, factory) {
  'use strict';
  const api = factory();
  if (root) root.SoulNoteSaveGate = api;
  if (typeof module === 'object' && module.exports) {
    module.exports = api;
  }
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';

  async function flushDraft(options) {
    const { getSavePromise, isSaving, save } = options;
    const pause = options.sleep || ((ms) => new Promise((resolve) => setTimeout(resolve, ms || 0)));

    for (;;) {
      const pending = getSavePromise();
      if (pending) {
        try {
          await pending;
        } catch {
          return false;
        }
        continue;
      }
      if (isSaving()) {
        await pause(0);
        continue;
      }
      return save();
    }
  }

  return { flushDraft };
});
