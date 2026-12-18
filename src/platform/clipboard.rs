use std::ffi::OsStr;

use windows::core::{w, PCWSTR};
use windows::Win32::Foundation::{HANDLE, HGLOBAL, HWND};
use windows::Win32::Graphics::Gdi::{BITMAPV5HEADER, BI_BITFIELDS};

const LCS_SRGB: u32 = 0x7352_4742;
use windows::Win32::System::DataExchange::{
    CloseClipboard, EmptyClipboard, OpenClipboard, RegisterClipboardFormatW, SetClipboardData,
};
use windows::Win32::System::Memory::{GlobalAlloc, GlobalLock, GlobalUnlock, GMEM_MOVEABLE};
use windows::Win32::System::Ole::{CF_DIBV5, CF_UNICODETEXT};

use crate::core::image::BgraImage;
use crate::platform::to_wide_null;
use crate::platform::wic::{encode_image_bytes, ImageFormat};

struct ClipboardGuard;

impl ClipboardGuard {
    fn open(owner: Option<HWND>) -> Result<Self, String> {
        unsafe { OpenClipboard(owner) }
            .map_err(|e| format!("OpenClipboard failed: {e}"))?;
        Ok(Self)
    }
}

impl Drop for ClipboardGuard {
    fn drop(&mut self) {
        unsafe {
            let _ = CloseClipboard();
        }
    }
}

fn alloc_global_bytes(bytes: &[u8]) -> Result<HGLOBAL, String> {
    let hmem = unsafe { GlobalAlloc(GMEM_MOVEABLE, bytes.len()) }
        .map_err(|e| format!("GlobalAlloc failed: {e}"))?;
    let ptr = unsafe { GlobalLock(hmem) };
    if ptr.is_null() {
        return Err("GlobalLock returned null".to_string());
    }
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), ptr.cast::<u8>(), bytes.len());
        let _ = GlobalUnlock(hmem);
    }
    Ok(hmem)
}

/// Copies `image` to the Windows clipboard as both `CF_DIBV5` and `"PNG"`.
pub fn copy_image_to_clipboard(owner: Option<HWND>, image: &BgraImage) -> Result<(), String> {
    let png_bytes = encode_image_bytes(image, ImageFormat::Png)?;

    // Build top-down CF_DIBV5 (negative biHeight indicates top-down BGRA rows).
    let header_size = std::mem::size_of::<BITMAPV5HEADER>();
    let mut dib = vec![0u8; header_size + image.pixels.len()];
    let hdr = BITMAPV5HEADER {
        bV5Size: header_size as u32,
        bV5Width: image.width as i32,
        bV5Height: -(image.height as i32),
        bV5Planes: 1,
        bV5BitCount: 32,
        bV5Compression: BI_BITFIELDS,
        bV5SizeImage: image.pixels.len() as u32,
        bV5RedMask: 0x00FF_0000,
        bV5GreenMask: 0x0000_FF00,
        bV5BlueMask: 0x0000_00FF,
        bV5AlphaMask: 0xFF00_0000,
        bV5CSType: LCS_SRGB,
        ..Default::default()
    };
    unsafe {
        std::ptr::copy_nonoverlapping(
            (&raw const hdr).cast::<u8>(),
            dib.as_mut_ptr(),
            header_size,
        );
    }
    dib[header_size..].copy_from_slice(&image.pixels);

    let _guard = ClipboardGuard::open(owner)?;
    unsafe { EmptyClipboard() }.map_err(|e| format!("EmptyClipboard failed: {e}"))?;

    let dib_mem = alloc_global_bytes(&dib)?;
    unsafe { SetClipboardData(CF_DIBV5.0 as u32, Some(HANDLE(dib_mem.0))) }
        .map_err(|e| format!("SetClipboardData(CF_DIBV5) failed: {e}"))?;

    let png_fmt = unsafe { RegisterClipboardFormatW(w!("PNG")) };
    if png_fmt != 0 {
        let png_mem = alloc_global_bytes(&png_bytes)?;
        unsafe { SetClipboardData(png_fmt, Some(HANDLE(png_mem.0))) }
            .map_err(|e| format!("SetClipboardData(PNG) failed: {e}"))?;
    }

    Ok(())
}

/// Copies UTF-8 text to the Windows clipboard as `CF_UNICODETEXT`.
pub fn copy_text_to_clipboard(owner: Option<HWND>, text: &str) -> Result<(), String> {
    let wide = to_wide_null(OsStr::new(text));
    let byte_len = wide.len() * 2;
    let bytes = unsafe { std::slice::from_raw_parts(wide.as_ptr().cast::<u8>(), byte_len) };

    let _guard = ClipboardGuard::open(owner)?;
    unsafe { EmptyClipboard() }.map_err(|e| format!("EmptyClipboard failed: {e}"))?;

    let mem = alloc_global_bytes(bytes)?;
    unsafe { SetClipboardData(CF_UNICODETEXT.0 as u32, Some(HANDLE(mem.0))) }
        .map_err(|e| format!("SetClipboardData(CF_UNICODETEXT) failed: {e}"))?;
    let _ = PCWSTR::null();
    Ok(())
}
