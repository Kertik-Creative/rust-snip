#![windows_subsystem = "windows"]

use rust_snip::platform::ipc::{try_send_ipc, IpcCommand};
use rust_snip::ui::window::run_snip_app;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let start_hidden = args.iter().any(|a| a == "--tray");
    let smoke_ms = args
        .windows(2)
        .find(|w| w[0] == "--smoke-exit-ms")
        .and_then(|w| w[1].parse::<u64>().ok());

    if smoke_ms.is_none() {
        let cmd = if args.iter().any(|a| a == "--snip") {
            IpcCommand::CaptureRect
        } else {
            IpcCommand::Activate
        };
        if try_send_ipc(cmd) {
            return;
        }
    }

    if let Err(err) = run_snip_app(start_hidden, smoke_ms) {
        let msg: Vec<u16> = format!("Rust Snip failed to start:\n\n{err}\0")
            .encode_utf16()
            .collect();
        let title: Vec<u16> = "Rust Snip Error\0".encode_utf16().collect();
        unsafe {
            windows::Win32::UI::WindowsAndMessaging::MessageBoxW(
                None,
                windows::core::PCWSTR(msg.as_ptr()),
                windows::core::PCWSTR(title.as_ptr()),
                windows::Win32::UI::WindowsAndMessaging::MB_OK
                    | windows::Win32::UI::WindowsAndMessaging::MB_ICONERROR,
            );
        }
    }
}
