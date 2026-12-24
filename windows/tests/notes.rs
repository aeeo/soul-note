use soul_note_core::model::{NoteColor, NoteError, NoteFilter, NotePlacement, NoteWindow};
use soul_note_core::store::NoteStore;
use std::fs;
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

fn temp_dir(label: &str) -> PathBuf {
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("clock")
        .as_nanos();
    let dir = std::env::temp_dir().join(format!(
        "soul-note-test-{label}-{}-{stamp}",
        std::process::id()
    ));
    fs::create_dir_all(&dir).expect("create temp dir");
    dir
}

fn store(label: &str) -> (NoteStore, PathBuf) {
    let dir = temp_dir(label);
    let store = NoteStore::from_dir(&dir).expect("open store");
    (store, dir)
}

fn cleanup(dir: &std::path::Path) {
    let _ = fs::remove_dir_all(dir);
}

#[test]
fn create_update_search_and_filter() {
    let (store, dir) = store("crud");
    let (first, view) = store
        .create(
            "买咖啡豆",
            "燕麦奶和柠檬",
            NoteColor::Amber,
            NotePlacement::Desktop,
        )
        .expect("create first");
    assert_eq!(first.id, 1);
    assert_eq!(view.counts.all, 1);
    assert_eq!(view.counts.desktop, 1);
    let (second, _) = store
        .create(
            "读书摘录",
            "我们塑造工具，此后工具塑造我们。",
            NoteColor::Sage,
            NotePlacement::Float,
        )
        .expect("create second");
    assert_eq!(second.id, 2);
    let (hidden, _) = store
        .create(
            "隐藏条目",
            "咖啡 只在这张便签里",
            NoteColor::Sky,
            NotePlacement::Hidden,
        )
        .expect("create hidden");
    assert_eq!(hidden.placement, NotePlacement::Hidden);

    let all = store.list(NoteFilter::All, None).expect("list all");
    assert_eq!(all.notes.len(), 3);
    assert_eq!(all.counts.all, 3);
    assert_eq!(all.counts.desktop, 2);
    let desktop = store.list(NoteFilter::Desktop, None).expect("list desktop");
    assert_eq!(desktop.notes.len(), 2);
    let matched = store.list(NoteFilter::All, Some("咖啡")).expect("search");
    assert_eq!(matched.notes.len(), 2);
    let matched_two = store
        .list(NoteFilter::All, Some("咖啡 柠檬"))
        .expect("multi term search");
    assert_eq!(matched_two.notes.len(), 1);
    assert_eq!(matched_two.notes[0].title, "买咖啡豆");

    let (updated, view) = store
        .update_text(first.id, Some("改过的标题"), Some("改过的正文"))
        .expect("update text");
    assert_eq!(updated.title, "改过的标题");
    assert!(updated.updated_at >= first.updated_at);
    assert_eq!(view.revision, all.revision + 1);
    let (colored, _) = store
        .set_color(first.id, NoteColor::Rose)
        .expect("set color");
    assert_eq!(colored.color, NoteColor::Rose);
    let (placed, _) = store
        .set_placement(first.id, NotePlacement::Float)
        .expect("set placement");
    assert_eq!(placed.placement, NotePlacement::Float);
    cleanup(&dir);
}

#[test]
fn archive_trash_restore_and_permanent_delete() {
    let (store, dir) = store("lifecycle");
    let (note, _) = store
        .create("标题", "正文", NoteColor::Amber, NotePlacement::Desktop)
        .expect("create");
    let error = store
        .delete(note.id)
        .expect_err("active notes must go through trash first");
    assert_eq!(error.code, "conflict");
    let (archived, view) = store.set_archived(note.id, true).expect("archive");
    assert!(archived.archived);
    assert_eq!(archived.placement, NotePlacement::Hidden);
    assert_eq!(view.counts.archived, 1);
    assert_eq!(view.counts.desktop, 0);
    assert!(store.update_text(note.id, Some("不能改"), None).is_err());
    let (unarchived, _) = store.set_archived(note.id, false).expect("unarchive");
    assert!(!unarchived.archived);
    assert_eq!(unarchived.placement, NotePlacement::Hidden);

    let (trashed, view) = store.trash(note.id).expect("trash");
    assert!(trashed.deleted);
    assert_eq!(view.counts.trash, 1);
    let (restored, _) = store.restore(note.id).expect("restore");
    assert!(!restored.deleted);
    assert_eq!(restored.placement, NotePlacement::Hidden);
    let error = store.restore(note.id).expect_err("restore requires trash");
    assert_eq!(error.code, "conflict");
    store.trash(note.id).expect("trash again");
    let view = store.delete(note.id).expect("delete forever");
    assert!(view.notes.iter().all(|entry| entry.id != note.id));
    assert!(matches!(
        store.get(note.id),
        Err(NoteError {
            code: "not-found",
            ..
        })
    ));
    cleanup(&dir);
}

#[test]
fn validation_and_corrupt_file_are_not_overwritten() {
    let (store, dir) = store("validation");
    let error = store
        .create(
            &"字".repeat(201),
            "",
            NoteColor::Amber,
            NotePlacement::Desktop,
        )
        .expect_err("title limit");
    assert_eq!(error.code, "invalid");
    let error = store
        .create(
            "",
            &"字".repeat(100_001),
            NoteColor::Amber,
            NotePlacement::Desktop,
        )
        .expect_err("body limit");
    assert_eq!(error.code, "invalid");

    let path = dir.join("notes.json");
    fs::write(&path, "{broken").expect("write corrupt store");
    let error = store.load().expect_err("corrupt store must fail");
    assert_eq!(error.code, "corrupt");
    let error = store
        .create("新标题", "", NoteColor::Amber, NotePlacement::Desktop)
        .expect_err("corrupt store blocks writes");
    assert_eq!(error.code, "corrupt");
    assert_eq!(
        fs::read_to_string(&path).expect("read corrupt store"),
        "{broken"
    );

    fs::write(&path, b"\xff\xfe\x00").expect("write invalid utf8 store");
    let error = store.load().expect_err("invalid UTF-8 store must fail");
    assert_eq!(error.code, "corrupt");
    assert_eq!(
        fs::read(&path).expect("read invalid utf8 store"),
        vec![0xff, 0xfe, 0x00]
    );

    let missing_version = r#"{"nextId":0,"revision":0,"notes":[]}"#;
    fs::write(&path, missing_version).expect("write missing version store");
    let error = store.load().expect_err("missing version store must fail");
    assert_eq!(error.code, "corrupt");
    assert_eq!(
        fs::read_to_string(&path).expect("read missing version store"),
        missing_version
    );

    for (label, raw) in [
        (
            "notes: null",
            r#"{"version":1,"nextId":0,"revision":0,"notes":null}"#,
        ),
        (
            "nextId: null",
            r#"{"version":1,"nextId":null,"revision":0,"notes":[]}"#,
        ),
        (
            "revision: null",
            r#"{"version":1,"nextId":0,"revision":null,"notes":[]}"#,
        ),
        ("missing notes", r#"{"version":1,"nextId":0,"revision":0}"#),
        ("missing nextId", r#"{"version":1,"revision":0,"notes":[]}"#),
        ("missing revision", r#"{"version":1,"nextId":0,"notes":[]}"#),
    ] {
        fs::write(&path, raw).expect("write invalid root store");
        let error = store.load().expect_err("invalid root field must fail");
        assert_eq!(error.code, "corrupt", "{label}");
        let error = store
            .create("新标题", "", NoteColor::Amber, NotePlacement::Desktop)
            .expect_err("invalid root field blocks writes");
        assert_eq!(error.code, "corrupt", "{label}");
        assert_eq!(
            fs::read_to_string(&path).expect("read invalid root store"),
            raw,
            "{label}"
        );
    }
    cleanup(&dir);
}

#[test]
fn update_is_one_revision_transaction() {
    let (store, dir) = store("update-transaction");
    let (created, base) = store
        .create("旧标题", "旧正文", NoteColor::Amber, NotePlacement::Desktop)
        .expect("create");
    let (updated, view) = store
        .update(
            created.id,
            Some("新标题"),
            Some("新正文"),
            Some(NoteColor::Rose),
            Some(NotePlacement::Float),
        )
        .expect("update all fields");
    assert_eq!(view.revision, base.revision + 1);
    assert_eq!(updated.title, "新标题");
    assert_eq!(updated.body, "新正文");
    assert_eq!(updated.color, NoteColor::Rose);
    assert_eq!(updated.placement, NotePlacement::Float);

    let before = store.load().expect("load before invalid update");
    let error = store
        .update(
            created.id,
            Some(&"字".repeat(201)),
            None,
            Some(NoteColor::Sage),
            Some(NotePlacement::Hidden),
        )
        .expect_err("invalid title must reject the whole update");
    assert_eq!(error.code, "invalid");
    assert_eq!(store.load().expect("load after invalid update"), before);

    store
        .set_archived(created.id, true)
        .expect("archive before update");
    let archived = store.load().expect("load archived");
    let error = store
        .update(
            created.id,
            Some("不能写入"),
            Some("不能写入"),
            Some(NoteColor::Sky),
            Some(NotePlacement::Desktop),
        )
        .expect_err("archived note update must conflict");
    assert_eq!(error.code, "conflict");
    assert_eq!(store.load().expect("load after conflict"), archived);
    cleanup(&dir);
}

#[test]
fn concurrent_archive_and_update_never_leaves_partial_fields() {
    let (store, dir) = store("update-concurrency");
    for index in 0..24 {
        let original_title = format!("原始标题 {index}");
        let (created, _) = store
            .create(
                &original_title,
                "原始正文",
                NoteColor::Amber,
                NotePlacement::Desktop,
            )
            .expect("create");
        std::thread::scope(|scope| {
            scope.spawn(|| {
                let result = store.update(
                    created.id,
                    Some("新标题"),
                    Some("新正文"),
                    Some(NoteColor::Rose),
                    Some(NotePlacement::Float),
                );
                if let Err(error) = result {
                    assert_eq!(error.code, "conflict", "unexpected update error");
                }
            });
            scope.spawn(|| {
                store
                    .set_archived(created.id, true)
                    .expect("archive must succeed");
            });
        });
        let loaded = store.load().expect("load final store");
        let note = loaded
            .notes
            .iter()
            .find(|note| note.id == created.id)
            .expect("note still exists");
        assert!(note.archived);
        let all_new =
            note.title == "新标题" && note.body == "新正文" && note.color == NoteColor::Rose;
        let all_old = note.title == original_title
            && note.body == "原始正文"
            && note.color == NoteColor::Amber;
        assert!(all_new || all_old, "update left partial fields");
    }
    cleanup(&dir);
}

#[test]
fn window_geometry_persists_without_content_revision() {
    let (store, dir) = store("geometry");
    let (note, view) = store
        .create("位置", "", NoteColor::Amber, NotePlacement::Desktop)
        .expect("create");
    let frame = NoteWindow {
        x: 120.0,
        y: 88.0,
        width: 300.0,
        height: 280.0,
    };
    let saved = store
        .set_window(note.id, frame.clone())
        .expect("set window");
    assert_eq!(saved.window, Some(frame));
    let after = store.load().expect("load");
    assert_eq!(after.revision, view.revision);
    assert_eq!(after.notes[0].window, saved.window);
    let error = store
        .set_window(
            note.id,
            NoteWindow {
                width: 0.0,
                y: 0.0,
                x: 0.0,
                height: 10.0,
            },
        )
        .expect_err("zero width invalid");
    assert_eq!(error.code, "invalid");
    cleanup(&dir);
}
