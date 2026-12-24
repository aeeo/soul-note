import assert from 'node:assert/strict';

// 测试文件是 ESM；save-gate.js 在浏览器里是 classic script，
// 这里动态 import 后从 globalThis 取它挂上的 API。
await import('../web/save-gate.js');
const { flushDraft } = globalThis.SoulNoteSaveGate;

let passed = 0;

async function test(name, run) {
  await run();
  passed += 1;
  console.log(`ok - ${name}`);
}

await test('flush waits for an in-flight save that already cleared dirty', async () => {
  let resolveSave;
  let savePromise = new Promise((resolve) => {
    resolveSave = resolve;
  });
  let saving = true;
  let saveCalls = 0;
  let settled = false;
  const result = flushDraft({
    getSavePromise: () => savePromise,
    isSaving: () => saving,
    save: async () => {
      saveCalls += 1;
      return true;
    },
  });
  result.then(() => {
    settled = true;
  });
  await Promise.resolve();
  assert.equal(settled, false, 'flush must not report success while a save is in flight');
  assert.equal(saveCalls, 0, 'flush must not call save before the in-flight save settles');

  saving = false;
  savePromise = null;
  resolveSave(true);
  assert.equal(await result, true);
  assert.equal(saveCalls, 1, 'flush must re-check dirty after the in-flight save settles');
});

await test('flush reports the follow-up save failure after an in-flight failure', async () => {
  let resolveSave;
  let savePromise = new Promise((resolve) => {
    resolveSave = resolve;
  });
  let saving = true;
  let saveCalls = 0;
  const result = flushDraft({
    getSavePromise: () => savePromise,
    isSaving: () => saving,
    save: async () => {
      saveCalls += 1;
      return false;
    },
  });
  await Promise.resolve();
  saving = false;
  savePromise = null;
  resolveSave(false);
  assert.equal(await result, false);
  assert.equal(saveCalls, 1);
});

await test('flush waits while the saving flag is still set', async () => {
  let checks = 0;
  let saveCalls = 0;
  const result = flushDraft({
    getSavePromise: () => null,
    isSaving: () => {
      checks += 1;
      return checks < 2;
    },
    save: async () => {
      saveCalls += 1;
      return true;
    },
    sleep: async () => {},
  });
  assert.equal(await result, true);
  assert.equal(saveCalls, 1);
});

await test('flush fails if the in-flight save promise rejects', async () => {
  let rejectSave;
  const savePromise = new Promise((_, reject) => {
    rejectSave = reject;
  });
  let saveCalls = 0;
  const result = flushDraft({
    getSavePromise: () => savePromise,
    isSaving: () => false,
    save: async () => {
      saveCalls += 1;
      return true;
    },
  });
  rejectSave(new Error('boom'));
  assert.equal(await result, false);
  assert.equal(saveCalls, 0);
});

console.log(`${passed} save-gate tests passed`);
