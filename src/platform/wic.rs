use std::ffi::OsStr;
use std::path::{Path, PathBuf};

use windows::core::{w, HRESULT, PCWSTR};
use windows::Win32::Graphics::Imaging::{
    CLSID_WICImagingFactory, GUID_ContainerFormatJpeg, GUID_ContainerFormatPng,
    GUID_WICPixelFormat32bppBGRA, IWICBitmapEncoder, IWICImagingFactory,
    WICBitmapEncoderNoCache,
};
use windows::Win32::System::Com::StructuredStorage::CreateStreamOnHGlobal;
use windows::Win32::System::Com::{
    CoCreateInstance, CoTaskMemFree, IStream, CLSCTX_INPROC_SERVER, STATFLAG_NONAME, STATSTG,
    STREAM_SEEK_SET,
};
use windows::Win32::UI::Shell::Common::COMDLG_FILTERSPEC;
use windows::Win32::UI::Shell::{
    FileSaveDialog, IFileSaveDialog, FOS_OVERWRITEPROMPT, FOS_PATHMUSTEXIST, SIGDN_FILESYSPATH,
};

use crate::core::image::BgraImage;
use crate::platform::{to_wide_null, StaComGuard};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ImageFormat {
    Png,
    Jpeg,
}

impl ImageFormat {
    pub fn from_path(path: &Path) -> Self {
        match path
            .extension()
            .and_then(|e| e.to_str())
            .map(|e| e.to_ascii_lowercase())
            .as_deref()
        {
            Some("jpg") | Some("jpeg") => Self::Jpeg,
            _ => Self::Png,
        }
    }
}

/// Encodes a `BgraImage` to PNG or JPEG bytes using WIC (Windows Imaging Component).
pub fn encode_image_bytes(image: &BgraImage, format: ImageFormat) -> Result<Vec<u8>, String> {
    let _com = StaComGuard::init()?;
    let factory: IWICImagingFactory =
        unsafe { CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER) }
            .map_err(|e| format!("CoCreateInstance(WICImagingFactory) failed: {e}"))?;

    let stream: IStream =
        unsafe { CreateStreamOnHGlobal(windows::Win32::Foundation::HGLOBAL::default(), true) }
        .map_err(|e| format!("CreateStreamOnHGlobal failed: {e}"))?;

    let container_guid = match format {
        ImageFormat::Png => GUID_ContainerFormatPng,
        ImageFormat::Jpeg => GUID_ContainerFormatJpeg,
    };

    let encoder: IWICBitmapEncoder = unsafe { factory.CreateEncoder(&container_guid, std::ptr::null()) }
        .map_err(|e| format!("WIC CreateEncoder failed: {e}"))?;
    unsafe { encoder.Initialize(&stream, WICBitmapEncoderNoCache) }
        .map_err(|e| format!("WIC Encoder Initialize failed: {e}"))?;

    let mut frame = None;
    unsafe { encoder.CreateNewFrame(&mut frame, std::ptr::null_mut()) }
        .map_err(|e| format!("WIC CreateNewFrame failed: {e}"))?;
    let frame = frame.ok_or_else(|| "WIC CreateNewFrame returned null".to_string())?;

    unsafe { frame.Initialize(None) }.map_err(|e| format!("WIC Frame Initialize failed: {e}"))?;
    unsafe { frame.SetSize(image.width, image.height) }
        .map_err(|e| format!("WIC Frame SetSize failed: {e}"))?;

    let mut pixel_format = GUID_WICPixelFormat32bppBGRA;
    unsafe { frame.SetPixelFormat(&mut pixel_format) }
        .map_err(|e| format!("WIC Frame SetPixelFormat failed: {e}"))?;

    let mut mutable_pixels = image.pixels.clone();
    unsafe { frame.WritePixels(image.height, image.stride(), &mutable_pixels) }
        .map_err(|e| format!("WIC Frame WritePixels failed: {e}"))?;
    let _ = &mut mutable_pixels;

    unsafe { frame.Commit() }.map_err(|e| format!("WIC Frame Commit failed: {e}"))?;
    unsafe { encoder.Commit() }.map_err(|e| format!("WIC Encoder Commit failed: {e}"))?;

    let mut stat = STATSTG::default();
    unsafe { stream.Stat(&mut stat, STATFLAG_NONAME) }
        .map_err(|e| format!("IStream::Stat failed: {e}"))?;
    let size = stat.cbSize as usize;
    unsafe { stream.Seek(0, STREAM_SEEK_SET, None) }
        .map_err(|e| format!("IStream::Seek failed: {e}"))?;

    let mut bytes = vec![0u8; size];
    let mut read_len = 0u32;
    let hr = unsafe { stream.Read(bytes.as_mut_ptr().cast(), size as u32, Some(&mut read_len)) };
    if hr.is_err() {
        return Err(format!("IStream::Read failed: {hr:?}"));
    }
    bytes.truncate(read_len as usize);
    Ok(bytes)
}

pub fn save_image_to_path(image: &BgraImage, path: &Path) -> Result<(), String> {
    let format = ImageFormat::from_path(path);
    let bytes = encode_image_bytes(image, format)?;
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)
            .map_err(|e| format!("Failed to create output directory: {e}"))?;
    }
    std::fs::write(path, bytes).map_err(|e| format!("Failed to write {}: {e}", path.display()))
}

/// Opens the native Windows Save File dialog for PNG / JPEG export.
pub fn prompt_save_dialog(owner: windows::Win32::Foundation::HWND, default_name: &str) -> Result<Option<PathBuf>, String> {
    let _com = StaComGuard::init()?;
    let dialog: IFileSaveDialog =
        unsafe { CoCreateInstance(&FileSaveDialog, None, CLSCTX_INPROC_SERVER) }
            .map_err(|e| format!("CoCreateInstance(FileSaveDialog) failed: {e}"))?;

    let filters = [
        COMDLG_FILTERSPEC {
            pszName: w!("PNG Image (*.png)"),
            pszSpec: w!("*.png"),
        },
        COMDLG_FILTERSPEC {
            pszName: w!("JPEG Image (*.jpg)"),
            pszSpec: w!("*.jpg;*.jpeg"),
        },
    ];
    unsafe {
        let _ = dialog.SetFileTypes(&filters);
        let _ = dialog.SetDefaultExtension(w!("png"));
        let name_w = to_wide_null(OsStr::new(default_name));
        let _ = dialog.SetFileName(PCWSTR(name_w.as_ptr()));
        let _ = dialog.SetOptions(FOS_OVERWRITEPROMPT | FOS_PATHMUSTEXIST);
    }

    match unsafe { dialog.Show(Some(owner)) } {
        Ok(()) => {}
        Err(e) if e.code() == HRESULT::from_win32(1223) => {
            return Ok(None); // User cancelled
        }
        Err(e) => return Err(format!("Save dialog failed: {e}")),
    }

    let item = unsafe { dialog.GetResult() }.map_err(|e| format!("GetResult failed: {e}"))?;
    let pwstr = unsafe { item.GetDisplayName(SIGDN_FILESYSPATH) }
        .map_err(|e| format!("GetDisplayName failed: {e}"))?;
    let path = unsafe {
        let mut len = 0usize;
        while *pwstr.0.add(len) != 0 {
            len += 1;
        }
        let s = String::from_utf16_lossy(std::slice::from_raw_parts(pwstr.0, len));
        CoTaskMemFree(Some(pwstr.0 as *const _));
        PathBuf::from(s)
    };
    Ok(Some(path))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encode_png_and_jpeg_roundtrip() {
        let img = BgraImage::solid(16, 16, [0x20, 0x80, 0xFF, 0xFF]);
        let png = encode_image_bytes(&img, ImageFormat::Png).expect("PNG encode should succeed");
        assert!(png.starts_with(&[0x89, b'P', b'N', b'G']));
        let jpg = encode_image_bytes(&img, ImageFormat::Jpeg).expect("JPEG encode should succeed");
        assert!(jpg.starts_with(&[0xFF, 0xD8, 0xFF]));
    }
}
