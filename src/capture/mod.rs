pub mod dxgi;
pub mod windows_enum;

use crate::core::image::BgraImage;

#[derive(Debug, Clone)]
pub struct DesktopCapture {
    pub origin_x: i32,
    pub origin_y: i32,
    pub image: BgraImage,
    pub backend: CaptureBackend,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CaptureBackend {
    DxgiDesktopDuplication,
    GdiFallback,
}

#[derive(Debug, Clone)]
pub struct WindowRectInfo {
    pub hwnd_raw: isize,
    pub title: String,
    pub left: i32,
    pub top: i32,
    pub right: i32,
    pub bottom: i32,
}

impl WindowRectInfo {
    pub fn width(&self) -> i32 {
        (self.right - self.left).max(0)
    }

    pub fn height(&self) -> i32 {
        (self.bottom - self.top).max(0)
    }

    pub fn contains(&self, x: i32, y: i32) -> bool {
        x >= self.left && x < self.right && y >= self.top && y < self.bottom
    }
}
