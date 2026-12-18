use std::cell::RefCell;
use std::rc::Rc;

use windows::core::{w, PCWSTR};
use windows::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
use windows::Win32::Graphics::Direct2D::Common::{D2D1_COLOR_F, D2D_RECT_F};
use windows::Win32::Graphics::Direct2D::ID2D1Bitmap;
use windows::Win32::Graphics::Gdi::{BeginPaint, EndPaint, InvalidateRect, PAINTSTRUCT};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::UI::Input::KeyboardAndMouse::{ReleaseCapture, SetCapture, VK_ESCAPE};
use windows::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DestroyWindow, GetWindowLongPtrW, LoadCursorW,
    RegisterClassExW, SetForegroundWindow, SetWindowLongPtrW, ShowWindow, CS_HREDRAW, CS_VREDRAW,
    GWLP_USERDATA, IDC_CROSS, SW_SHOW, WM_CREATE, WM_DESTROY, WM_ERASEBKGND, WM_KEYDOWN,
    WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOUSEMOVE, WM_NCCREATE, WM_NCDESTROY, WM_PAINT,
    WM_RBUTTONDOWN, WNDCLASSEXW, WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_POPUP,
};

use crate::capture::{DesktopCapture, WindowRectInfo};
use crate::core::config::CaptureMode;
use crate::core::image::BgraImage;
use crate::ui::renderer::{SharedGraphics, WindowRenderTarget};

const OVERLAY_CLASS_NAME: PCWSTR = w!("RustSnipOverlayWindow");

struct OverlayState {
    graphics: Rc<SharedGraphics>,
    capture: DesktopCapture,
    mode: CaptureMode,
    windows: Vec<WindowRectInfo>,
    rt: Option<WindowRenderTarget>,
    bitmap: Option<ID2D1Bitmap>,
    dragging: bool,
    start_x: i32,
    start_y: i32,
    cur_x: i32,
    cur_y: i32,
    hovered_win: Option<usize>,
    on_complete: Option<Box<dyn FnOnce(Option<BgraImage>)>>,
}

impl OverlayState {
    fn selection_rect(&self) -> Option<(i32, i32, i32, i32)> {
        match self.mode {
            CaptureMode::Rect => {
                if !self.dragging {
                    return None;
                }
                let x0 = self.start_x.min(self.cur_x).max(0);
                let y0 = self.start_y.min(self.cur_y).max(0);
                let x1 = self.start_x.max(self.cur_x).min(self.capture.image.width as i32);
                let y1 = self.start_y.max(self.cur_y).min(self.capture.image.height as i32);
                if x1 - x0 >= 4 && y1 - y0 >= 4 {
                    Some((x0, y0, x1 - x0, y1 - y0))
                } else {
                    None
                }
            }
            CaptureMode::Window => {
                let idx = self.hovered_win?;
                let w = &self.windows[idx];
                let x0 = (w.left - self.capture.origin_x).max(0);
                let y0 = (w.top - self.capture.origin_y).max(0);
                let x1 = (w.right - self.capture.origin_x).min(self.capture.image.width as i32);
                let y1 = (w.bottom - self.capture.origin_y).min(self.capture.image.height as i32);
                if x1 - x0 >= 4 && y1 - y0 >= 4 {
                    Some((x0, y0, x1 - x0, y1 - y0))
                } else {
                    None
                }
            }
            CaptureMode::Fullscreen => Some((
                0,
                0,
                self.capture.image.width as i32,
                self.capture.image.height as i32,
            )),
        }
    }

    fn update_hover(&mut self, local_x: i32, local_y: i32) {
        self.cur_x = local_x;
        self.cur_y = local_y;
        if self.mode == CaptureMode::Window {
            let screen_x = local_x + self.capture.origin_x;
            let screen_y = local_y + self.capture.origin_y;
            self.hovered_win = self
                .windows
                .iter()
                .position(|w| w.contains(screen_x, screen_y));
        }
    }

    fn finish(&mut self, hwnd: HWND, image: Option<BgraImage>) {
        if let Some(cb) = self.on_complete.take() {
            cb(image);
        }
        unsafe {
            let _ = DestroyWindow(hwnd);
        }
    }

    fn paint(&mut self, hwnd: HWND) {
        let mut ps = PAINTSTRUCT::default();
        let _hdc = unsafe { BeginPaint(hwnd, &mut ps) };

        if self.rt.is_none() {
            if let Ok(rt) = WindowRenderTarget::new(
                &self.graphics,
                hwnd,
                self.capture.image.width,
                self.capture.image.height,
                96,
            ) {
                self.bitmap = rt.upload_bgra(&self.capture.image).ok();
                self.rt = Some(rt);
            }
        }

        if let Some(rt) = &self.rt {
            let w = self.capture.image.width as f32;
            let h = self.capture.image.height as f32;
            unsafe {
                rt.rt.BeginDraw();
            }
            if let Some(bmp) = &self.bitmap {
                let full = D2D_RECT_F {
                    left: 0.0,
                    top: 0.0,
                    right: w,
                    bottom: h,
                };
                unsafe {
                    rt.rt.DrawBitmap(
                        bmp,
                        Some(&full),
                        1.0,
                        windows::Win32::Graphics::Direct2D::D2D1_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR,
                        Some(&full),
                    );
                }

                let scrim = D2D1_COLOR_F {
                    r: 0.0,
                    g: 0.0,
                    b: 0.0,
                    a: 0.45,
                };

                if let Some((sx, sy, sw, sh)) = self.selection_rect() {
                    let sl = sx as f32;
                    let st = sy as f32;
                    let sr = (sx + sw) as f32;
                    let sb = (sy + sh) as f32;
                    // Draw 4 scrim rects around the clear cutout.
                    rt.fill_rect(D2D_RECT_F { left: 0.0, top: 0.0, right: w, bottom: st }, scrim);
                    rt.fill_rect(D2D_RECT_F { left: 0.0, top: sb, right: w, bottom: h }, scrim);
                    rt.fill_rect(D2D_RECT_F { left: 0.0, top: st, right: sl, bottom: sb }, scrim);
                    rt.fill_rect(D2D_RECT_F { left: sr, top: st, right: w, bottom: sb }, scrim);

                    let border = D2D1_COLOR_F {
                        r: 0.0,
                        g: 0.47,
                        b: 0.83,
                        a: 1.0,
                    };
                    rt.draw_rect(
                        D2D_RECT_F {
                            left: sl,
                            top: st,
                            right: sr,
                            bottom: sb,
                        },
                        border,
                        2.0,
                    );

                    // Dimension badge
                    let badge_text = format!("{sw} × {sh}");
                    let badge_y = if st >= 30.0 { st - 28.0 } else { st + 6.0 };
                    let badge_rect = D2D_RECT_F {
                        left: sl + 4.0,
                        top: badge_y,
                        right: (sl + 114.0).min(w - 4.0),
                        bottom: badge_y + 22.0,
                    };
                    rt.fill_rounded_rect(
                        badge_rect,
                        4.0,
                        D2D1_COLOR_F {
                            r: 0.1,
                            g: 0.1,
                            b: 0.1,
                            a: 0.88,
                        },
                    );
                    rt.draw_text(
                        &badge_text,
                        badge_rect,
                        &self.graphics.text_center,
                        D2D1_COLOR_F {
                            r: 1.0,
                            g: 1.0,
                            b: 1.0,
                            a: 1.0,
                        },
                    );
                } else {
                    rt.fill_rect(
                        D2D_RECT_F {
                            left: 0.0,
                            top: 0.0,
                            right: w,
                            bottom: h,
                        },
                        scrim,
                    );
                    let hint = match self.mode {
                        CaptureMode::Rect => "Drag to select region  •  Esc to cancel",
                        CaptureMode::Window => "Click a window to capture  •  Esc to cancel",
                        CaptureMode::Fullscreen => "Click to capture",
                    };
                    let hint_rect = D2D_RECT_F {
                        left: (w * 0.5 - 180.0).max(16.0),
                        top: 24.0,
                        right: (w * 0.5 + 180.0).min(w - 16.0),
                        bottom: 58.0,
                    };
                    rt.fill_rounded_rect(
                        hint_rect,
                        8.0,
                        D2D1_COLOR_F {
                            r: 0.12,
                            g: 0.12,
                            b: 0.12,
                            a: 0.9,
                        },
                    );
                    rt.draw_text(
                        hint,
                        hint_rect,
                        &self.graphics.text_center,
                        D2D1_COLOR_F {
                            r: 1.0,
                            g: 1.0,
                            b: 1.0,
                            a: 1.0,
                        },
                    );
                }
            }
            let _ = unsafe { rt.rt.EndDraw(None, None) };
        }

        unsafe {
            let _ = EndPaint(hwnd, &ps);
        }
    }
}

pub fn show_capture_overlay(
    graphics: Rc<SharedGraphics>,
    capture: DesktopCapture,
    mode: CaptureMode,
    windows: Vec<WindowRectInfo>,
    on_complete: Box<dyn FnOnce(Option<BgraImage>)>,
) -> Result<(), String> {
    let hinst = unsafe { GetModuleHandleW(None) }
        .map_err(|e| format!("GetModuleHandleW failed: {e}"))?;
    let cursor = unsafe { LoadCursorW(None, IDC_CROSS) }.unwrap_or_default();

    let wc = WNDCLASSEXW {
        cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
        style: CS_HREDRAW | CS_VREDRAW,
        lpfnWndProc: Some(overlay_wnd_proc),
        hInstance: hinst.into(),
        hCursor: cursor,
        lpszClassName: OVERLAY_CLASS_NAME,
        ..Default::default()
    };
    unsafe {
        let _ = RegisterClassExW(&wc);
    }

    let ox = capture.origin_x;
    let oy = capture.origin_y;
    let ow = capture.image.width as i32;
    let oh = capture.image.height as i32;

    let state = Rc::new(RefCell::new(OverlayState {
        graphics,
        capture,
        mode,
        windows,
        rt: None,
        bitmap: None,
        dragging: false,
        start_x: 0,
        start_y: 0,
        cur_x: 0,
        cur_y: 0,
        hovered_win: None,
        on_complete: Some(on_complete),
    }));

    let raw_ptr = Rc::into_raw(state);
    let hwnd = unsafe {
        CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
            OVERLAY_CLASS_NAME,
            w!("Rust Snip Overlay"),
            WS_POPUP,
            ox,
            oy,
            ow,
            oh,
            None,
            None,
            Some(hinst.into()),
            Some(raw_ptr.cast()),
        )
    }
    .map_err(|e| {
        unsafe {
            drop(Rc::from_raw(raw_ptr));
        }
        format!("CreateWindowExW overlay failed: {e}")
    })?;

    unsafe {
        let _ = ShowWindow(hwnd, SW_SHOW);
        let _ = SetForegroundWindow(hwnd);
    }
    Ok(())
}

fn signed_x(lp: LPARAM) -> i32 {
    (lp.0 as i16) as i32
}

fn signed_y(lp: LPARAM) -> i32 {
    ((lp.0 >> 16) as i16) as i32
}

unsafe extern "system" fn overlay_wnd_proc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    if msg == WM_NCCREATE {
        let cs = &*(lparam.0 as *const windows::Win32::UI::WindowsAndMessaging::CREATESTRUCTW);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, cs.lpCreateParams as isize);
        return DefWindowProcW(hwnd, msg, wparam, lparam);
    }

    let ptr = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *const RefCell<OverlayState>;
    if ptr.is_null() {
        return DefWindowProcW(hwnd, msg, wparam, lparam);
    }

    if msg == WM_NCDESTROY {
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
        drop(Rc::from_raw(ptr));
        return LRESULT(0);
    }

    let state_rc = std::mem::ManuallyDrop::new(Rc::from_raw(ptr));
    let result = match msg {
        WM_CREATE => LRESULT(0),
        WM_ERASEBKGND => LRESULT(1),
        WM_PAINT => {
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                s.paint(hwnd);
            }
            LRESULT(0)
        }
        WM_KEYDOWN => {
            if wparam.0 as u16 == VK_ESCAPE.0 {
                if let Ok(mut s) = state_rc.try_borrow_mut() {
                    s.finish(hwnd, None);
                }
            }
            LRESULT(0)
        }
        WM_RBUTTONDOWN => {
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                s.finish(hwnd, None);
            }
            LRESULT(0)
        }
        WM_LBUTTONDOWN => {
            let x = signed_x(lparam);
            let y = signed_y(lparam);
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                if s.mode == CaptureMode::Window {
                    s.update_hover(x, y);
                    let img = s
                        .selection_rect()
                        .and_then(|(sx, sy, sw, sh)| s.capture.image.crop(sx as u32, sy as u32, sw as u32, sh as u32).ok());
                    s.finish(hwnd, img);
                } else {
                    s.dragging = true;
                    s.start_x = x;
                    s.start_y = y;
                    s.cur_x = x;
                    s.cur_y = y;
                    let _ = SetCapture(hwnd);
                    let _ = InvalidateRect(Some(hwnd), None, false);
                }
            }
            LRESULT(0)
        }
        WM_MOUSEMOVE => {
            let x = signed_x(lparam);
            let y = signed_y(lparam);
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                s.update_hover(x, y);
                let _ = InvalidateRect(Some(hwnd), None, false);
            }
            LRESULT(0)
        }
        WM_LBUTTONUP => {
            let x = signed_x(lparam);
            let y = signed_y(lparam);
            let _ = ReleaseCapture();
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                if s.dragging {
                    s.dragging = false;
                    s.cur_x = x;
                    s.cur_y = y;
                    let img = s
                        .selection_rect()
                        .and_then(|(sx, sy, sw, sh)| s.capture.image.crop(sx as u32, sy as u32, sw as u32, sh as u32).ok());
                    s.finish(hwnd, img);
                }
            }
            LRESULT(0)
        }
        WM_DESTROY => LRESULT(0),
        _ => DefWindowProcW(hwnd, msg, wparam, lparam),
    };
    result
}
