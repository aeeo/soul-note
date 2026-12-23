// release 版是 GUI 子系统，不弹控制台。
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    soul_note_core::app::run(args);
}
