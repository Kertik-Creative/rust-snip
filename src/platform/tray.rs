use windows::core::w;
use windows::Win32::Foundation::{HWND, POINT};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::UI::Input::KeyboardAndMouse::{
    RegisterHotKey, UnregisterHotKey, MOD_CONTROL, MOD_NOREPEAT, MOD_SHIFT,
};
use windows::Win32::UI::Shell::{
    Shell_NotifyIconW, NIF_ICON, NIF_MESSAGE, NIF_TIP, NIM_ADD, NIM_DELETE, NOTIFYICONDATAW,
};
use windows::Win32::UI::WindowsAndMessaging::{
    AppendMenuW, CreatePopupMenu, DestroyMenu, GetCursorPos, LoadIconW, SetForegroundWindow,
    TrackPopupMenu, IDI_APPLICATION, MF_SEPARATOR, MF_STRING, TPM_BOTTOMALIGN, TPM_LEFTALIGN,
    TPM_RIGHTBUTTON, WM_APP,
};

pub const WM_APP_TRAY_ICON: u32 = WM_APP + 10;
pub const HOTKEY_SNIP_ID: i32 = 1;
pub const TRAY_CMD_NEW_SNIP: usize = 4001;
pub const TRAY_CMD_DELAY_3S: usize = 4002;
pub const TRAY_CMD_DELAY_5S: usize = 4003;
pub const TRAY_CMD_SHOW_EDITOR: usize = 4004;
pub const TRAY_CMD_EXIT: usize = 4005;

pub struct TrayHost {
    hwnd: HWND,
    added: bool,
    hotkey_registered: bool,
}

impl TrayHost {
    pub fn new(hwnd: HWND, register_hotkey: bool) -> Self {
        let mut nid = NOTIFYICONDATAW {
            cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32,
            hWnd: hwnd,
            uID: 1,
            uFlags: NIF_MESSAGE | NIF_ICON | NIF_TIP,
            uCallbackMessage: WM_APP_TRAY_ICON,
            ..Default::default()
        };

        let hinst = unsafe { GetModuleHandleW(None) }.unwrap_or_default();
        let icon = unsafe {
            LoadIconW(
                Some(hinst.into()),
                windows::core::PCWSTR(std::ptr::without_provenance(1)),
            )
        }
            .or_else(|_| unsafe { LoadIconW(None, IDI_APPLICATION) })
            .unwrap_or_default();
        nid.hIcon = icon;

        let tip: Vec<u16> = "Rust Snip (Ctrl+Shift+S)".encode_utf16().collect();
        let copy_len = tip.len().min(nid.szTip.len().saturating_sub(1));
        nid.szTip[..copy_len].copy_from_slice(&tip[..copy_len]);

        let added = unsafe { Shell_NotifyIconW(NIM_ADD, &nid) }.as_bool();
        let hotkey_registered = if register_hotkey {
            unsafe {
                RegisterHotKey(
                    Some(hwnd),
                    HOTKEY_SNIP_ID,
                    MOD_CONTROL | MOD_SHIFT | MOD_NOREPEAT,
                    b'S' as u32,
                )
            }
            .is_ok()
        } else {
            false
        };

        Self {
            hwnd,
            added,
            hotkey_registered,
        }
    }

    pub fn show_context_menu(&self) {
        let Ok(menu) = (unsafe { CreatePopupMenu() }) else {
            return;
        };
        unsafe {
            let _ = AppendMenuW(menu, MF_STRING, TRAY_CMD_NEW_SNIP, w!("New Snip\tCtrl+Shift+S"));
            let _ = AppendMenuW(menu, MF_STRING, TRAY_CMD_DELAY_3S, w!("New Snip (3s delay)"));
            let _ = AppendMenuW(menu, MF_STRING, TRAY_CMD_DELAY_5S, w!("New Snip (5s delay)"));
            let _ = AppendMenuW(menu, MF_SEPARATOR, 0, None);
            let _ = AppendMenuW(menu, MF_STRING, TRAY_CMD_SHOW_EDITOR, w!("Open Rust Snip"));
            let _ = AppendMenuW(menu, MF_STRING, TRAY_CMD_EXIT, w!("Exit"));

            let mut pt = POINT::default();
            let _ = GetCursorPos(&mut pt);
            let _ = SetForegroundWindow(self.hwnd);
            let _ = TrackPopupMenu(
                menu,
                TPM_LEFTALIGN | TPM_BOTTOMALIGN | TPM_RIGHTBUTTON,
                pt.x,
                pt.y,
                Some(0),
                self.hwnd,
                None,
            );
            let _ = DestroyMenu(menu);
        }
    }
}

impl Drop for TrayHost {
    fn drop(&mut self) {
        if self.hotkey_registered {
            unsafe {
                let _ = UnregisterHotKey(Some(self.hwnd), HOTKEY_SNIP_ID);
            }
        }
        if self.added {
            let nid = NOTIFYICONDATAW {
                cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32,
                hWnd: self.hwnd,
                uID: 1,
                ..Default::default()
            };
            unsafe {
                let _ = Shell_NotifyIconW(NIM_DELETE, &nid);
            }
        }
    }
}
