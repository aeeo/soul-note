//! soul-note-cli：所有命令输出 JSON；错误也输出 `{version,ok,error}`。
//!
//! 用法与 macOS 的 `soul-note-cli` 保持一致，MCP helper 只通过这里读写便签。

use crate::model::{counts_of, NoteColor, NoteError, NoteFilter, NotePlacement};
use crate::store::NoteStore;
use crate::{APP_ID, SHAPE, VERSION};
use serde_json::{json, Value};

fn platform_name() -> &'static str {
    #[cfg(windows)]
    {
        "win32"
    }
    #[cfg(target_os = "macos")]
    {
        "darwin"
    }
    #[cfg(not(any(windows, target_os = "macos")))]
    {
        std::env::consts::OS
    }
}

const USAGE: &str = "\
soul-note-cli — 灵魂便签的命令行入口（JSON 输出）

用法：
  soul-note-cli list [--filter all|desktop|archived|trash] [--query 文字]
  soul-note-cli get <id>
  soul-note-cli create [--title 标题] [--body 正文] [--color amber|sage|sky|rose|lilac] [--placement desktop|float|hidden]
  soul-note-cli update <id> [--title 标题] [--body 正文] [--color 颜色] [--placement 位置]
  soul-note-cli archive <id>
  soul-note-cli unarchive <id>
  soul-note-cli trash <id>
  soul-note-cli restore <id>
  soul-note-cli delete <id> --yes
  soul-note-cli status

  --json 为兼容调用方而接受，所有命令本来就输出 JSON。
";

struct Failure {
    error: NoteError,
    exit_code: i32,
}

impl Failure {
    fn usage(message: impl Into<String>) -> Self {
        Self {
            error: NoteError::bad_request(message),
            exit_code: 2,
        }
    }
}

impl From<NoteError> for Failure {
    fn from(error: NoteError) -> Self {
        Self {
            error,
            exit_code: 1,
        }
    }
}

fn print_json(value: &Value) {
    match serde_json::to_string(value) {
        Ok(text) => println!("{text}"),
        Err(error) => eprintln!("[soul-note-cli] 输出 JSON 失败：{error}"),
    }
}

fn note_result(note: &crate::model::Note, view: &crate::model::StoreView) -> Value {
    json!({
        "version": 1,
        "ok": true,
        "note": note,
        "revision": view.revision,
        "counts": view.counts,
    })
}

fn take_value(args: &[String], index: &mut usize, flag: &str) -> Result<String, Failure> {
    let value = args
        .get(*index + 1)
        .ok_or_else(|| Failure::usage(format!("{flag} 后面缺值")))?;
    *index += 1;
    Ok(value.clone())
}

fn parse_id(args: &[String], index: &mut usize) -> Result<u64, Failure> {
    let raw = args
        .get(*index)
        .ok_or_else(|| Failure::usage("缺少便签 id"))?;
    let id = raw
        .parse::<u64>()
        .ok()
        .filter(|id| *id > 0)
        .ok_or_else(|| Failure::usage(format!("便签 id 必须是正整数：{raw}")))?;
    *index += 1;
    Ok(id)
}

fn run_command(args: &[String]) -> Result<Value, Failure> {
    let store = NoteStore::open()?;
    let command = args.first().map(String::as_str).unwrap_or("");
    let mut index = 1;
    match command {
        "list" => {
            let mut filter = NoteFilter::All;
            let mut query: Option<String> = None;
            while index < args.len() {
                match args[index].as_str() {
                    "--filter" => {
                        let value = take_value(args, &mut index, "--filter")?;
                        filter = NoteFilter::parse(&value)?;
                    }
                    "--query" => {
                        query = Some(take_value(args, &mut index, "--query")?);
                    }
                    other => return Err(Failure::usage(format!("未知参数：{other}"))),
                }
                index += 1;
            }
            let view = store.list(filter, query.as_deref())?;
            Ok(json!({
                "version": 1,
                "ok": true,
                "filter": filter.as_str(),
                "query": query,
                "revision": view.revision,
                "counts": view.counts,
                "notes": view.notes,
            }))
        }
        "get" => {
            let id = parse_id(args, &mut index)?;
            if index < args.len() {
                return Err(Failure::usage(format!("未知参数：{}", args[index])));
            }
            let note = store.get(id)?;
            let view = store.snapshot()?;
            let mut value = note_result(&note, &view);
            value.as_object_mut().map(|object| object.remove("counts"));
            Ok(value)
        }
        "create" => {
            let mut title = String::new();
            let mut body = String::new();
            let mut color = NoteColor::Amber;
            let mut placement = NotePlacement::Desktop;
            while index < args.len() {
                match args[index].as_str() {
                    "--title" => title = take_value(args, &mut index, "--title")?,
                    "--body" => body = take_value(args, &mut index, "--body")?,
                    "--color" => {
                        color = NoteColor::parse(&take_value(args, &mut index, "--color")?)?;
                    }
                    "--placement" => {
                        placement =
                            NotePlacement::parse(&take_value(args, &mut index, "--placement")?)?;
                    }
                    other => return Err(Failure::usage(format!("未知参数：{other}"))),
                }
                index += 1;
            }
            let (note, view) = store.create(&title, &body, color, placement)?;
            Ok(note_result(&note, &view))
        }
        "update" => {
            let id = parse_id(args, &mut index)?;
            let mut title: Option<String> = None;
            let mut body: Option<String> = None;
            let mut color: Option<NoteColor> = None;
            let mut placement: Option<NotePlacement> = None;
            while index < args.len() {
                match args[index].as_str() {
                    "--title" => title = Some(take_value(args, &mut index, "--title")?),
                    "--body" => body = Some(take_value(args, &mut index, "--body")?),
                    "--color" => {
                        color = Some(NoteColor::parse(&take_value(args, &mut index, "--color")?)?);
                    }
                    "--placement" => {
                        placement = Some(NotePlacement::parse(&take_value(
                            args,
                            &mut index,
                            "--placement",
                        )?)?);
                    }
                    other => return Err(Failure::usage(format!("未知参数：{other}"))),
                }
                index += 1;
            }
            if title.is_none() && body.is_none() && color.is_none() && placement.is_none() {
                return Err(Failure::usage(
                    "update 至少提供 --title / --body / --color / --placement 之一",
                ));
            }
            if title.is_some() || body.is_some() {
                let (_, _) = store.update_text(id, title.as_deref(), body.as_deref())?;
            }
            if let Some(color) = color {
                store.set_color(id, color)?;
            }
            if let Some(placement) = placement {
                store.set_placement(id, placement)?;
            }
            let note = store.get(id)?;
            let view = store.snapshot()?;
            Ok(note_result(&note, &view))
        }
        "archive" | "unarchive" | "trash" | "restore" => {
            let id = parse_id(args, &mut index)?;
            if index < args.len() {
                return Err(Failure::usage(format!("未知参数：{}", args[index])));
            }
            let (note, view) = match command {
                "archive" => store.set_archived(id, true)?,
                "unarchive" => store.set_archived(id, false)?,
                "trash" => store.trash(id)?,
                _ => store.restore(id)?,
            };
            Ok(note_result(&note, &view))
        }
        "delete" => {
            let id = parse_id(args, &mut index)?;
            let mut confirmed = false;
            while index < args.len() {
                match args[index].as_str() {
                    "--yes" => confirmed = true,
                    other => return Err(Failure::usage(format!("未知参数：{other}"))),
                }
                index += 1;
            }
            if !confirmed {
                return Err(Failure::usage("永久删除必须带 --yes"));
            }
            let view = store.delete(id)?;
            Ok(json!({
                "version": 1,
                "ok": true,
                "deletedId": id,
                "revision": view.revision,
                "counts": view.counts,
            }))
        }
        "status" => {
            if index < args.len() {
                return Err(Failure::usage(format!("未知参数：{}", args[index])));
            }
            let loaded = store.load()?;
            Ok(json!({
                "ok": true,
                "app": APP_ID,
                "shape": SHAPE,
                "platform": platform_name(),
                "version": VERSION,
                "dataDir": store.data_dir().display().to_string(),
                "revision": loaded.revision,
                "counts": counts_of(&loaded.notes),
            }))
        }
        "" => Err(Failure::usage("缺少命令")),
        other => Err(Failure::usage(format!("未知命令：{other}"))),
    }
}

fn value_flags(command: &str) -> &'static [&'static str] {
    match command {
        "list" => &["--filter", "--query"],
        "create" | "update" => &["--title", "--body", "--color", "--placement"],
        _ => &[],
    }
}

/// 去掉 `--json` 开关，但保留选项值：`--title ""` 和 `--title --json` 都是合法值。
fn strip_json_flags(args: Vec<String>, command: &str) -> Vec<String> {
    let flags = value_flags(command);
    let mut output = Vec::with_capacity(args.len());
    let mut index = 0;
    while index < args.len() {
        let argument = args[index].clone();
        if argument == "--json" {
            index += 1;
            continue;
        }
        output.push(argument.clone());
        if flags.iter().any(|flag| *flag == argument.as_str()) && index + 1 < args.len() {
            output.push(args[index + 1].clone());
            index += 2;
        } else {
            index += 1;
        }
    }
    output
}

pub fn run(raw_args: Vec<String>) -> i32 {
    let mut args = raw_args;
    while args.first().map(String::as_str) == Some("--json") {
        args.remove(0);
    }
    if args.is_empty() {
        eprintln!("{USAGE}");
        return 2;
    }
    match args.first().map(String::as_str) {
        Some("-h") | Some("--help") => {
            print!("{USAGE}");
            return 0;
        }
        Some("--version") => {
            println!("{VERSION}");
            return 0;
        }
        _ => {}
    }
    let command = args.remove(0);
    let rest = strip_json_flags(args, &command);
    let mut normalized = Vec::with_capacity(rest.len() + 1);
    normalized.push(command);
    normalized.extend(rest);
    match run_command(&normalized) {
        Ok(value) => {
            print_json(&value);
            0
        }
        Err(failure) => {
            print_json(&json!({
                "version": 1,
                "ok": false,
                "error": &failure.error,
            }));
            failure.exit_code
        }
    }
}
