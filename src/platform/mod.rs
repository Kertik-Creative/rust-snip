pub mod clipboard;
pub mod ipc;
pub mod ocr;
pub mod tray;
pub mod wic;

use std::ffi::OsStr;
use std::os::windows::ffi::OsStrExt;

use windows::Win32::Foundation::{RPC_E_CHANGED_MODE, S_FALSE, S_OK};
use windows::Win32::System::Com::{
    CoInitializeEx, CoUninitialize, COINIT_APARTMENTTHREADED, COINIT_MULTITHREADED,
};
use windows::Win32::System::WinRT::{RoInitialize, RoUninitialize, RO_INIT_MULTITHREADED};

pub fn to_wide_null(s: &OsStr) -> Vec<u16> {
    s.encode_wide().chain(std::iter::once(0)).collect()
}

/// RAII guard for STA COM initialization.
pub struct StaComGuard {
    should_uninit: bool,
}

impl StaComGuard {
    pub fn init() -> Result<Self, String> {
        let hr = unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED) };
        if hr == S_OK || hr == S_FALSE {
            Ok(Self { should_uninit: true })
        } else if hr == RPC_E_CHANGED_MODE {
            Err("Current thread COM apartment mode is incompatible with STA.".to_string())
        } else {
            Err(format!("CoInitializeEx(COINIT_APARTMENTTHREADED) failed: {hr:?}"))
        }
    }
}

impl Drop for StaComGuard {
    fn drop(&mut self) {
        if self.should_uninit {
            unsafe { CoUninitialize() };
        }
    }
}

/// RAII guard for MTA WinRT initialization (used on OCR worker threads).
pub struct MtaWinRtGuard {
    should_uninit: bool,
}

impl MtaWinRtGuard {
    pub fn init() -> Result<Self, String> {
        match unsafe { RoInitialize(RO_INIT_MULTITHREADED) } {
            Ok(()) => Ok(Self { should_uninit: true }),
            Err(e) if e.code() == RPC_E_CHANGED_MODE => {
                // Fallback: try standard MTA COM init check
                let hr = unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) };
                if hr == S_OK || hr == S_FALSE {
                    Ok(Self { should_uninit: false })
                } else {
                    Err(format!("RoInitialize(MTA) failed: {e}"))
                }
            }
            Err(e) => Err(format!("RoInitialize(MTA) failed: {e}")),
        }
    }
}

impl Drop for MtaWinRtGuard {
    fn drop(&mut self) {
        if self.should_uninit {
            unsafe { RoUninitialize() };
        }
    }
}
