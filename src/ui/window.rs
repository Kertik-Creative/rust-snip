use std::cell::RefCell;
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use crossbeam_channel::{unbounded, Receiver, Sender};
use windows::core::{w, PCWSTR};
use windows::Win32::Foundation::{HWND, LPARAM, LRESULT, POINT, RECT, WPARAM};
use windows::Win32::Graphics::Direct2D::Common::{D2D1_COLOR_F, D2D_RECT_F};
use windows_numerics::Vector2;
use windows::Win32::Graphics::Direct2D::{
    ID2D1Bitmap, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR,
    D2D1_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR,
};
use windows::Win32::Graphics::Dwm::{
    DwmExtendFrameIntoClientArea, DwmSetWindowAttribute, DWMSBT_TABBEDWINDOW,
    DWMWA_SYSTEMBACKDROP_TYPE, DWMWA_USE_IMMERSIVE_DARK_MODE, DWMWA_WINDOW_CORNER_PREFERENCE,
    DWMWCP_ROUND, DWM_SYSTEMBACKDROP_TYPE, DWM_WINDOW_CORNER_PREFERENCE,
};
use windows::Win32::Graphics::Gdi::{
    BeginPaint, EndPaint, GetMonitorInfoW, InvalidateRect, MonitorFromWindow, ScreenToClient,
    MONITORINFO, MONITOR_DEFAULTTONEAREST, PAINTSTRUCT,
};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::UI::Controls::MARGINS;
use windows::Win32::UI::HiDpi::{
    GetDpiForSystem, GetDpiForWindow, SetProcessDpiAwarenessContext,
    DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2,
};
use windows::Win32::UI::Input::KeyboardAndMouse::{
    GetKeyState, ReleaseCapture, SetCapture, VK_CONTROL, VK_ESCAPE, VK_RETURN,
};
use windows::Win32::UI::Shell::{
    SHAppBarMessage, ABE_BOTTOM, ABE_LEFT, ABE_RIGHT, ABE_TOP, ABM_GETAUTOHIDEBAREX, ABM_GETSTATE,
    ABS_AUTOHIDE, APPBARDATA,
};
use windows::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DispatchMessageW, GetClientRect, GetMessageW,
    GetWindowLongPtrW, IsZoomed, LoadCursorW, PostMessageW, PostQuitMessage, RegisterClassExW,
    SetForegroundWindow, SetWindowLongPtrW, SetWindowPos, ShowWindow, TranslateMessage,
    CS_DBLCLKS, CS_HREDRAW, CS_VREDRAW, GWLP_USERDATA, HTBOTTOM, HTBOTTOMLEFT, HTBOTTOMRIGHT,
    HTCAPTION, HTCLIENT, HTCLOSE, HTLEFT, HTMAXBUTTON, HTMINBUTTON, HTRIGHT, HTTOP, HTTOPLEFT,
    HTTOPRIGHT, IDC_ARROW, MINMAXINFO, MSG, NCCALCSIZE_PARAMS, SWP_FRAMECHANGED, SWP_NOACTIVATE,
    SWP_NOMOVE, SWP_NOSIZE, SWP_NOZORDER, SW_HIDE, SW_MAXIMIZE, SW_MINIMIZE, SW_RESTORE, SW_SHOW,
    WM_APP, WM_CAPTURECHANGED, WM_CLOSE, WM_COMMAND, WM_CREATE, WM_DESTROY, WM_DPICHANGED,
    WM_ERASEBKGND, WM_GETMINMAXINFO, WM_HOTKEY, WM_KEYDOWN, WM_LBUTTONDBLCLK, WM_LBUTTONDOWN,
    WM_LBUTTONUP, WM_MOUSEMOVE, WM_MOUSEWHEEL, WM_NCACTIVATE, WM_NCCALCSIZE, WM_NCCREATE,
    WM_NCDESTROY, WM_NCHITTEST, WM_NCLBUTTONDOWN, WM_NCLBUTTONUP, WM_NCPAINT, WM_PAINT,
    WM_SETTINGCHANGE, WM_SIZE,
    WNDCLASSEXW, WS_EX_APPWINDOW, WS_OVERLAPPEDWINDOW,
};
use windows_core::BOOL;

use crate::capture::dxgi::capture_virtual_desktop;
use crate::capture::windows_enum::enumerate_snap_windows;
use crate::core::annotation::{Annotation, AnnotationDoc, Point2D, ToolKind};
use crate::core::config::{CaptureMode, SnipConfig};
use crate::core::image::{arrow_head_points, BgraImage};
use crate::platform::clipboard::{copy_image_to_clipboard, copy_text_to_clipboard};
use crate::platform::ipc::{start_ipc_server, IpcCommand, IpcServerHandle};
use crate::platform::ocr::recognize_image_text;
use crate::platform::tray::{
    TrayHost, TRAY_CMD_DELAY_3S, TRAY_CMD_DELAY_5S, TRAY_CMD_EXIT, TRAY_CMD_NEW_SNIP,
    TRAY_CMD_SHOW_EDITOR, WM_APP_TRAY_ICON,
};
use crate::platform::wic::{prompt_save_dialog, save_image_to_path};
use crate::ui::overlay::show_capture_overlay;
use crate::ui::renderer::{SharedGraphics, WindowRenderTarget};
use crate::ui::theme::{argb_to_color_f, query_system_theme, ThemeTokens};

const WINDOW_CLASS_NAME: PCWSTR = w!("RustSnipMainWindow");
const WM_APP_WAKEUP: u32 = WM_APP + 20;

const TITLEBAR_H: f32 = 36.0;
const TOOLBAR_H: f32 = 46.0;
const STATUSBAR_H: f32 = 28.0;
const CAPTION_BTN_W: f32 = 46.0;
const RESIZE_BORDER_DIP: f32 = 6.0;

const COLOR_SWATCHES: [u32; 5] = [
    0xFFE8_1123, // Red
    0xFF00_78D4, // Fluent Blue
    0xFFFF_EA00, // Yellow
    0xFF10_7C10, // Green
    0xFFFF_FFFF, // White
];

#[derive(Debug, Clone)]
enum WorkerEvent {
    DelayCaptureReady { gen: u64 },
    OcrComplete { gen: u64, result: Result<String, String> },
    SaveComplete { gen: u64, result: Result<String, String> },
    IpcCommand(IpcCommand),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ButtonId {
    NewSnip,
    Mode,
    Delay,
    ToolSelect,
    ToolPen,
    ToolHighlighter,
    ToolArrow,
    ToolRect,
    ToolBlur,
    ToolCrop,
    Swatch(usize),
    Undo,
    Redo,
    ZoomOut,
    ZoomReset,
    ZoomIn,
    Copy,
    Save,
    Ocr,
}

#[derive(Debug, Clone, Copy)]
struct UiButton {
    id: ButtonId,
    rect: D2D_RECT_F,
    label: &'static str,
}

pub struct SnipWindow {
    hwnd: HWND,
    dpi: u32,
    width_dip: f32,
    height_dip: f32,
    maximized: bool,
    theme: ThemeTokens,
    graphics: Rc<SharedGraphics>,
    rt: Option<WindowRenderTarget>,
    config: SnipConfig,
    image: Option<BgraImage>,
    bitmap: Option<ID2D1Bitmap>,
    doc: AnnotationDoc,
    tool: ToolKind,
    active_color: u32,
    zoom: f32,
    pan_x: f32,
    pan_y: f32,
    panning: bool,
    pan_last: Point2D,
    drawing_active: bool,
    draft_points: Vec<Point2D>,
    draft_start: Point2D,
    draft_end: Point2D,
    crop_box: Option<(f32, f32, f32, f32)>,
    hover_btn: Option<ButtonId>,
    buttons: Vec<UiButton>,
    status_text: String,
    alive: Arc<AtomicBool>,
    generation: Arc<AtomicU64>,
    event_tx: Sender<WorkerEvent>,
    event_rx: Receiver<WorkerEvent>,
    tray: Option<TrayHost>,
    _ipc: Option<IpcServerHandle>,
    force_exit: bool,
}

impl SnipWindow {
    fn layout_buttons(&mut self) {
        self.buttons.clear();
        let y0 = TITLEBAR_H + 6.0;
        let y1 = TITLEBAR_H + TOOLBAR_H - 6.0;
        let mut x = 10.0;

        let mut push_btn = |x: &mut f32, id: ButtonId, w: f32, label: &'static str| {
            self.buttons.push(UiButton {
                id,
                rect: D2D_RECT_F {
                    left: *x,
                    top: y0,
                    right: *x + w,
                    bottom: y1,
                },
                label,
            });
            *x += w + 4.0;
        };

        push_btn(&mut x, ButtonId::NewSnip, 62.0, "New");
        let mode_label = match self.config.mode {
            CaptureMode::Rect => "Rect",
            CaptureMode::Window => "Window",
            CaptureMode::Fullscreen => "Full",
        };
        push_btn(&mut x, ButtonId::Mode, 60.0, mode_label);
        let delay_label = match self.config.delay_secs {
            3 => "3s",
            5 => "5s",
            10 => "10s",
            _ => "0s",
        };
        push_btn(&mut x, ButtonId::Delay, 36.0, delay_label);
        x += 8.0;

        push_btn(&mut x, ButtonId::ToolSelect, 44.0, "Pan");
        push_btn(&mut x, ButtonId::ToolPen, 44.0, "Pen");
        push_btn(&mut x, ButtonId::ToolHighlighter, 52.0, "Mark");
        push_btn(&mut x, ButtonId::ToolArrow, 52.0, "Arrow");
        push_btn(&mut x, ButtonId::ToolRect, 46.0, "Box");
        push_btn(&mut x, ButtonId::ToolBlur, 46.0, "Blur");
        push_btn(&mut x, ButtonId::ToolCrop, 46.0, "Crop");
        x += 8.0;

        for idx in 0..COLOR_SWATCHES.len() {
            push_btn(&mut x, ButtonId::Swatch(idx), 22.0, "");
        }
        x += 8.0;

        push_btn(&mut x, ButtonId::Undo, 46.0, "Undo");
        push_btn(&mut x, ButtonId::Redo, 46.0, "Redo");
        x += 8.0;

        push_btn(&mut x, ButtonId::ZoomOut, 28.0, "-");
        push_btn(&mut x, ButtonId::ZoomReset, 48.0, "100%");
        push_btn(&mut x, ButtonId::ZoomIn, 28.0, "+");

        // Right-aligned action buttons
        let mut rx = (self.width_dip - 10.0).max(x + 170.0);
        for (id, w, label) in [
            (ButtonId::Ocr, 52.0, "OCR"),
            (ButtonId::Save, 54.0, "Save"),
            (ButtonId::Copy, 56.0, "Copy"),
        ] {
            rx -= w;
            self.buttons.push(UiButton {
                id,
                rect: D2D_RECT_F {
                    left: rx,
                    top: y0,
                    right: rx + w,
                    bottom: y1,
                },
                label,
            });
            rx -= 6.0;
        }
    }

    fn canvas_rect(&self) -> D2D_RECT_F {
        D2D_RECT_F {
            left: 0.0,
            top: TITLEBAR_H + TOOLBAR_H,
            right: self.width_dip,
            bottom: (self.height_dip - STATUSBAR_H).max(TITLEBAR_H + TOOLBAR_H + 20.0),
        }
    }

    fn image_draw_rect(&self, img: &BgraImage) -> D2D_RECT_F {
        let cr = self.canvas_rect();
        let cw = (cr.right - cr.left).max(1.0);
        let ch = (cr.bottom - cr.top).max(1.0);
        let dw = img.width as f32 * self.zoom;
        let dh = img.height as f32 * self.zoom;
        let left = cr.left + (cw - dw) * 0.5 + self.pan_x;
        let top = cr.top + (ch - dh) * 0.5 + self.pan_y;
        D2D_RECT_F {
            left,
            top,
            right: left + dw,
            bottom: top + dh,
        }
    }

    fn dip_to_image(&self, x_dip: f32, y_dip: f32) -> Option<Point2D> {
        let img = self.image.as_ref()?;
        let dr = self.image_draw_rect(img);
        Some(Point2D {
            x: (x_dip - dr.left) / self.zoom,
            y: (y_dip - dr.top) / self.zoom,
        })
    }

    fn fit_zoom(&mut self) {
        let Some(img) = &self.image else {
            self.zoom = 1.0;
            self.pan_x = 0.0;
            self.pan_y = 0.0;
            return;
        };
        let cr = self.canvas_rect();
        let cw = (cr.right - cr.left - 32.0).max(32.0);
        let ch = (cr.bottom - cr.top - 32.0).max(32.0);
        let zx = cw / img.width.max(1) as f32;
        let zy = ch / img.height.max(1) as f32;
        self.zoom = zx.min(zy).clamp(0.1, 1.0);
        self.pan_x = 0.0;
        self.pan_y = 0.0;
    }

    fn set_captured_image(&mut self, img: BgraImage) {
        self.bitmap = self.rt.as_ref().and_then(|rt| rt.upload_bgra(&img).ok());
        self.status_text = format!("Captured {} × {} px", img.width, img.height);
        self.image = Some(img);
        self.doc = AnnotationDoc::default();
        self.crop_box = None;
        self.fit_zoom();
        let _ = unsafe { InvalidateRect(Some(self.hwnd), None, false) };
    }

    fn trigger_capture_flow(&mut self, override_delay: Option<u32>) {
        let delay = override_delay.unwrap_or(self.config.delay_secs);
        if delay > 0 {
            let gen = self.generation.fetch_add(1, Ordering::AcqRel) + 1;
            let current_gen = Arc::clone(&self.generation);
            let alive = Arc::clone(&self.alive);
            let tx = self.event_tx.clone();
            let hwnd_raw = self.hwnd.0 as isize;
            self.status_text = format!("Capturing in {delay}s...");
            let _ = unsafe { InvalidateRect(Some(self.hwnd), None, false) };
            thread::spawn(move || {
                thread::sleep(Duration::from_secs(delay as u64));
                if alive.load(Ordering::Acquire) && current_gen.load(Ordering::Acquire) == gen {
                    let _ = tx.send(WorkerEvent::DelayCaptureReady { gen });
                    unsafe {
                        let _ = PostMessageW(Some(HWND(hwnd_raw as *mut _)), WM_APP_WAKEUP, WPARAM(0), LPARAM(0));
                    }
                }
            });
            return;
        }
        self.execute_capture_now();
    }

    fn execute_capture_now(&mut self) {
        unsafe {
            let _ = ShowWindow(self.hwnd, SW_HIDE);
        }
        // Brief yield so DWM removes our window before desktop capture.
        thread::sleep(Duration::from_millis(180));

        let cap = match capture_virtual_desktop() {
            Ok(c) => c,
            Err(e) => {
                unsafe {
                    let _ = ShowWindow(self.hwnd, SW_SHOW);
                }
                self.status_text = format!("Capture failed: {e}");
                let _ = unsafe { InvalidateRect(Some(self.hwnd), None, false) };
                return;
            }
        };

        if self.config.mode == CaptureMode::Fullscreen {
            let img = cap.image;
            unsafe {
                let _ = ShowWindow(self.hwnd, SW_SHOW);
                let _ = SetForegroundWindow(self.hwnd);
            }
            self.set_captured_image(img);
            return;
        }

        let windows = if self.config.mode == CaptureMode::Window {
            enumerate_snap_windows(Some(self.hwnd))
        } else {
            Vec::new()
        };

        let main_hwnd = self.hwnd;
        let tx = self.event_tx.clone();
        let _ = tx;
        let graphics = Rc::clone(&self.graphics);

        // We pass a raw pointer via Rc::into_raw-free callback using a channel? No, overlay runs on UI thread!
        // Use a static/shared slot or PostMessageW? Even simpler: store result in an Arc<Mutex<Option<BgraImage>>>?
        // Actually overlay runs on the same UI thread! We can pass a closure that posts a custom message or updates via Rc.
        // Wait: SnipWindow is already in Rc<RefCell<SnipWindow>> in GWLP_USERDATA!
        let self_ptr = unsafe { GetWindowLongPtrW(main_hwnd, GWLP_USERDATA) };
        let res = show_capture_overlay(
            graphics,
            cap,
            self.config.mode,
            windows,
            Box::new(move |maybe_img| {
                unsafe {
                    let _ = ShowWindow(main_hwnd, SW_SHOW);
                    let _ = SetForegroundWindow(main_hwnd);
                }
                if self_ptr != 0 {
                    let rc = unsafe { Rc::from_raw(self_ptr as *const RefCell<SnipWindow>) };
                    if let Ok(mut win) = rc.try_borrow_mut() {
                        if let Some(img) = maybe_img {
                            win.set_captured_image(img);
                        } else {
                            win.status_text = "Capture cancelled".to_string();
                            let _ = unsafe { InvalidateRect(Some(main_hwnd), None, false) };
                        }
                    }
                    std::mem::forget(rc);
                }
            }),
        );
        if let Err(e) = res {
            unsafe {
                let _ = ShowWindow(main_hwnd, SW_SHOW);
            }
            self.status_text = format!("Overlay error: {e}");
            let _ = unsafe { InvalidateRect(Some(main_hwnd), None, false) };
        }
    }

    fn flattened_image(&self) -> Option<BgraImage> {
        let img = self.image.as_ref()?;
        Some(img.flatten_with_annotations(&self.doc))
    }

    fn copy_to_clipboard(&mut self) {
        let Some(flat) = self.flattened_image() else {
            self.status_text = "Nothing to copy".to_string();
            return;
        };
        match copy_image_to_clipboard(Some(self.hwnd), &flat) {
            Ok(()) => self.status_text = "Copied image to clipboard (CF_DIBV5 + PNG)".to_string(),
            Err(e) => self.status_text = format!("Copy failed: {e}"),
        }
    }

    fn save_as(&mut self) {
        let Some(flat) = self.flattened_image() else {
            self.status_text = "Nothing to save".to_string();
            return;
        };
        match prompt_save_dialog(self.hwnd, "Screenshot.png") {
            Ok(Some(path)) => {
                let gen = self.generation.load(Ordering::Acquire);
                let current_gen = Arc::clone(&self.generation);
                let alive = Arc::clone(&self.alive);
                let tx = self.event_tx.clone();
                let hwnd_raw = self.hwnd.0 as isize;
                self.status_text = "Saving image...".to_string();
                thread::spawn(move || {
                    let res = save_image_to_path(&flat, &path)
                        .map(|()| format!("Saved to {}", path.display()));
                    if alive.load(Ordering::Acquire) && current_gen.load(Ordering::Acquire) == gen
                    {
                        let _ = tx.send(WorkerEvent::SaveComplete { gen, result: res });
                        unsafe {
                            let _ = PostMessageW(
                                Some(HWND(hwnd_raw as *mut _)),
                                WM_APP_WAKEUP,
                                WPARAM(0),
                                LPARAM(0),
                            );
                        }
                    }
                });
            }
            Ok(None) => self.status_text = "Save cancelled".to_string(),
            Err(e) => self.status_text = format!("Save dialog failed: {e}"),
        }
    }

    fn run_ocr(&mut self) {
        let Some(flat) = self.flattened_image() else {
            self.status_text = "Nothing to OCR".to_string();
            return;
        };
        let gen = self.generation.load(Ordering::Acquire);
        let current_gen = Arc::clone(&self.generation);
        let alive = Arc::clone(&self.alive);
        let tx = self.event_tx.clone();
        let hwnd_raw = self.hwnd.0 as isize;
        self.status_text = "Running Windows OCR...".to_string();
        thread::spawn(move || {
            let res = recognize_image_text(&flat);
            if alive.load(Ordering::Acquire) && current_gen.load(Ordering::Acquire) == gen {
                let _ = tx.send(WorkerEvent::OcrComplete { gen, result: res });
                unsafe {
                    let _ = PostMessageW(
                        Some(HWND(hwnd_raw as *mut _)),
                        WM_APP_WAKEUP,
                        WPARAM(0),
                        LPARAM(0),
                    );
                }
            }
        });
    }

    fn apply_crop_if_ready(&mut self) {
        let Some((x0, y0, x1, y1)) = self.crop_box.take() else {
            return;
        };
        let Some(img) = &self.image else {
            return;
        };
        let lx = x0.min(x1).max(0.0).floor() as u32;
        let ly = y0.min(y1).max(0.0).floor() as u32;
        let rx = x0.max(x1).min(img.width as f32).ceil() as u32;
        let by = y0.max(y1).min(img.height as f32).ceil() as u32;
        let cw = rx.saturating_sub(lx);
        let ch = by.saturating_sub(ly);
        if cw < 4 || ch < 4 {
            return;
        }
        if let Ok(cropped) = img.crop(lx, ly, cw, ch) {
            self.doc.offset_after_crop(lx as f32, ly as f32);
            self.bitmap = self.rt.as_ref().and_then(|rt| rt.upload_bgra(&cropped).ok());
            self.status_text = format!("Cropped to {} × {} px", cropped.width, cropped.height);
            self.image = Some(cropped);
            self.fit_zoom();
        }
    }

    fn handle_button_click(&mut self, id: ButtonId) {
        match id {
            ButtonId::NewSnip => self.trigger_capture_flow(None),
            ButtonId::Mode => {
                self.config.mode = self.config.mode.next();
                let _ = self.config.save();
                self.layout_buttons();
            }
            ButtonId::Delay => {
                self.config.delay_secs = match self.config.delay_secs {
                    0 => 3,
                    3 => 5,
                    5 => 10,
                    _ => 0,
                };
                let _ = self.config.save();
                self.layout_buttons();
            }
            ButtonId::ToolSelect => self.tool = ToolKind::Select,
            ButtonId::ToolPen => self.tool = ToolKind::Pen,
            ButtonId::ToolHighlighter => self.tool = ToolKind::Highlighter,
            ButtonId::ToolArrow => self.tool = ToolKind::Arrow,
            ButtonId::ToolRect => self.tool = ToolKind::Rect,
            ButtonId::ToolBlur => self.tool = ToolKind::Blur,
            ButtonId::ToolCrop => {
                self.tool = ToolKind::Crop;
                self.status_text = "Drag crop area, press Enter to apply or Esc to cancel".to_string();
            }
            ButtonId::Swatch(idx) => {
                if let Some(&c) = COLOR_SWATCHES.get(idx) {
                    self.active_color = c;
                }
            }
            ButtonId::Undo => {
                self.doc.undo();
            }
            ButtonId::Redo => {
                self.doc.redo();
            }
            ButtonId::ZoomOut => {
                self.zoom = (self.zoom * 0.8).clamp(0.1, 8.0);
            }
            ButtonId::ZoomReset => {
                self.zoom = 1.0;
                self.pan_x = 0.0;
                self.pan_y = 0.0;
            }
            ButtonId::ZoomIn => {
                self.zoom = (self.zoom * 1.25).clamp(0.1, 8.0);
            }
            ButtonId::Copy => self.copy_to_clipboard(),
            ButtonId::Save => self.save_as(),
            ButtonId::Ocr => self.run_ocr(),
        }
        let _ = unsafe { InvalidateRect(Some(self.hwnd), None, false) };
    }

    fn process_worker_events(&mut self) {
        while let Ok(ev) = self.event_rx.try_recv() {
            match ev {
                WorkerEvent::DelayCaptureReady { gen } => {
                    if gen == self.generation.load(Ordering::Acquire) {
                        self.execute_capture_now();
                    }
                }
                WorkerEvent::OcrComplete { gen, result } => {
                    if gen == self.generation.load(Ordering::Acquire) {
                        match result {
                            Ok(text) => {
                                let trimmed = text.trim();
                                if trimmed.is_empty() {
                                    self.status_text = "OCR found no text".to_string();
                                } else {
                                    match copy_text_to_clipboard(Some(self.hwnd), trimmed) {
                                        Ok(()) => {
                                            let words = trimmed.split_whitespace().count();
                                            self.status_text =
                                                format!("OCR copied {words} words to clipboard");
                                        }
                                        Err(e) => self.status_text = format!("OCR copy failed: {e}"),
                                    }
                                }
                            }
                            Err(e) => self.status_text = format!("OCR failed: {e}"),
                        }
                    }
                }
                WorkerEvent::SaveComplete { gen, result } => {
                    if gen == self.generation.load(Ordering::Acquire) {
                        self.status_text = match result {
                            Ok(msg) => msg,
                            Err(e) => e,
                        };
                    }
                }
                WorkerEvent::IpcCommand(cmd) => {
                    unsafe {
                        let _ = ShowWindow(self.hwnd, SW_SHOW);
                        let _ = SetForegroundWindow(self.hwnd);
                    }
                    match cmd {
                        IpcCommand::Activate => {}
                        IpcCommand::CaptureRect => {
                            self.config.mode = CaptureMode::Rect;
                            self.trigger_capture_flow(Some(0));
                        }
                        IpcCommand::CaptureFullscreen => {
                            self.config.mode = CaptureMode::Fullscreen;
                            self.trigger_capture_flow(Some(0));
                        }
                    }
                }
            }
        }
        let _ = unsafe { InvalidateRect(Some(self.hwnd), None, false) };
    }

    fn paint(&mut self) {
        let mut ps = PAINTSTRUCT::default();
        let _hdc = unsafe { BeginPaint(self.hwnd, &mut ps) };

        let mut rc = RECT::default();
        unsafe {
            let _ = GetClientRect(self.hwnd, &mut rc);
        }
        let px_w = (rc.right - rc.left).max(1) as u32;
        let px_h = (rc.bottom - rc.top).max(1) as u32;

        if self.rt.is_none() {
            if let Ok(rt) = WindowRenderTarget::new(&self.graphics, self.hwnd, px_w, px_h, self.dpi)
            {
                if let Some(img) = &self.image {
                    self.bitmap = rt.upload_bgra(img).ok();
                }
                self.rt = Some(rt);
            }
        }

        let Some(rt) = &self.rt else {
            unsafe {
                let _ = EndPaint(self.hwnd, &ps);
            }
            return;
        };

        unsafe {
            rt.rt.BeginDraw();
            rt.rt.Clear(Some(&self.theme.surface_base));
        }

        // Titlebar text
        rt.draw_text(
            "Rust Snip",
            D2D_RECT_F {
                left: 14.0,
                top: 0.0,
                right: 220.0,
                bottom: TITLEBAR_H,
            },
            &self.graphics.text_bold,
            self.theme.text_primary,
        );

        // Caption buttons (Min / Max / Close)
        let cap_y0 = 0.0;
        let cap_y1 = TITLEBAR_H;
        let close_l = self.width_dip - CAPTION_BTN_W;
        let max_l = close_l - CAPTION_BTN_W;
        let min_l = max_l - CAPTION_BTN_W;

        for (l, glyph) in [(min_l, "—"), (max_l, if self.maximized { "❐" } else { "□" }), (close_l, "✕")] {
            rt.draw_text(
                glyph,
                D2D_RECT_F {
                    left: l,
                    top: cap_y0,
                    right: l + CAPTION_BTN_W,
                    bottom: cap_y1,
                },
                &self.graphics.text_center,
                self.theme.text_primary,
            );
        }

        // Toolbar background + 1px hairline
        rt.fill_rect(
            D2D_RECT_F {
                left: 0.0,
                top: TITLEBAR_H,
                right: self.width_dip,
                bottom: TITLEBAR_H + TOOLBAR_H,
            },
            self.theme.toolbar_bg,
        );
        rt.draw_line(
            Vector2 {
                X: 0.0,
                Y: TITLEBAR_H + TOOLBAR_H,
            },
            Vector2 {
                X: self.width_dip,
                Y: TITLEBAR_H + TOOLBAR_H,
            },
            self.theme.border_hairline,
            1.0,
        );

        // Buttons
        for btn in &self.buttons {
            let is_active = matches!(
                (btn.id, self.tool),
                (ButtonId::ToolSelect, ToolKind::Select)
                    | (ButtonId::ToolPen, ToolKind::Pen)
                    | (ButtonId::ToolHighlighter, ToolKind::Highlighter)
                    | (ButtonId::ToolArrow, ToolKind::Arrow)
                    | (ButtonId::ToolRect, ToolKind::Rect)
                    | (ButtonId::ToolBlur, ToolKind::Blur)
                    | (ButtonId::ToolCrop, ToolKind::Crop)
            );
            let is_hover = self.hover_btn == Some(btn.id);

            if let ButtonId::Swatch(idx) = btn.id {
                let c = COLOR_SWATCHES[idx];
                let inset = D2D_RECT_F {
                    left: btn.rect.left + 3.0,
                    top: btn.rect.top + 8.0,
                    right: btn.rect.right - 3.0,
                    bottom: btn.rect.bottom - 8.0,
                };
                rt.fill_rounded_rect(inset, 4.0, argb_to_color_f(c));
                if self.active_color == c {
                    rt.draw_rounded_rect(btn.rect, 5.0, self.theme.accent, 2.0);
                }
                continue;
            }

            if btn.id == ButtonId::NewSnip {
                rt.fill_rounded_rect(btn.rect, 6.0, self.theme.accent);
                rt.draw_text(
                    btn.label,
                    btn.rect,
                    &self.graphics.text_center,
                    D2D1_COLOR_F {
                        r: 1.0,
                        g: 1.0,
                        b: 1.0,
                        a: 1.0,
                    },
                );
                continue;
            }

            if is_active {
                rt.fill_rounded_rect(btn.rect, 6.0, self.theme.control_active);
                rt.draw_rounded_rect(btn.rect, 6.0, self.theme.accent, 1.0);
            } else if is_hover {
                rt.fill_rounded_rect(btn.rect, 6.0, self.theme.control_hover);
            }
            rt.draw_text(btn.label, btn.rect, &self.graphics.text_center, self.theme.text_primary);
        }

        // Canvas
        let cr = self.canvas_rect();
        rt.fill_rect(cr, self.theme.canvas_bg);

        if let (Some(img), Some(bmp)) = (&self.image, &self.bitmap) {
            let dr = self.image_draw_rect(img);
            let interp = if self.zoom >= 2.0 {
                D2D1_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR
            } else {
                D2D1_BITMAP_INTERPOLATION_MODE_LINEAR
            };
            let src = D2D_RECT_F {
                left: 0.0,
                top: 0.0,
                right: img.width as f32,
                bottom: img.height as f32,
            };
            unsafe {
                rt.rt.PushAxisAlignedClip(
                    &cr,
                    windows::Win32::Graphics::Direct2D::D2D1_ANTIALIAS_MODE_PER_PRIMITIVE,
                );
                rt.rt.DrawBitmap(bmp, Some(&dr), 1.0, interp, Some(&src));
            }

            // Render committed annotations + active draft
            for ann in &self.doc.items {
                draw_annotation_d2d(rt, ann, dr.left, dr.top, self.zoom);
            }
            if self.drawing_active {
                match self.tool {
                    ToolKind::Pen => {
                        let tmp = Annotation::Pen {
                            points: self.draft_points.clone(),
                            color: self.active_color,
                            width: self.config.pen_width,
                        };
                        draw_annotation_d2d(rt, &tmp, dr.left, dr.top, self.zoom);
                    }
                    ToolKind::Highlighter => {
                        let tmp = Annotation::Highlighter {
                            points: self.draft_points.clone(),
                            color: self.config.highlighter_color,
                            width: 14.0,
                        };
                        draw_annotation_d2d(rt, &tmp, dr.left, dr.top, self.zoom);
                    }
                    ToolKind::Arrow => {
                        let tmp = Annotation::Arrow {
                            start: self.draft_start,
                            end: self.draft_end,
                            color: self.active_color,
                            width: self.config.pen_width,
                        };
                        draw_annotation_d2d(rt, &tmp, dr.left, dr.top, self.zoom);
                    }
                    ToolKind::Rect => {
                        let tmp = Annotation::Rect {
                            x0: self.draft_start.x,
                            y0: self.draft_start.y,
                            x1: self.draft_end.x,
                            y1: self.draft_end.y,
                            color: self.active_color,
                            width: self.config.pen_width,
                        };
                        draw_annotation_d2d(rt, &tmp, dr.left, dr.top, self.zoom);
                    }
                    ToolKind::Blur => {
                        let tmp = Annotation::Blur {
                            x0: self.draft_start.x,
                            y0: self.draft_start.y,
                            x1: self.draft_end.x,
                            y1: self.draft_end.y,
                        };
                        draw_annotation_d2d(rt, &tmp, dr.left, dr.top, self.zoom);
                    }
                    _ => {}
                }
            }

            if let Some((cx0, cy0, cx1, cy1)) = self.crop_box {
                let rect = D2D_RECT_F {
                    left: dr.left + cx0.min(cx1) * self.zoom,
                    top: dr.top + cy0.min(cy1) * self.zoom,
                    right: dr.left + cx0.max(cx1) * self.zoom,
                    bottom: dr.top + cy0.max(cy1) * self.zoom,
                };
                rt.draw_rect(rect, self.theme.accent, 2.0);
            }

            unsafe {
                rt.rt.PopAxisAlignedClip();
            }
        } else {
            rt.draw_text(
                "Click 'New' or press Ctrl+Shift+S to capture a screenshot",
                cr,
                &self.graphics.text_center,
                self.theme.text_secondary,
            );
        }

        // Status bar
        let sb_rect = D2D_RECT_F {
            left: 0.0,
            top: cr.bottom,
            right: self.width_dip,
            bottom: self.height_dip,
        };
        rt.fill_rect(sb_rect, self.theme.status_bg);
        rt.draw_line(
            Vector2 { X: 0.0, Y: cr.bottom },
            Vector2 {
                X: self.width_dip,
                Y: cr.bottom,
            },
            self.theme.border_hairline,
            1.0,
        );
        let zoom_pct = (self.zoom * 100.0).round() as i32;
        let footer = format!("{}  |  Tool: {}  |  Zoom: {zoom_pct}%", self.status_text, self.tool.label());
        rt.draw_text(
            &footer,
            D2D_RECT_F {
                left: 12.0,
                top: cr.bottom,
                right: self.width_dip - 12.0,
                bottom: self.height_dip,
            },
            &self.graphics.text_body,
            self.theme.text_secondary,
        );

        let _ = unsafe { rt.rt.EndDraw(None, None) };
        unsafe {
            let _ = EndPaint(self.hwnd, &ps);
        }
    }
}

fn draw_annotation_d2d(
    rt: &WindowRenderTarget,
    ann: &Annotation,
    ox: f32,
    oy: f32,
    zoom: f32,
) {
    let to_pt = |p: Point2D| Vector2 {
        X: ox + p.x * zoom,
        Y: oy + p.y * zoom,
    };
    match ann {
        Annotation::Pen {
            points,
            color,
            width,
        } => {
            let c = argb_to_color_f(*color);
            for win in points.windows(2) {
                rt.draw_line(to_pt(win[0]), to_pt(win[1]), c, (*width * zoom).max(1.0));
            }
        }
        Annotation::Highlighter {
            points,
            color,
            width,
        } => {
            let mut c = argb_to_color_f(*color);
            c.a = 0.35;
            for win in points.windows(2) {
                rt.draw_line(to_pt(win[0]), to_pt(win[1]), c, (*width * zoom).max(4.0));
            }
        }
        Annotation::Arrow {
            start,
            end,
            color,
            width,
        } => {
            let c = argb_to_color_f(*color);
            let w = (*width * zoom).max(1.5);
            rt.draw_line(to_pt(*start), to_pt(*end), c, w);
            let (h1, h2) = arrow_head_points(*start, *end, (*width * 3.5).max(12.0));
            rt.draw_line(to_pt(*end), to_pt(h1), c, w);
            rt.draw_line(to_pt(*end), to_pt(h2), c, w);
        }
        Annotation::Rect {
            x0,
            y0,
            x1,
            y1,
            color,
            width,
        } => {
            let c = argb_to_color_f(*color);
            rt.draw_rect(
                D2D_RECT_F {
                    left: ox + x0.min(*x1) * zoom,
                    top: oy + y0.min(*y1) * zoom,
                    right: ox + x0.max(*x1) * zoom,
                    bottom: oy + y0.max(*y1) * zoom,
                },
                c,
                (*width * zoom).max(1.5),
            );
        }
        Annotation::Blur { x0, y0, x1, y1 } => {
            let r = D2D_RECT_F {
                left: ox + x0.min(*x1) * zoom,
                top: oy + y0.min(*y1) * zoom,
                right: ox + x0.max(*x1) * zoom,
                bottom: oy + y0.max(*y1) * zoom,
            };
            rt.fill_rect(
                r,
                D2D1_COLOR_F {
                    r: 0.5,
                    g: 0.5,
                    b: 0.5,
                    a: 0.55,
                },
            );
            rt.draw_rect(
                r,
                D2D1_COLOR_F {
                    r: 0.9,
                    g: 0.9,
                    b: 0.9,
                    a: 0.9,
                },
                1.0,
            );
        }
    }
}

fn apply_dwm_frame(hwnd: HWND, is_dark: bool) {
    let dark_val = BOOL::from(is_dark);
    let _ = unsafe {
        DwmSetWindowAttribute(
            hwnd,
            DWMWA_USE_IMMERSIVE_DARK_MODE,
            (&raw const dark_val).cast(),
            std::mem::size_of::<BOOL>() as u32,
        )
    };
    let backdrop: DWM_SYSTEMBACKDROP_TYPE = DWMSBT_TABBEDWINDOW;
    let _ = unsafe {
        DwmSetWindowAttribute(
            hwnd,
            DWMWA_SYSTEMBACKDROP_TYPE,
            (&raw const backdrop).cast(),
            std::mem::size_of::<DWM_SYSTEMBACKDROP_TYPE>() as u32,
        )
    };
    let corner: DWM_WINDOW_CORNER_PREFERENCE = DWMWCP_ROUND;
    let _ = unsafe {
        DwmSetWindowAttribute(
            hwnd,
            DWMWA_WINDOW_CORNER_PREFERENCE,
            (&raw const corner).cast(),
            std::mem::size_of::<DWM_WINDOW_CORNER_PREFERENCE>() as u32,
        )
    };
    let margins = MARGINS {
        cxLeftWidth: -1,
        cxRightWidth: -1,
        cyTopHeight: -1,
        cyBottomHeight: -1,
    };
    let _ = unsafe { DwmExtendFrameIntoClientArea(hwnd, &margins) };
}

fn adjust_maximized_client_rect(hwnd: HWND, rect: &mut RECT) {
    if !unsafe { IsZoomed(hwnd) }.as_bool() {
        return;
    }
    let hmon = unsafe { MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) };
    let mut mi = MONITORINFO {
        cbSize: std::mem::size_of::<MONITORINFO>() as u32,
        ..Default::default()
    };
    if unsafe { GetMonitorInfoW(hmon, &mut mi) }.as_bool() {
        *rect = mi.rcWork;
        let mut abd = APPBARDATA {
            cbSize: std::mem::size_of::<APPBARDATA>() as u32,
            ..Default::default()
        };
        let state = unsafe { SHAppBarMessage(ABM_GETSTATE, &mut abd) };
        if (state & ABS_AUTOHIDE as usize) != 0 {
            for (edge, adj) in [
                (ABE_BOTTOM, (0, 0, 0, -2)),
                (ABE_TOP, (0, 2, 0, 0)),
                (ABE_LEFT, (2, 0, 0, 0)),
                (ABE_RIGHT, (0, 0, -2, 0)),
            ] {
                let mut q = APPBARDATA {
                    cbSize: std::mem::size_of::<APPBARDATA>() as u32,
                    uEdge: edge,
                    rc: mi.rcMonitor,
                    ..Default::default()
                };
                if unsafe { SHAppBarMessage(ABM_GETAUTOHIDEBAREX, &mut q) } != 0 {
                    rect.left += adj.0;
                    rect.top += adj.1;
                    rect.right += adj.2;
                    rect.bottom += adj.3;
                }
            }
        }
    }
}

pub fn run_snip_app(start_hidden: bool, smoke_exit_after_ms: Option<u64>) -> Result<(), String> {
    unsafe {
        let _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    }

    let hinst = unsafe { GetModuleHandleW(None) }
        .map_err(|e| format!("GetModuleHandleW failed: {e}"))?;
    let cursor = unsafe { LoadCursorW(None, IDC_ARROW) }.unwrap_or_default();

    let wc = WNDCLASSEXW {
        cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
        style: CS_HREDRAW | CS_VREDRAW | CS_DBLCLKS,
        lpfnWndProc: Some(main_wnd_proc),
        hInstance: hinst.into(),
        hCursor: cursor,
        lpszClassName: WINDOW_CLASS_NAME,
        ..Default::default()
    };
    unsafe {
        let _ = RegisterClassExW(&wc);
    }

    let graphics = Rc::new(SharedGraphics::new()?);
    let (is_dark, accent) = query_system_theme();
    let theme = ThemeTokens::from_system(is_dark, accent);
    let config = SnipConfig::load();
    let (event_tx, event_rx) = unbounded::<WorkerEvent>();

    let sys_dpi = unsafe { GetDpiForSystem() }.max(96);
    let scale = sys_dpi as f32 / 96.0;
    let init_w = (980.0 * scale).round() as i32;
    let init_h = (640.0 * scale).round() as i32;

    let state = Rc::new(RefCell::new(SnipWindow {
        hwnd: HWND::default(),
        dpi: sys_dpi,
        width_dip: 980.0,
        height_dip: 640.0,
        maximized: false,
        theme,
        graphics,
        rt: None,
        config: config.clone(),
        image: None,
        bitmap: None,
        doc: AnnotationDoc::default(),
        tool: ToolKind::Pen,
        active_color: config.pen_color,
        zoom: 1.0,
        pan_x: 0.0,
        pan_y: 0.0,
        panning: false,
        pan_last: Point2D { x: 0.0, y: 0.0 },
        drawing_active: false,
        draft_points: Vec::new(),
        draft_start: Point2D { x: 0.0, y: 0.0 },
        draft_end: Point2D { x: 0.0, y: 0.0 },
        crop_box: None,
        hover_btn: None,
        buttons: Vec::new(),
        status_text: "Ready".to_string(),
        alive: Arc::new(AtomicBool::new(true)),
        generation: Arc::new(AtomicU64::new(0)),
        event_tx: event_tx.clone(),
        event_rx,
        tray: None,
        _ipc: None,
        force_exit: false,
    }));

    let raw_ptr = Rc::into_raw(Rc::clone(&state));
    let hwnd = unsafe {
        CreateWindowExW(
            WS_EX_APPWINDOW,
            WINDOW_CLASS_NAME,
            w!("Rust Snip"),
            WS_OVERLAPPEDWINDOW,
            120,
            90,
            init_w,
            init_h,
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
        format!("CreateWindowExW failed: {e}")
    })?;

    {
        let mut s = state.borrow_mut();
        s.hwnd = hwnd;
        s.dpi = unsafe { GetDpiForWindow(hwnd) }.max(96);
        s.layout_buttons();
        if smoke_exit_after_ms.is_none() {
            s.tray = Some(TrayHost::new(hwnd, s.config.hotkey_enabled));
            let ipc_tx = event_tx.clone();
            let hwnd_raw = hwnd.0 as isize;
            s._ipc = Some(start_ipc_server(Box::new(move |cmd| {
                let _ = ipc_tx.send(WorkerEvent::IpcCommand(cmd));
                unsafe {
                    let _ = PostMessageW(
                        Some(HWND(hwnd_raw as *mut _)),
                        WM_APP_WAKEUP,
                        WPARAM(0),
                        LPARAM(0),
                    );
                }
            })));
        }
    }

    apply_dwm_frame(hwnd, is_dark);
    unsafe {
        let _ = SetWindowPos(
            hwnd,
            None,
            0,
            0,
            0,
            0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED | SWP_NOACTIVATE,
        );
        if !start_hidden {
            let _ = ShowWindow(hwnd, SW_SHOW);
        }
    }

    if let Some(ms) = smoke_exit_after_ms {
        let hwnd_raw = hwnd.0 as isize;
        thread::spawn(move || {
            thread::sleep(Duration::from_millis(ms));
            unsafe {
                let _ = PostMessageW(Some(HWND(hwnd_raw as *mut _)), WM_CLOSE, WPARAM(0), LPARAM(0));
            }
        });
    }

    let mut msg = MSG::default();
    while unsafe { GetMessageW(&mut msg, None, 0, 0) }.as_bool() {
        unsafe {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
    Ok(())
}

fn signed_x(lp: LPARAM) -> i32 {
    (lp.0 as i16) as i32
}

fn signed_y(lp: LPARAM) -> i32 {
    ((lp.0 >> 16) as i16) as i32
}

fn is_ctrl_down() -> bool {
    unsafe { GetKeyState(VK_CONTROL.0 as i32) < 0 }
}

unsafe extern "system" fn main_wnd_proc(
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

    let ptr = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *const RefCell<SnipWindow>;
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
        WM_NCPAINT => LRESULT(0),
        WM_NCACTIVATE => LRESULT(1),
        0x00AE | 0x00AF => LRESULT(0),
        WM_NCCALCSIZE => {
            if wparam.0 != 0 {
                let params = &mut *(lparam.0 as *mut NCCALCSIZE_PARAMS);
                adjust_maximized_client_rect(hwnd, &mut params.rgrc[0]);
                return LRESULT(0);
            }
            DefWindowProcW(hwnd, msg, wparam, lparam)
        }
        WM_GETMINMAXINFO => {
            let mmi = &mut *(lparam.0 as *mut MINMAXINFO);
            let dpi = GetDpiForWindow(hwnd).max(96) as f32;
            mmi.ptMinTrackSize.x = (640.0 * dpi / 96.0).round() as i32;
            mmi.ptMinTrackSize.y = (420.0 * dpi / 96.0).round() as i32;
            LRESULT(0)
        }
        WM_NCHITTEST => {
            let mut pt = POINT {
                x: signed_x(lparam),
                y: signed_y(lparam),
            };
            let _ = ScreenToClient(hwnd, &mut pt);
            let mut rc = RECT::default();
            let _ = GetClientRect(hwnd, &mut rc);
            let dpi = GetDpiForWindow(hwnd).max(96) as f32;
            let scale = dpi / 96.0;
            let x_dip = pt.x as f32 / scale;
            let y_dip = pt.y as f32 / scale;
            let w_dip = (rc.right - rc.left) as f32 / scale;
            let h_dip = (rc.bottom - rc.top) as f32 / scale;
            let maximized = IsZoomed(hwnd).as_bool();

            if !maximized {
                let left = x_dip < RESIZE_BORDER_DIP;
                let right = x_dip >= w_dip - RESIZE_BORDER_DIP;
                let top = y_dip < RESIZE_BORDER_DIP;
                let bottom = y_dip >= h_dip - RESIZE_BORDER_DIP;
                if top && left {
                    return LRESULT(HTTOPLEFT as isize);
                }
                if top && right {
                    return LRESULT(HTTOPRIGHT as isize);
                }
                if bottom && left {
                    return LRESULT(HTBOTTOMLEFT as isize);
                }
                if bottom && right {
                    return LRESULT(HTBOTTOMRIGHT as isize);
                }
                if left {
                    return LRESULT(HTLEFT as isize);
                }
                if right {
                    return LRESULT(HTRIGHT as isize);
                }
                if top {
                    return LRESULT(HTTOP as isize);
                }
                if bottom {
                    return LRESULT(HTBOTTOM as isize);
                }
            }

            if y_dip < TITLEBAR_H {
                let close_l = w_dip - CAPTION_BTN_W;
                let max_l = close_l - CAPTION_BTN_W;
                let min_l = max_l - CAPTION_BTN_W;
                let ht = if x_dip >= close_l {
                    HTCLOSE
                } else if x_dip >= max_l {
                    HTMAXBUTTON
                } else if x_dip >= min_l {
                    HTMINBUTTON
                } else {
                    HTCAPTION
                };
                return LRESULT(ht as isize);
            }
            LRESULT(HTCLIENT as isize)
        }
        WM_NCLBUTTONDOWN => {
            let ht = wparam.0 as u32;
            if ht == HTMINBUTTON || ht == HTMAXBUTTON || ht == HTCLOSE {
                return LRESULT(0);
            }
            DefWindowProcW(hwnd, msg, wparam, lparam)
        }
        WM_NCLBUTTONUP => {
            let ht = wparam.0 as u32;
            if ht == HTMINBUTTON {
                let _ = ShowWindow(hwnd, SW_MINIMIZE);
                return LRESULT(0);
            } else if ht == HTMAXBUTTON {
                let cmd = if IsZoomed(hwnd).as_bool() {
                    SW_RESTORE
                } else {
                    SW_MAXIMIZE
                };
                let _ = ShowWindow(hwnd, cmd);
                return LRESULT(0);
            } else if ht == HTCLOSE {
                let _ = PostMessageW(Some(hwnd), WM_CLOSE, WPARAM(0), LPARAM(0));
                return LRESULT(0);
            }
            DefWindowProcW(hwnd, msg, wparam, lparam)
        }
        WM_SIZE => {
            let mut rc = RECT::default();
            let _ = GetClientRect(hwnd, &mut rc);
            let px_w = (rc.right - rc.left).max(1) as u32;
            let px_h = (rc.bottom - rc.top).max(1) as u32;
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                s.dpi = GetDpiForWindow(hwnd).max(96);
                let scale = s.dpi as f32 / 96.0;
                s.width_dip = px_w as f32 / scale;
                s.height_dip = px_h as f32 / scale;
                s.maximized = IsZoomed(hwnd).as_bool();
                if let Some(rt) = &s.rt {
                    rt.resize(px_w, px_h, s.dpi);
                }
                s.layout_buttons();
            }
            let _ = InvalidateRect(Some(hwnd), None, false);
            LRESULT(0)
        }
        WM_DPICHANGED => {
            let new_dpi = (wparam.0 & 0xFFFF) as u32;
            let suggested = &*(lparam.0 as *const RECT);
            let _ = SetWindowPos(
                hwnd,
                None,
                suggested.left,
                suggested.top,
                suggested.right - suggested.left,
                suggested.bottom - suggested.top,
                SWP_NOZORDER | SWP_NOACTIVATE,
            );
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                s.dpi = new_dpi.max(96);
            }
            LRESULT(0)
        }
        WM_SETTINGCHANGE => {
            let (is_dark, accent) = query_system_theme();
            apply_dwm_frame(hwnd, is_dark);
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                s.theme = ThemeTokens::from_system(is_dark, accent);
            }
            let _ = InvalidateRect(Some(hwnd), None, false);
            LRESULT(0)
        }
        WM_PAINT => {
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                s.paint();
            }
            LRESULT(0)
        }
        WM_APP_WAKEUP => {
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                s.process_worker_events();
            }
            LRESULT(0)
        }
        WM_HOTKEY => {
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                s.trigger_capture_flow(Some(0));
            }
            LRESULT(0)
        }
        WM_APP_TRAY_ICON => {
            let event = lparam.0 as u32;
            if event == windows::Win32::UI::WindowsAndMessaging::WM_RBUTTONUP {
                if let Ok(s) = state_rc.try_borrow() {
                    if let Some(tray) = &s.tray {
                        tray.show_context_menu();
                    }
                }
            } else if event == WM_LBUTTONDBLCLK {
                let _ = ShowWindow(hwnd, SW_SHOW);
                let _ = SetForegroundWindow(hwnd);
            }
            LRESULT(0)
        }
        WM_COMMAND => {
            let cmd = wparam.0 & 0xFFFF;
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                match cmd {
                    TRAY_CMD_NEW_SNIP => s.trigger_capture_flow(Some(0)),
                    TRAY_CMD_DELAY_3S => s.trigger_capture_flow(Some(3)),
                    TRAY_CMD_DELAY_5S => s.trigger_capture_flow(Some(5)),
                    TRAY_CMD_SHOW_EDITOR => {
                        let _ = ShowWindow(hwnd, SW_SHOW);
                        let _ = SetForegroundWindow(hwnd);
                    }
                    TRAY_CMD_EXIT => {
                        s.force_exit = true;
                        let _ = PostMessageW(Some(hwnd), WM_CLOSE, WPARAM(0), LPARAM(0));
                    }
                    _ => {}
                }
            }
            LRESULT(0)
        }
        WM_MOUSEMOVE => {
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                let scale = s.dpi as f32 / 96.0;
                let x = signed_x(lparam) as f32 / scale;
                let y = signed_y(lparam) as f32 / scale;

                let new_hover = s
                    .buttons
                    .iter()
                    .find(|b| {
                        x >= b.rect.left
                            && x <= b.rect.right
                            && y >= b.rect.top
                            && y <= b.rect.bottom
                    })
                    .map(|b| b.id);
                if new_hover != s.hover_btn {
                    s.hover_btn = new_hover;
                    let _ = InvalidateRect(Some(hwnd), None, false);
                }

                if s.panning {
                    s.pan_x += x - s.pan_last.x;
                    s.pan_y += y - s.pan_last.y;
                    s.pan_last = Point2D { x, y };
                    let _ = InvalidateRect(Some(hwnd), None, false);
                } else if s.drawing_active {
                    if let Some(pt) = s.dip_to_image(x, y) {
                        match s.tool {
                            ToolKind::Pen | ToolKind::Highlighter => {
                                s.draft_points.push(pt);
                            }
                            ToolKind::Crop => {
                                s.draft_end = pt;
                                s.crop_box = Some((
                                    s.draft_start.x,
                                    s.draft_start.y,
                                    pt.x,
                                    pt.y,
                                ));
                            }
                            _ => {
                                s.draft_end = pt;
                            }
                        }
                        let _ = InvalidateRect(Some(hwnd), None, false);
                    }
                }
            }
            LRESULT(0)
        }
        WM_LBUTTONDOWN => {
            let mut handled_btn = None;
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                let scale = s.dpi as f32 / 96.0;
                let x = signed_x(lparam) as f32 / scale;
                let y = signed_y(lparam) as f32 / scale;

                if let Some(btn) = s.buttons.iter().find(|b| {
                    x >= b.rect.left && x <= b.rect.right && y >= b.rect.top && y <= b.rect.bottom
                }) {
                    handled_btn = Some(btn.id);
                } else {
                    let cr = s.canvas_rect();
                    if y >= cr.top && y <= cr.bottom && s.image.is_some() {
                        if s.tool == ToolKind::Select {
                            s.panning = true;
                            s.pan_last = Point2D { x, y };
                            let _ = SetCapture(hwnd);
                        } else if let Some(pt) = s.dip_to_image(x, y) {
                            s.drawing_active = true;
                            s.draft_start = pt;
                            s.draft_end = pt;
                            s.draft_points.clear();
                            s.draft_points.push(pt);
                            let _ = SetCapture(hwnd);
                        }
                    }
                }
            }
            if let Some(id) = handled_btn {
                if let Ok(mut s) = state_rc.try_borrow_mut() {
                    s.handle_button_click(id);
                }
            }
            LRESULT(0)
        }
        WM_LBUTTONUP => {
            let _ = ReleaseCapture();
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                s.panning = false;
                if s.drawing_active {
                    s.drawing_active = false;
                    match s.tool {
                        ToolKind::Pen => {
                            let pts = std::mem::take(&mut s.draft_points);
                            let color = s.active_color;
                            let width = s.config.pen_width;
                            s.doc.push(Annotation::Pen {
                                points: pts,
                                color,
                                width,
                            });
                        }
                        ToolKind::Highlighter => {
                            let pts = std::mem::take(&mut s.draft_points);
                            let color = s.config.highlighter_color;
                            s.doc.push(Annotation::Highlighter {
                                points: pts,
                                color,
                                width: 14.0,
                            });
                        }
                        ToolKind::Arrow => {
                            let (a, b) = (s.draft_start, s.draft_end);
                            let color = s.active_color;
                            let width = s.config.pen_width;
                            s.doc.push(Annotation::Arrow {
                                start: a,
                                end: b,
                                color,
                                width,
                            });
                        }
                        ToolKind::Rect => {
                            let (a, b) = (s.draft_start, s.draft_end);
                            let color = s.active_color;
                            let width = s.config.pen_width;
                            s.doc.push(Annotation::Rect {
                                x0: a.x,
                                y0: a.y,
                                x1: b.x,
                                y1: b.y,
                                color,
                                width,
                            });
                        }
                        ToolKind::Blur => {
                            let (a, b) = (s.draft_start, s.draft_end);
                            s.doc.push(Annotation::Blur {
                                x0: a.x,
                                y0: a.y,
                                x1: b.x,
                                y1: b.y,
                            });
                        }
                        ToolKind::Crop => {
                            s.apply_crop_if_ready();
                        }
                        ToolKind::Select => {}
                    }
                    let _ = InvalidateRect(Some(hwnd), None, false);
                }
            }
            LRESULT(0)
        }
        WM_CAPTURECHANGED => {
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                s.panning = false;
                s.drawing_active = false;
            }
            LRESULT(0)
        }
        WM_MOUSEWHEEL => {
            let delta = ((wparam.0 >> 16) as i16) as f32 / 120.0;
            if is_ctrl_down() {
                if let Ok(mut s) = state_rc.try_borrow_mut() {
                    let factor = if delta > 0.0 { 1.15 } else { 1.0 / 1.15 };
                    s.zoom = (s.zoom * factor).clamp(0.1, 8.0);
                    let _ = InvalidateRect(Some(hwnd), None, false);
                }
            }
            LRESULT(0)
        }
        WM_KEYDOWN => {
            let vk = wparam.0 as u16;
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                if is_ctrl_down() {
                    match vk as u8 {
                        b'C' => s.copy_to_clipboard(),
                        b'S' => s.save_as(),
                        b'Z' => {
                            s.doc.undo();
                        }
                        b'Y' => {
                            s.doc.redo();
                        }
                        b'N' => s.trigger_capture_flow(None),
                        _ => {}
                    }
                } else if vk == VK_RETURN.0 && s.tool == ToolKind::Crop {
                    s.apply_crop_if_ready();
                } else if vk == VK_ESCAPE.0 && s.crop_box.is_some() {
                    s.crop_box = None;
                }
                let _ = InvalidateRect(Some(hwnd), None, false);
            }
            LRESULT(0)
        }
        WM_CLOSE => {
            let should_destroy = if let Ok(s) = state_rc.try_borrow() {
                if !s.force_exit && s.tray.is_some() && s.config.minimize_to_tray {
                    let _ = ShowWindow(hwnd, SW_HIDE);
                    false
                } else {
                    true
                }
            } else {
                true
            };
            if should_destroy {
                let _ = windows::Win32::UI::WindowsAndMessaging::DestroyWindow(hwnd);
            }
            LRESULT(0)
        }
        WM_DESTROY => {
            if let Ok(mut s) = state_rc.try_borrow_mut() {
                s.alive.store(false, Ordering::Release);
                s.generation.fetch_add(1, Ordering::AcqRel);
                s.tray = None;
                s._ipc = None;
            }
            PostQuitMessage(0);
            LRESULT(0)
        }
        _ => DefWindowProcW(hwnd, msg, wparam, lparam),
    };
    result
}
