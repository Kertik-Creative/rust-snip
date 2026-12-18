use windows::core::{w, PCWSTR};
use windows::Win32::Graphics::Direct2D::Common::D2D1_COLOR_F;
use windows::Win32::Graphics::Dwm::DwmGetColorizationColor;
use windows::Win32::System::Registry::{RegCloseKey, RegOpenKeyExW, RegQueryValueExW, HKEY, HKEY_CURRENT_USER, KEY_READ, REG_DWORD};
use windows_core::BOOL;

const DEFAULT_WIN11_ACCENT_ARGB: u32 = 0xFF00_78D4;

#[inline]
pub const fn argb_to_color_f(argb: u32) -> D2D1_COLOR_F {
    D2D1_COLOR_F {
        r: ((argb >> 16) & 0xFF) as f32 / 255.0,
        g: ((argb >> 8) & 0xFF) as f32 / 255.0,
        b: (argb & 0xFF) as f32 / 255.0,
        a: ((argb >> 24) & 0xFF) as f32 / 255.0,
    }
}

#[derive(Debug, Clone, Copy)]
pub struct ThemeTokens {
    pub is_dark: bool,
    pub accent_argb: u32,
    pub surface_base: D2D1_COLOR_F,
    pub canvas_bg: D2D1_COLOR_F,
    pub toolbar_bg: D2D1_COLOR_F,
    pub control_hover: D2D1_COLOR_F,
    pub control_active: D2D1_COLOR_F,
    pub text_primary: D2D1_COLOR_F,
    pub text_secondary: D2D1_COLOR_F,
    pub border_hairline: D2D1_COLOR_F,
    pub accent: D2D1_COLOR_F,
    pub close_hover: D2D1_COLOR_F,
    pub close_pressed: D2D1_COLOR_F,
    pub status_bg: D2D1_COLOR_F,
}

impl ThemeTokens {
    pub fn from_system(is_dark: bool, accent_argb: u32) -> Self {
        let rgb = accent_argb & 0x00FF_FFFF;
        let accent = argb_to_color_f(accent_argb);
        if is_dark {
            Self {
                is_dark: true,
                accent_argb,
                surface_base: argb_to_color_f(0x0000_0000),
                canvas_bg: argb_to_color_f(0xFF18_1818),
                toolbar_bg: argb_to_color_f(0xCC28_2828),
                control_hover: argb_to_color_f(0x18FF_FFFF),
                control_active: argb_to_color_f(0x4800_0000 | rgb),
                text_primary: argb_to_color_f(0xFFFF_FFFF),
                text_secondary: argb_to_color_f(0xFFA8_A8A8),
                border_hairline: argb_to_color_f(0xFF3A_3A3A),
                accent,
                close_hover: argb_to_color_f(0xFFC4_2B1C),
                close_pressed: argb_to_color_f(0xFFB2_2417),
                status_bg: argb_to_color_f(0xDD22_2222),
            }
        } else {
            Self {
                is_dark: false,
                accent_argb,
                surface_base: argb_to_color_f(0x0000_0000),
                canvas_bg: argb_to_color_f(0xFFF3_F3F3),
                toolbar_bg: argb_to_color_f(0xE0F9_F9F9),
                control_hover: argb_to_color_f(0x1000_0000),
                control_active: argb_to_color_f(0x3000_0000 | rgb),
                text_primary: argb_to_color_f(0xFF1A_1A1A),
                text_secondary: argb_to_color_f(0xFF5C_5C5C),
                border_hairline: argb_to_color_f(0xFFE0_E0E0),
                accent,
                close_hover: argb_to_color_f(0xFFC4_2B1C),
                close_pressed: argb_to_color_f(0xFFB2_2417),
                status_bg: argb_to_color_f(0xE6F4_F4F4),
            }
        }
    }
}

fn read_hkcu_dword(subkey: PCWSTR, value_name: PCWSTR) -> Option<u32> {
    let mut hkey = HKEY::default();
    if unsafe { RegOpenKeyExW(HKEY_CURRENT_USER, subkey, Some(0), KEY_READ, &mut hkey) }.is_err() {
        return None;
    }
    let mut data: u32 = 0;
    let mut data_len = std::mem::size_of::<u32>() as u32;
    let mut reg_type = REG_DWORD;
    let ok = unsafe {
        RegQueryValueExW(
            hkey,
            value_name,
            None,
            Some(&mut reg_type),
            Some((&raw mut data).cast::<u8>()),
            Some(&mut data_len),
        )
    }
    .is_ok();
    unsafe {
        let _ = RegCloseKey(hkey);
    }
    if ok && data_len == 4 {
        Some(data)
    } else {
        None
    }
}

pub fn query_system_theme() -> (bool, u32) {
    let is_dark = read_hkcu_dword(
        w!(r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"),
        w!("AppsUseLightTheme"),
    ) == Some(0);

    let mut color: u32 = 0;
    let mut opaque_blend = BOOL(0);
    let accent_argb = if unsafe { DwmGetColorizationColor(&mut color, &mut opaque_blend) }.is_ok() {
        0xFF00_0000 | color
    } else {
        DEFAULT_WIN11_ACCENT_ARGB
    };

    (is_dark, accent_argb)
}
