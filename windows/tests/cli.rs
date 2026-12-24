use serde_json::Value;
use std::fs;
use std::path::PathBuf;
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};

fn temp_dir(label: &str) -> PathBuf {
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("clock")
        .as_nanos();
    let dir = std::env::temp_dir().join(format!(
        "soul-note-cli-{label}-{}-{stamp}",
        std::process::id()
    ));
    fs::create_dir_all(&dir).expect("create temp dir");
    dir
}

fn run(data_dir: &std::path::Path, args: &[&str]) -> (i32, Value) {
    let output = Command::new(env!("CARGO_BIN_EXE_soul-note-cli"))
        .args(args)
        .env("SOUL_NOTE_DATA_DIR", data_dir)
        .output()
        .expect("run cli");
    let stdout = String::from_utf8_lossy(&output.stdout);
    let value: Value = serde_json::from_str(stdout.trim()).expect("cli outputs JSON");
    (output.status.code().unwrap_or(-1), value)
}

#[test]
fn cli_round_trip_and_error_json() {
    let dir = temp_dir("roundtrip");
    let (code, status) = run(&dir, &["status"]);
    assert_eq!(code, 0);
    assert_eq!(status["ok"], true);
    assert_eq!(status["app"], "space.soul.note");
    let expected_platform = if cfg!(windows) {
        "win32"
    } else if cfg!(target_os = "macos") {
        "darwin"
    } else {
        std::env::consts::OS
    };
    assert_eq!(status["platform"], expected_platform);
    assert_eq!(status["counts"]["all"], 0);

    let (code, created) = run(
        &dir,
        &[
            "create",
            "--title",
            "命令行便签",
            "--body",
            "正文",
            "--color",
            "lilac",
            "--placement",
            "float",
        ],
    );
    assert_eq!(code, 0);
    let id = created["note"]["id"].as_u64().expect("id");
    assert_eq!(created["note"]["title"], "命令行便签");
    assert_eq!(created["note"]["color"], "lilac");
    assert_eq!(created["note"]["placement"], "float");

    let (code, listed) = run(&dir, &["list", "--filter", "desktop"]);
    assert_eq!(code, 0);
    assert_eq!(listed["notes"].as_array().expect("notes").len(), 1);
    assert_eq!(listed["notes"][0]["id"], id);
    let before_revision = listed["revision"].as_u64().expect("revision");

    let (code, updated) = run(
        &dir,
        &[
            "update",
            &id.to_string(),
            "--title",
            "改过的标题",
            "--body",
            "改过的正文",
            "--color",
            "rose",
            "--placement",
            "float",
        ],
    );
    assert_eq!(code, 0);
    assert_eq!(updated["note"]["title"], "改过的标题");
    assert_eq!(updated["note"]["body"], "改过的正文");
    assert_eq!(updated["note"]["color"], "rose");
    assert_eq!(updated["note"]["placement"], "float");
    assert_eq!(updated["revision"], before_revision + 1);
    let (code, got) = run(&dir, &["get", &id.to_string()]);
    assert_eq!(code, 0);
    assert_eq!(got["note"]["title"], "改过的标题");
    assert_eq!(got["counts"]["all"], 1);
    assert_eq!(got["counts"]["desktop"], 1);

    let (code, cleared) = run(
        &dir,
        &[
            "update",
            &id.to_string(),
            "--title",
            "",
            "--body",
            "",
            "--json",
        ],
    );
    assert_eq!(code, 0);
    assert_eq!(cleared["note"]["title"], "");
    assert_eq!(cleared["note"]["body"], "");

    let (code, flagged) = run(
        &dir,
        &["create", "--title", "--json", "--body", "", "--json"],
    );
    assert_eq!(code, 0);
    assert_eq!(flagged["note"]["title"], "--json");
    assert_eq!(flagged["note"]["body"], "");

    let (code, trashed) = run(&dir, &["trash", &id.to_string()]);
    assert_eq!(code, 0);
    assert_eq!(trashed["note"]["deleted"], true);
    let (code, refused) = run(&dir, &["delete", &id.to_string()]);
    assert_eq!(code, 2);
    assert_eq!(refused["ok"], false);
    assert_eq!(refused["error"]["code"], "bad-request");
    let (code, deleted) = run(&dir, &["delete", &id.to_string(), "--yes"]);
    assert_eq!(code, 0);
    assert_eq!(deleted["deletedId"], id);
    let (code, missing) = run(&dir, &["get", &id.to_string()]);
    assert_eq!(code, 1);
    assert_eq!(missing["error"]["code"], "not-found");

    let _ = fs::remove_dir_all(&dir);
}
