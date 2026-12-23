//! 灵魂便签的 MCP 适配程序（stdio）。
//!
//! 只做 MCP 协议与 `soul-note-cli` 之间的一次调用转换；业务实现和真实状态都在应用里
//! （macOS 是 Swift，Windows 是 Rust）。它不启动后台服务，也不监听网络端口。

use std::path::PathBuf;
use std::process::Command;

use rmcp::handler::server::router::tool::ToolRouter;
use rmcp::handler::server::wrapper::Parameters;
use rmcp::schemars::JsonSchema;
use rmcp::{tool, tool_handler, tool_router, ServerHandler, ServiceExt};
use serde::Deserialize;

const CLI_NAME: &str = "soul-note-cli";

fn requested(flag: &str) -> bool {
    std::env::args().skip(1).any(|argument| argument == flag)
}

#[derive(Clone)]
struct Server {
    tool_router: ToolRouter<Self>,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct EmptyArgs {}

#[derive(Debug, Deserialize, JsonSchema)]
struct ListArgs {
    /// all（默认，未归档、未删除）、desktop（正在桌面显示）、archived 或 trash
    filter: Option<String>,
    /// 同时搜索标题与正文；空格分隔的每个词都要命中
    query: Option<String>,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct IdArgs {
    id: u64,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct CreateArgs {
    title: Option<String>,
    body: Option<String>,
    /// amber（默认）/ sage / sky / rose / lilac
    color: Option<String>,
    /// desktop（默认，桌面层）/ float（悬浮）/ hidden
    placement: Option<String>,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct UpdateArgs {
    id: u64,
    title: Option<String>,
    body: Option<String>,
    color: Option<String>,
    placement: Option<String>,
}

#[derive(Debug, Deserialize, JsonSchema)]
struct DeleteArgs {
    id: u64,
    /// 永久删除必须显式为 true；否则返回 needsConfirm，不删除任何内容
    confirm: bool,
}

impl Server {
    fn new() -> Self {
        Self {
            tool_router: Self::tool_router(),
        }
    }
}

#[tool_router]
impl Server {
    #[tool(
        name = "soulnote_list",
        description = "列出本机便签，可按 all/desktop/archived/trash 筛选，并在标题与正文里搜索。只读。"
    )]
    async fn soulnote_list(
        &self,
        Parameters(args): Parameters<ListArgs>,
    ) -> Result<String, String> {
        let mut argv = vec!["list".to_string()];
        if let Some(filter) = args.filter {
            argv.push("--filter".to_string());
            argv.push(filter);
        }
        if let Some(query) = args.query {
            if !query.trim().is_empty() {
                argv.push("--query".to_string());
                argv.push(query);
            }
        }
        call_cli(argv)
    }

    #[tool(
        name = "soulnote_get",
        description = "读取一张便签的标题、正文、颜色、显示位置和窗口信息。只读。"
    )]
    async fn soulnote_get(&self, Parameters(args): Parameters<IdArgs>) -> Result<String, String> {
        call_cli(vec!["get".to_string(), args.id.to_string()])
    }

    #[tool(
        name = "soulnote_create",
        description = "新建一张便签。默认标题和正文为空、暖纸色、放在桌面层；也可直接指定悬浮或隐藏。"
    )]
    async fn soulnote_create(
        &self,
        Parameters(args): Parameters<CreateArgs>,
    ) -> Result<String, String> {
        let mut argv = vec!["create".to_string()];
        push_optional(&mut argv, "--title", args.title);
        push_optional(&mut argv, "--body", args.body);
        push_optional(&mut argv, "--color", args.color);
        push_optional(&mut argv, "--placement", args.placement);
        call_cli(argv)
    }

    #[tool(
        name = "soulnote_update",
        description = "修改一张便签的标题、正文、颜色或显示位置；至少给一项。归档、回收站里的便签不能编辑。"
    )]
    async fn soulnote_update(
        &self,
        Parameters(args): Parameters<UpdateArgs>,
    ) -> Result<String, String> {
        if args.title.is_none()
            && args.body.is_none()
            && args.color.is_none()
            && args.placement.is_none()
        {
            return Err("至少提供 title、body、color、placement 之一".to_string());
        }
        let mut argv = vec!["update".to_string(), args.id.to_string()];
        push_optional(&mut argv, "--title", args.title);
        push_optional(&mut argv, "--body", args.body);
        push_optional(&mut argv, "--color", args.color);
        push_optional(&mut argv, "--placement", args.placement);
        call_cli(argv)
    }

    #[tool(
        name = "soulnote_archive",
        description = "归档一张便签：从列表和桌面移除，保留内容，可在 archived 里取回。"
    )]
    async fn soulnote_archive(
        &self,
        Parameters(args): Parameters<IdArgs>,
    ) -> Result<String, String> {
        call_cli(vec!["archive".to_string(), args.id.to_string()])
    }

    #[tool(
        name = "soulnote_unarchive",
        description = "取回一张已归档的便签；取回后显示位置重置为隐藏。"
    )]
    async fn soulnote_unarchive(
        &self,
        Parameters(args): Parameters<IdArgs>,
    ) -> Result<String, String> {
        call_cli(vec!["unarchive".to_string(), args.id.to_string()])
    }

    #[tool(
        name = "soulnote_trash",
        description = "把一张便签移到回收站：从列表和桌面移除，内容保留，可恢复。"
    )]
    async fn soulnote_trash(&self, Parameters(args): Parameters<IdArgs>) -> Result<String, String> {
        call_cli(vec!["trash".to_string(), args.id.to_string()])
    }

    #[tool(
        name = "soulnote_restore",
        description = "从回收站恢复一张便签；恢复后显示位置重置为隐藏。"
    )]
    async fn soulnote_restore(
        &self,
        Parameters(args): Parameters<IdArgs>,
    ) -> Result<String, String> {
        call_cli(vec!["restore".to_string(), args.id.to_string()])
    }

    #[tool(
        name = "soulnote_delete",
        description = "永久删除一张已经在回收站里的便签。必须先 soulnote_trash；confirm 必须为 true，删除后无法恢复。"
    )]
    async fn soulnote_delete(
        &self,
        Parameters(args): Parameters<DeleteArgs>,
    ) -> Result<String, String> {
        if !args.confirm {
            return Err(
                "{\"version\":1,\"ok\":false,\"error\":{\"code\":\"needs-confirm\",\"message\":\"永久删除需要 confirm: true\"}}"
                    .to_string(),
            );
        }
        call_cli(vec![
            "delete".to_string(),
            args.id.to_string(),
            "--yes".to_string(),
        ])
    }

    #[tool(
        name = "soulnote_status",
        description = "返回应用版本、数据目录、存储 revision 与各分类数量。只读。"
    )]
    async fn soulnote_status(
        &self,
        Parameters(_): Parameters<EmptyArgs>,
    ) -> Result<String, String> {
        call_cli(vec!["status".to_string()])
    }
}

#[tool_handler(router = self.tool_router)]
impl ServerHandler for Server {}

fn push_optional(argv: &mut Vec<String>, flag: &str, value: Option<String>) {
    if let Some(value) = value {
        argv.push(flag.to_string());
        argv.push(value);
    }
}

/// 打包后与适配程序同目录；开发时可用 SOUL_NOTE_CLI（或仓库标准 SOUL_APP_CLI）覆盖。
fn cli_path() -> Result<PathBuf, String> {
    for variable in ["SOUL_NOTE_CLI", "SOUL_APP_CLI"] {
        if let Ok(value) = std::env::var(variable) {
            if !value.trim().is_empty() {
                return Ok(PathBuf::from(value));
            }
        }
    }
    let exe = std::env::current_exe().map_err(|error| format!("取自身路径失败：{error}"))?;
    let dir = exe.parent().ok_or_else(|| "取自身目录失败".to_string())?;
    #[cfg(windows)]
    let name = format!("{CLI_NAME}.exe");
    #[cfg(not(windows))]
    let name = CLI_NAME.to_string();
    Ok(dir.join(name))
}

fn call_cli(argv: Vec<String>) -> Result<String, String> {
    let path = cli_path()?;
    if !path.exists() {
        return Err(format!(
            "找不到应用 CLI：{}。开发构建请设置 SOUL_NOTE_CLI / SOUL_APP_CLI 或先跑构建脚本",
            path.display()
        ));
    }
    let mut command = Command::new(&path);
    command.args(&argv).arg("--json");
    let output = command
        .output()
        .map_err(|error| format!("启动 {} 失败：{error}", path.display()))?;
    let stdout = String::from_utf8_lossy(&output.stdout).trim().to_string();
    if !output.status.success() {
        if !stdout.is_empty() {
            return Err(stdout);
        }
        let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
        return Err(if stderr.is_empty() {
            format!("{} 退出码 {:?}", path.display(), output.status.code())
        } else {
            stderr
        });
    }
    serde_json::from_str::<serde_json::Value>(&stdout)
        .map_err(|error| format!("CLI 输出不是 JSON：{error}"))?;
    Ok(stdout)
}

fn print_declaration() -> i32 {
    let tools: Vec<serde_json::Value> = Server::new()
        .tool_router
        .list_all()
        .iter()
        .map(|tool| {
            serde_json::json!({
                "name": tool.name,
                "description": tool.description,
                "inputSchema": tool.input_schema,
            })
        })
        .collect();
    match serde_json::to_string_pretty(&tools) {
        Ok(text) => {
            println!("{text}");
            0
        }
        Err(error) => {
            eprintln!("[mcp] 工具声明序列化失败：{error}");
            1
        }
    }
}

fn main() {
    if requested("--mcp-list") {
        std::process::exit(print_declaration());
    }
    if !requested("--mcp-stdio") {
        eprintln!("[mcp] 用法：soul-note-mcp --mcp-stdio | --mcp-list");
        std::process::exit(2);
    }

    let runtime = match tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
    {
        Ok(runtime) => runtime,
        Err(error) => {
            eprintln!("[mcp] 建 tokio runtime 失败：{error}");
            std::process::exit(1);
        }
    };
    let code = runtime.block_on(async move {
        let service = match Server::new().serve(rmcp::transport::stdio()).await {
            Ok(service) => service,
            Err(error) => {
                eprintln!("[mcp] 握手失败：{error}");
                return 1;
            }
        };
        match service.waiting().await {
            Ok(_) => 0,
            Err(error) => {
                eprintln!("[mcp] 服务异常结束：{error}");
                1
            }
        }
    });
    std::process::exit(code);
}
