use std::path::PathBuf;

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum CaptureMode {
    Rect,
    Window,
    Fullscreen,
}

impl CaptureMode {
    pub fn label(self) -> &'static str {
        match self {
            Self::Rect => "Rectangle",
            Self::Window => "Window",
            Self::Fullscreen => "Fullscreen",
        }
    }

    pub fn next(self) -> Self {
        match self {
            Self::Rect => Self::Window,
            Self::Window => Self::Fullscreen,
            Self::Fullscreen => Self::Rect,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SnipConfig {
    pub mode: CaptureMode,
    pub delay_secs: u32,
    pub minimize_to_tray: bool,
    pub hotkey_enabled: bool,
    pub pen_color: u32,
    pub pen_width: f32,
    pub highlighter_color: u32,
}

impl Default for SnipConfig {
    fn default() -> Self {
        Self {
            mode: CaptureMode::Rect,
            delay_secs: 0,
            minimize_to_tray: true,
            hotkey_enabled: true,
            pen_color: 0xFFE8_1123,
            pen_width: 3.0,
            highlighter_color: 0xFFFF_EA00,
        }
    }
}

impl SnipConfig {
    pub fn config_path() -> Option<PathBuf> {
        std::env::var_os("LOCALAPPDATA")
            .map(PathBuf::from)
            .map(|p| p.join("RustSnip").join("config.json"))
    }

    pub fn load() -> Self {
        let Some(path) = Self::config_path() else {
            return Self::default();
        };
        std::fs::read_to_string(path)
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default()
    }

    pub fn save(&self) -> Result<(), String> {
        let Some(path) = Self::config_path() else {
            return Ok(());
        };
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)
                .map_err(|e| format!("Failed to create config dir: {e}"))?;
        }
        let json = serde_json::to_string_pretty(self)
            .map_err(|e| format!("Failed to serialize config: {e}"))?;
        std::fs::write(path, json).map_err(|e| format!("Failed to write config: {e}"))
    }
}
