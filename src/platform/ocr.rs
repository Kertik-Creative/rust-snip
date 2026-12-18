use windows::Graphics::Imaging::{BitmapAlphaMode, BitmapPixelFormat, SoftwareBitmap};
use windows::Media::Ocr::OcrEngine;
use windows::Storage::Streams::DataWriter;

use crate::core::image::BgraImage;
use crate::platform::MtaWinRtGuard;

/// Runs Windows.Media.Ocr on `image` (safe to call from a background worker thread).
pub fn recognize_image_text(image: &BgraImage) -> Result<String, String> {
    let _winrt = MtaWinRtGuard::init()?;

    if image.width == 0 || image.height == 0 {
        return Err("Cannot run OCR on an empty image.".to_string());
    }

    let engine = OcrEngine::TryCreateFromUserProfileLanguages()
        .map_err(|e| format!("Windows OCR engine unavailable: {e}"))?;

    let writer = DataWriter::new().map_err(|e| format!("DataWriter::new failed: {e}"))?;
    writer
        .WriteBytes(&image.pixels)
        .map_err(|e| format!("DataWriter::WriteBytes failed: {e}"))?;
    let buffer = writer
        .DetachBuffer()
        .map_err(|e| format!("DataWriter::DetachBuffer failed: {e}"))?;

    let bitmap = SoftwareBitmap::CreateCopyWithAlphaFromBuffer(
        &buffer,
        BitmapPixelFormat::Bgra8,
        image.width as i32,
        image.height as i32,
        BitmapAlphaMode::Premultiplied,
    )
    .map_err(|e| format!("SoftwareBitmap::CreateCopyWithAlphaFromBuffer failed: {e}"))?;

    let async_op = engine
        .RecognizeAsync(&bitmap)
        .map_err(|e| format!("OcrEngine::RecognizeAsync failed: {e}"))?;
    let result = async_op
        .join()
        .map_err(|e| format!("OcrEngine::RecognizeAsync wait failed: {e}"))?;
    let text = result
        .Text()
        .map_err(|e| format!("OcrResult::Text failed: {e}"))?;

    Ok(text.to_string())
}
