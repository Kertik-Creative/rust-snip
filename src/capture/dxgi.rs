use windows::core::Interface;
use windows::Win32::Foundation::{HMODULE, RECT};
use windows::Win32::Graphics::Direct3D::D3D_DRIVER_TYPE_HARDWARE;
use windows::Win32::Graphics::Direct3D11::{
    D3D11CreateDevice, ID3D11Device, ID3D11DeviceContext, ID3D11Resource, ID3D11Texture2D,
    D3D11_CPU_ACCESS_READ, D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_MAPPED_SUBRESOURCE,
    D3D11_MAP_READ, D3D11_SDK_VERSION, D3D11_TEXTURE2D_DESC, D3D11_USAGE_STAGING,
};
use windows::Win32::Graphics::Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM;
use windows::Win32::Graphics::Dxgi::{
    CreateDXGIFactory1, IDXGIAdapter1, IDXGIFactory1, IDXGIOutput, IDXGIOutput1,
    IDXGIOutputDuplication, DXGI_OUTDUPL_FRAME_INFO, DXGI_OUTPUT_DESC,
};
use windows::Win32::Graphics::Gdi::{
    BitBlt, CreateCompatibleBitmap, CreateCompatibleDC, DeleteDC, DeleteObject, GetDC, GetDIBits,
    ReleaseDC, SelectObject, BITMAPINFO, BITMAPINFOHEADER, BI_RGB, DIB_RGB_COLORS, SRCCOPY,
};
use windows::Win32::UI::WindowsAndMessaging::{
    GetSystemMetrics, SM_CXVIRTUALSCREEN, SM_CYVIRTUALSCREEN, SM_XVIRTUALSCREEN, SM_YVIRTUALSCREEN,
};

use crate::capture::{CaptureBackend, DesktopCapture};
use crate::core::image::BgraImage;

/// Captures the full virtual desktop using `IDXGIOutputDuplication` (Desktop Duplication API),
/// falling back cleanly to GDI `BitBlt` if Desktop Duplication is unavailable.
pub fn capture_virtual_desktop() -> Result<DesktopCapture, String> {
    if let Ok(dxgi) = try_capture_dxgi_virtual_desktop() {
        return Ok(dxgi);
    }
    capture_gdi_virtual_desktop()
}

/// Captures via `IDXGIOutputDuplication` across all DXGI outputs and composites them onto the
/// virtual desktop buffer.
pub fn try_capture_dxgi_virtual_desktop() -> Result<DesktopCapture, String> {
    let vx = unsafe { GetSystemMetrics(SM_XVIRTUALSCREEN) };
    let vy = unsafe { GetSystemMetrics(SM_YVIRTUALSCREEN) };
    let vw = unsafe { GetSystemMetrics(SM_CXVIRTUALSCREEN) };
    let vh = unsafe { GetSystemMetrics(SM_CYVIRTUALSCREEN) };
    if vw <= 0 || vh <= 0 {
        return Err("Invalid virtual screen dimensions".to_string());
    }

    let factory: IDXGIFactory1 =
        unsafe { CreateDXGIFactory1() }.map_err(|e| format!("CreateDXGIFactory1 failed: {e}"))?;

    let mut composite = BgraImage::solid(vw as u32, vh as u32, [0, 0, 0, 255]);
    let mut captured_any = false;

    let mut adapter_idx = 0u32;
    while let Ok(adapter) = unsafe { factory.EnumAdapters1(adapter_idx) } {
        adapter_idx += 1;
        if let Ok(count) = capture_adapter_outputs(&adapter, vx, vy, &mut composite) {
            if count > 0 {
                captured_any = true;
            }
        }
    }

    if !captured_any {
        return Err("No DXGI outputs captured via Desktop Duplication".to_string());
    }

    Ok(DesktopCapture {
        origin_x: vx,
        origin_y: vy,
        image: composite,
        backend: CaptureBackend::DxgiDesktopDuplication,
    })
}

fn capture_adapter_outputs(
    adapter: &IDXGIAdapter1,
    vx: i32,
    vy: i32,
    composite: &mut BgraImage,
) -> Result<usize, String> {
    let mut device: Option<ID3D11Device> = None;
    let mut context: Option<ID3D11DeviceContext> = None;
    unsafe {
        D3D11CreateDevice(
            adapter,
            D3D_DRIVER_TYPE_HARDWARE,
            HMODULE::default(),
            D3D11_CREATE_DEVICE_BGRA_SUPPORT,
            None,
            D3D11_SDK_VERSION,
            Some(&mut device),
            None,
            Some(&mut context),
        )
    }
    .map_err(|e| format!("D3D11CreateDevice failed: {e}"))?;

    let device = device.ok_or_else(|| "D3D11CreateDevice returned null device".to_string())?;
    let context = context.ok_or_else(|| "D3D11CreateDevice returned null context".to_string())?;

    let mut output_idx = 0u32;
    let mut captured = 0usize;
    while let Ok(output) = unsafe { adapter.EnumOutputs(output_idx) } {
        output_idx += 1;
        if capture_single_output(&device, &context, &output, vx, vy, composite).is_ok() {
            captured += 1;
        }
    }
    Ok(captured)
}

fn capture_single_output(
    device: &ID3D11Device,
    context: &ID3D11DeviceContext,
    output: &IDXGIOutput,
    vx: i32,
    vy: i32,
    composite: &mut BgraImage,
) -> Result<(), String> {
    let desc: DXGI_OUTPUT_DESC =
        unsafe { output.GetDesc() }.map_err(|e| format!("IDXGIOutput::GetDesc failed: {e}"))?;
    if !desc.AttachedToDesktop.as_bool() {
        return Err("Output not attached to desktop".to_string());
    }
    let rect: RECT = desc.DesktopCoordinates;
    let out_w = (rect.right - rect.left).max(0) as u32;
    let out_h = (rect.bottom - rect.top).max(0) as u32;
    if out_w == 0 || out_h == 0 {
        return Err("Zero-sized DXGI output".to_string());
    }

    let output1: IDXGIOutput1 = output
        .cast()
        .map_err(|e| format!("Cast IDXGIOutput1 failed: {e}"))?;
    let dupl: IDXGIOutputDuplication = unsafe { output1.DuplicateOutput(device) }
        .map_err(|e| format!("DuplicateOutput failed: {e}"))?;

    let mut frame_info = DXGI_OUTDUPL_FRAME_INFO::default();
    let mut resource = None;
    // Acquire frame (up to 2 attempts in case first frame is metadata-only).
    for _ in 0..2 {
        unsafe { dupl.AcquireNextFrame(120, &mut frame_info, &mut resource) }
            .map_err(|e| format!("AcquireNextFrame failed: {e}"))?;
        if resource.is_some() {
            break;
        }
        let _ = unsafe { dupl.ReleaseFrame() };
    }

    let desktop_res = resource.ok_or_else(|| "No desktop resource acquired".to_string())?;
    let tex: ID3D11Texture2D = desktop_res
        .cast()
        .map_err(|e| format!("Cast ID3D11Texture2D failed: {e}"))?;

    let mut tex_desc = D3D11_TEXTURE2D_DESC::default();
    unsafe { tex.GetDesc(&mut tex_desc) };
    tex_desc.Usage = D3D11_USAGE_STAGING;
    tex_desc.BindFlags = 0;
    tex_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ.0 as u32;
    tex_desc.MiscFlags = 0;
    tex_desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;

    let mut staging: Option<ID3D11Texture2D> = None;
    unsafe { device.CreateTexture2D(&tex_desc, None, Some(&mut staging)) }
        .map_err(|e| format!("CreateTexture2D staging failed: {e}"))?;
    let staging = staging.ok_or_else(|| "Staging texture null".to_string())?;

    let src_res: ID3D11Resource = tex.cast().map_err(|e| format!("Cast src resource: {e}"))?;
    let dst_res: ID3D11Resource = staging.cast().map_err(|e| format!("Cast dst resource: {e}"))?;
    unsafe {
        context.CopyResource(&dst_res, &src_res);
    }

    let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
    unsafe { context.Map(&dst_res, 0, D3D11_MAP_READ, 0, Some(&mut mapped)) }
        .map_err(|e| format!("Map staging texture failed: {e}"))?;

    let dst_x0 = rect.left - vx;
    let dst_y0 = rect.top - vy;
    let row_pitch = mapped.RowPitch as usize;
    let copy_w = out_w.min(tex_desc.Width) as usize;
    let copy_h = out_h.min(tex_desc.Height) as usize;

    for row in 0..copy_h {
        let dy = dst_y0 + row as i32;
        if dy < 0 || dy >= composite.height as i32 {
            continue;
        }
        let src_row = unsafe {
            std::slice::from_raw_parts(
                mapped.pData.cast::<u8>().add(row * row_pitch),
                copy_w * 4,
            )
        };
        let dst_stride = composite.width as usize * 4;
        for col in 0..copy_w {
            let dx = dst_x0 + col as i32;
            if dx < 0 || dx >= composite.width as i32 {
                continue;
            }
            let s_off = col * 4;
            let d_off = (dy as usize) * dst_stride + (dx as usize) * 4;
            composite.pixels[d_off] = src_row[s_off];
            composite.pixels[d_off + 1] = src_row[s_off + 1];
            composite.pixels[d_off + 2] = src_row[s_off + 2];
            composite.pixels[d_off + 3] = 255;
        }
    }

    unsafe {
        context.Unmap(&dst_res, 0);
        let _ = dupl.ReleaseFrame();
    }

    Ok(())
}

/// GDI fallback virtual-screen capture (`BitBlt` + `GetDIBits`).
pub fn capture_gdi_virtual_desktop() -> Result<DesktopCapture, String> {
    let vx = unsafe { GetSystemMetrics(SM_XVIRTUALSCREEN) };
    let vy = unsafe { GetSystemMetrics(SM_YVIRTUALSCREEN) };
    let vw = unsafe { GetSystemMetrics(SM_CXVIRTUALSCREEN) };
    let vh = unsafe { GetSystemMetrics(SM_CYVIRTUALSCREEN) };
    if vw <= 0 || vh <= 0 {
        return Err("Invalid virtual screen dimensions".to_string());
    }

    let screen_dc = unsafe { GetDC(None) };
    if screen_dc.is_invalid() {
        return Err("GetDC(NULL) failed".to_string());
    }
    let mem_dc = unsafe { CreateCompatibleDC(Some(screen_dc)) };
    if mem_dc.is_invalid() {
        unsafe { ReleaseDC(None, screen_dc) };
        return Err("CreateCompatibleDC failed".to_string());
    }

    let bmp = unsafe { CreateCompatibleBitmap(screen_dc, vw, vh) };
    if bmp.is_invalid() {
        unsafe {
            let _ = DeleteDC(mem_dc);
            ReleaseDC(None, screen_dc);
        }
        return Err("CreateCompatibleBitmap failed".to_string());
    }

    let old = unsafe { SelectObject(mem_dc, bmp.into()) };
    let blt_ok = unsafe { BitBlt(mem_dc, 0, 0, vw, vh, Some(screen_dc), vx, vy, SRCCOPY) }.is_ok();

    let mut bmi = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: vw,
            biHeight: -vh, // top-down
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB.0,
            ..Default::default()
        },
        ..Default::default()
    };

    let mut pixels = vec![0u8; (vw as usize) * (vh as usize) * 4];
    let lines = if blt_ok {
        unsafe {
            GetDIBits(
                mem_dc,
                bmp,
                0,
                vh as u32,
                Some(pixels.as_mut_ptr().cast()),
                &mut bmi,
                DIB_RGB_COLORS,
            )
        }
    } else {
        0
    };

    unsafe {
        SelectObject(mem_dc, old);
        let _ = DeleteObject(bmp.into());
        let _ = DeleteDC(mem_dc);
        ReleaseDC(None, screen_dc);
    }

    if !blt_ok || lines == 0 {
        return Err("GDI BitBlt/GetDIBits failed".to_string());
    }

    for px in pixels.as_chunks_mut::<4>().0 {
        px[3] = 255;
    }

    Ok(DesktopCapture {
        origin_x: vx,
        origin_y: vy,
        image: BgraImage::new(vw as u32, vh as u32, pixels)?,
        backend: CaptureBackend::GdiFallback,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gdi_fallback_captures_nonzero_desktop() {
        let cap = capture_gdi_virtual_desktop().expect("GDI capture should succeed on Windows");
        assert!(cap.image.width > 0);
        assert!(cap.image.height > 0);
        assert_eq!(
            cap.image.pixels.len(),
            (cap.image.width as usize) * (cap.image.height as usize) * 4
        );
    }
}
