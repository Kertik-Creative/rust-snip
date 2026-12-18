# Rust Snip

A lightweight, native screenshot & annotation utility for **Windows 11** (Rust + Win32, Direct2D/DirectWrite, DXGI Desktop Duplication, WIC, and Windows OCR) and **macOS 14+** (native Swift/AppKit, ScreenCaptureKit, and Vision OCR under `macos/`).

## Download

Pre-built Windows binaries and the standalone installer (`rust-snip-setup.exe`) are available on the [GitHub Releases](https://github.com/Kertik-Creative/rust-snip/releases) page.

## Features

- **Capture Modes**: Rectangle, Window (via DWM/Win32 window enumeration), and Fullscreen capture across multi-monitor virtual desktops.
- **Fast Screen Capture**: DXGI Desktop Duplication (`IDXGIOutputDuplication`) with automatic GDI `BitBlt` fallback.
- **Non-Destructive Annotation Editor**:
  - Tools: Pan (`Select`), Pen, Highlighter, Arrow, Rectangle, Blur/Pixelate, and Crop.
  - Undo / Redo history stack and non-destructive crop coordinate translation.
  - Direct2D / DirectWrite hardware-accelerated editor UI.
- **OCR & Export**:
  - Built-in text recognition using `Windows.Media.Ocr` (`OcrEngine`).
  - Copy annotated image to the Windows clipboard (`CF_DIB` / PNG).
  - Save as PNG or JPEG via Windows Imaging Component (WIC).
- **Tray & Global Hotkey**:
  - System tray icon with context menu (New Snip, 3s/5s delay, Show Editor, Exit).
  - Global `Ctrl+Shift+S` hotkey (`RegisterHotKey`).
  - Single-instance named-pipe IPC (`--snip`, `--tray`).
  - Persistent user configuration at `%LOCALAPPDATA%\RustSnip\config.json`.

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `Ctrl+Shift+S` | Global hotkey to start a new snip |
| `Ctrl+N` | Start a new snip (editor) |
| `Ctrl+C` | Copy annotated image to clipboard |
| `Ctrl+S` | Save image (PNG / JPEG) |
| `Ctrl+Z` | Undo last annotation |
| `Ctrl+Y` | Redo annotation |
| `Ctrl+Wheel` | Zoom canvas in / out |

## Architecture

```text
src/
├── lib.rs                    # Library root exposing capture, core, platform, ui
├── main.rs                   # App entrypoint, CLI flags (--tray, --snip, --smoke-exit-ms), IPC client
├── bin/
│   └── rust_snip_setup.rs    # Self-contained per-user Windows installer/uninstaller (feature: installer)
├── capture/
│   ├── dxgi.rs               # DXGI Desktop Duplication + GDI BitBlt fallback
│   └── windows_enum.rs       # Visible top-level window enumeration for Window capture mode
├── core/
│   ├── annotation.rs         # Annotation types, ToolKind, and AnnotationDoc undo/redo stack
│   ├── config.rs             # SnipConfig persistence (%LOCALAPPDATA%\RustSnip\config.json)
│   └── image.rs              # BgraImage buffer, cropping, pixelation/blur, and flattening
├── platform/
│   ├── clipboard.rs          # Windows clipboard image & text helpers
│   ├── ipc.rs                # Single-instance named-pipe IPC server/client
│   ├── ocr.rs                # WinRT Windows.Media.Ocr integration
│   ├── tray.rs               # Shell_NotifyIconW tray host & Ctrl+Shift+S global hotkey
│   └── wic.rs                # WIC PNG/JPEG encoding
└── ui/
    ├── overlay.rs            # Fullscreen virtual-desktop snipping overlay
    ├── renderer.rs           # Direct2D/DirectWrite rendering helpers
    ├── theme.rs              # UI theme colors & metrics
    └── window.rs             # Main editor window, toolbar, message loop, and app state
```

## Build & Test Commands

```powershell
# Lint (default target and installer feature)
cargo clippy --all-targets -- -D warnings
cargo clippy --all-targets --features installer -- -D warnings

# Run release unit tests
cargo test --release

# Build release application binary first, then the self-contained installer
cargo build --release
cargo build --release --features installer
```

> **Note:** `rust-snip-setup.exe` embeds `target\release\rust-snip.exe` via `include_bytes!`, so always run `cargo build --release` before `cargo build --release --features installer`.

### Live Smoke Test

```powershell
.\target\release\rust-snip.exe --smoke-exit-ms 1200
```

## Installer Usage (`rust-snip-setup.exe`)

`rust-snip-setup.exe` installs Rust Snip per-user (no UAC elevation required) to `%LOCALAPPDATA%\Programs\Rust Snip\`, creates Start Menu and Desktop shortcuts, and registers the app under `HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\RustSnip`.

Supported flags:

- `--silent` (or `/s`, `-s`): Run without interactive prompts.
- `--no-desktop`: Skip creating the Desktop shortcut.
- `--launch`: Launch `rust-snip.exe` immediately after installation.
- `--uninstall` (or `/uninstall`): Uninstall Rust Snip, shortcuts, and registry entries (combine with `--silent` for quiet uninstall).

Examples:

```powershell
# Silent install without Desktop shortcut
.\target\release\rust-snip-setup.exe --silent --no-desktop

# Silent uninstall
"$env:LOCALAPPDATA\Programs\Rust Snip\uninstall.exe" --uninstall --silent
```

## macOS Version (`macos/`)

A native Swift/AppKit port (**Mac Snip**) targeting macOS 14+ lives under `macos/`:

- **Capture & Menu Bar:** `ScreenCaptureKit` (`SCScreenshotManager`) display capture + `CGWindowListCopyWindowInfo` window enumeration, multi-monitor overlay (`Rect`, `Window`, `Fullscreen`), `0s`/`3s`/`5s`/`10s` delay timer, `NSStatusBar` menu bar item, global `Ctrl+Shift+S` hotkey, and `--tray`/`--snip` IPC.
- **Annotation Editor & Vision OCR:** Non-destructive `Pan`, `Pen`, `Mark`, `Arrow`, `Box`, `Blur` (12×12 sequential Z-order pixelation), and `Crop` (`Enter` to apply, `Esc` to cancel) with undo/redo, Apple Vision OCR (`VNRecognizeTextRequest`), PNG+TIFF clipboard copy, and PNG/JPEG export.
- **Built-in Bug Reporter (`⌘⌥B` / Help → Report a Bug…):** Thread-safe diagnostic ring buffer, crash capture (`~/Library/Logs/MacSnip/last-crash.txt`), automatic home-path redaction, Markdown export, and GitHub issue pre-fill.
- **Download:** Grab `Mac.Snip.Installer.pkg` or `mac-snip-setup` from [Releases](https://github.com/Kertik-Creative/rust-snip/releases) (unsigned ad-hoc builds; grant **Screen Recording** permission on first capture, and if Gatekeeper warns on download, use **System Settings → Privacy & Security → Open Anyway** or `xattr -dr com.apple.quarantine <file>`).

### Building & Testing on macOS

```zsh
cd macos
swift run MacSnipSelfTest
./package_app.sh
./installer/build_installer.sh
```
