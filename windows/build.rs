//! 构建脚本：从 macOS 的 Version.swift 读取版本号，作为三处版本的唯一事实源。
//!
//! 只有启用 `gui` feature 时才调用 `tauri_build::build()`；CLI 与测试不生成 Tauri 资源。

use std::fs;
use std::path::PathBuf;

fn version_from_swift(text: &str) -> Option<String> {
    text.lines().find_map(|line| {
        let rest = line.trim().strip_prefix("public static let value = \"")?;
        rest.strip_suffix('"').map(str::to_string)
    })
}

fn main() {
    let manifest = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR"));
    let version_path = manifest.join("../Sources/SoulNoteCore/Version.swift");
    println!("cargo:rerun-if-changed={}", version_path.display());

    let text = fs::read_to_string(&version_path)
        .unwrap_or_else(|err| panic!("读取 {} 失败：{err}", version_path.display()));
    let version = version_from_swift(&text).unwrap_or_else(|| {
        panic!(
            "未能在 {} 中找到 Version.swift 的版本号",
            version_path.display()
        )
    });
    println!("cargo:rustc-env=SOUL_NOTE_VERSION={version}");

    let cargo_version = std::env::var("CARGO_PKG_VERSION").expect("CARGO_PKG_VERSION");
    assert_eq!(
        cargo_version, version,
        "windows/Cargo.toml 的 version 与 Version.swift（{version}）不一致"
    );

    let conf_path = manifest.join("tauri.conf.json");
    println!("cargo:rerun-if-changed={}", conf_path.display());
    if let Ok(conf_text) = fs::read_to_string(&conf_path) {
        let conf: serde_json::Value = serde_json::from_str(&conf_text)
            .unwrap_or_else(|err| panic!("解析 {} 失败：{err}", conf_path.display()));
        let conf_version = conf
            .get("version")
            .and_then(|value| value.as_str())
            .unwrap_or("");
        assert_eq!(
            conf_version, version,
            "tauri.conf.json 的 version 与 Version.swift（{version}）不一致"
        );
    }

    if std::env::var_os("CARGO_FEATURE_GUI").is_some() {
        tauri_build::build();
    }
}
