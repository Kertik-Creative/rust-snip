use crate::core::annotation::{Annotation, AnnotationDoc, Point2D};

/// Raw BGRA8 pixel buffer (4 bytes per pixel: B, G, R, A).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BgraImage {
    pub width: u32,
    pub height: u32,
    pub pixels: Vec<u8>,
}

impl BgraImage {
    pub fn new(width: u32, height: u32, pixels: Vec<u8>) -> Result<Self, String> {
        let expected = (width as usize)
            .checked_mul(height as usize)
            .and_then(|n| n.checked_mul(4))
            .ok_or_else(|| "Image dimensions overflow".to_string())?;
        if pixels.len() != expected {
            return Err(format!(
                "Pixel buffer length {} does not match {}x{}x4 ({})",
                pixels.len(),
                width,
                height,
                expected
            ));
        }
        Ok(Self {
            width,
            height,
            pixels,
        })
    }

    pub fn solid(width: u32, height: u32, bgra: [u8; 4]) -> Self {
        let count = (width as usize) * (height as usize);
        let mut pixels = Vec::with_capacity(count * 4);
        for _ in 0..count {
            pixels.extend_from_slice(&bgra);
        }
        Self {
            width,
            height,
            pixels,
        }
    }

    pub fn stride(&self) -> u32 {
        self.width * 4
    }

    /// Crops the image to `[x, y, w, h]` clamped to image bounds.
    pub fn crop(&self, x: u32, y: u32, w: u32, h: u32) -> Result<Self, String> {
        if self.width == 0 || self.height == 0 {
            return Err("Cannot crop empty image".to_string());
        }
        let x0 = x.min(self.width.saturating_sub(1));
        let y0 = y.min(self.height.saturating_sub(1));
        let cw = w.max(1).min(self.width - x0);
        let ch = h.max(1).min(self.height - y0);
        let mut out = vec![0u8; (cw as usize) * (ch as usize) * 4];
        let src_stride = self.width as usize * 4;
        let dst_stride = cw as usize * 4;
        for row in 0..ch as usize {
            let src_off = (y0 as usize + row) * src_stride + x0 as usize * 4;
            let dst_off = row * dst_stride;
            out[dst_off..dst_off + dst_stride]
                .copy_from_slice(&self.pixels[src_off..src_off + dst_stride]);
        }
        Ok(Self {
            width: cw,
            height: ch,
            pixels: out,
        })
    }

    /// Applies a block-averaging pixelate/blur effect over `[x0, y0, x1, y1]`.
    pub fn apply_pixelate(&mut self, x0: i32, y0: i32, x1: i32, y1: i32, block_size: u32) {
        let block = block_size.max(2) as i32;
        let min_x = x0.min(x1).max(0);
        let max_x = x0.max(x1).min(self.width as i32);
        let min_y = y0.min(y1).max(0);
        let max_y = y0.max(y1).min(self.height as i32);
        if min_x >= max_x || min_y >= max_y {
            return;
        }
        let stride = self.width as usize * 4;
        let mut by = min_y;
        while by < max_y {
            let by_end = (by + block).min(max_y);
            let mut bx = min_x;
            while bx < max_x {
                let bx_end = (bx + block).min(max_x);
                let mut sum_b = 0u64;
                let mut sum_g = 0u64;
                let mut sum_r = 0u64;
                let mut sum_a = 0u64;
                let mut count = 0u64;
                for y in by..by_end {
                    for x in bx..bx_end {
                        let idx = (y as usize) * stride + (x as usize) * 4;
                        sum_b += self.pixels[idx] as u64;
                        sum_g += self.pixels[idx + 1] as u64;
                        sum_r += self.pixels[idx + 2] as u64;
                        sum_a += self.pixels[idx + 3] as u64;
                        count += 1;
                    }
                }
                if let Some(nz) = std::num::NonZeroU64::new(count) {
                    let avg = [
                        (sum_b / nz) as u8,
                        (sum_g / nz) as u8,
                        (sum_r / nz) as u8,
                        (sum_a / nz) as u8,
                    ];
                    for y in by..by_end {
                        for x in bx..bx_end {
                            let idx = (y as usize) * stride + (x as usize) * 4;
                            self.pixels[idx..idx + 4].copy_from_slice(&avg);
                        }
                    }
                }
                bx += block;
            }
            by += block;
        }
    }

    /// Blends an `0xAARRGGBB` color onto `(x, y)` with alpha compositing.
    #[inline]
    pub fn blend_pixel(&mut self, x: i32, y: i32, argb: u32, extra_alpha: f32) {
        if x < 0 || y < 0 || x >= self.width as i32 || y >= self.height as i32 {
            return;
        }
        let idx = (y as usize) * (self.width as usize) * 4 + (x as usize) * 4;
        let a = (((argb >> 24) & 0xFF) as f32 / 255.0) * extra_alpha.clamp(0.0, 1.0);
        let r = ((argb >> 16) & 0xFF) as f32;
        let g = ((argb >> 8) & 0xFF) as f32;
        let b = (argb & 0xFF) as f32;
        let inv = 1.0 - a;
        self.pixels[idx] = (b * a + self.pixels[idx] as f32 * inv).round().clamp(0.0, 255.0) as u8;
        self.pixels[idx + 1] = (g * a + self.pixels[idx + 1] as f32 * inv).round().clamp(0.0, 255.0) as u8;
        self.pixels[idx + 2] = (r * a + self.pixels[idx + 2] as f32 * inv).round().clamp(0.0, 255.0) as u8;
        self.pixels[idx + 3] = 255;
    }

    fn draw_disc(&mut self, cx: f32, cy: f32, radius: f32, argb: u32, alpha: f32) {
        let r = radius.max(0.5);
        let min_x = (cx - r - 1.0).floor() as i32;
        let max_x = (cx + r + 1.0).ceil() as i32;
        let min_y = (cy - r - 1.0).floor() as i32;
        let max_y = (cy + r + 1.0).ceil() as i32;
        let r2 = r * r;
        for y in min_y..=max_y {
            for x in min_x..=max_x {
                let dx = x as f32 - cx;
                let dy = y as f32 - cy;
                if dx * dx + dy * dy <= r2 {
                    self.blend_pixel(x, y, argb, alpha);
                }
            }
        }
    }

    fn draw_segment(&mut self, p0: Point2D, p1: Point2D, width: f32, argb: u32, alpha: f32) {
        let dx = p1.x - p0.x;
        let dy = p1.y - p0.y;
        let dist = (dx * dx + dy * dy).sqrt();
        let steps = (dist * 2.0).ceil().max(1.0) as usize;
        let radius = (width * 0.5).max(0.5);
        for i in 0..=steps {
            let t = i as f32 / steps as f32;
            self.draw_disc(p0.x + dx * t, p0.y + dy * t, radius, argb, alpha);
        }
    }

    /// Renders all annotations in `doc` onto a cloned BGRA image for clipboard/save/OCR export.
    pub fn flatten_with_annotations(&self, doc: &AnnotationDoc) -> Self {
        let mut out = self.clone();
        for ann in &doc.items {
            match ann {
                Annotation::Blur { x0, y0, x1, y1 } => {
                    out.apply_pixelate(*x0 as i32, *y0 as i32, *x1 as i32, *y1 as i32, 12);
                }
                Annotation::Pen {
                    points,
                    color,
                    width,
                } => {
                    for win in points.windows(2) {
                        out.draw_segment(win[0], win[1], *width, *color, 1.0);
                    }
                    if let Some(&only) = points.first() {
                        if points.len() == 1 {
                            out.draw_disc(only.x, only.y, *width * 0.5, *color, 1.0);
                        }
                    }
                }
                Annotation::Highlighter {
                    points,
                    color,
                    width,
                } => {
                    for win in points.windows(2) {
                        out.draw_segment(win[0], win[1], *width, *color, 0.35);
                    }
                }
                Annotation::Rect {
                    x0,
                    y0,
                    x1,
                    y1,
                    color,
                    width,
                } => {
                    let tl = Point2D { x: *x0, y: *y0 };
                    let tr = Point2D { x: *x1, y: *y0 };
                    let br = Point2D { x: *x1, y: *y1 };
                    let bl = Point2D { x: *x0, y: *y1 };
                    out.draw_segment(tl, tr, *width, *color, 1.0);
                    out.draw_segment(tr, br, *width, *color, 1.0);
                    out.draw_segment(br, bl, *width, *color, 1.0);
                    out.draw_segment(bl, tl, *width, *color, 1.0);
                }
                Annotation::Arrow {
                    start,
                    end,
                    color,
                    width,
                } => {
                    out.draw_segment(*start, *end, *width, *color, 1.0);
                    let (h1, h2) = arrow_head_points(*start, *end, (*width * 3.5).max(12.0));
                    out.draw_segment(*end, h1, *width, *color, 1.0);
                    out.draw_segment(*end, h2, *width, *color, 1.0);
                }
            }
        }
        out
    }
}

pub fn arrow_head_points(start: Point2D, end: Point2D, head_len: f32) -> (Point2D, Point2D) {
    let angle = (end.y - start.y).atan2(end.x - start.x);
    let wing = 0.48_f32;
    let p1 = Point2D {
        x: end.x - head_len * (angle - wing).cos(),
        y: end.y - head_len * (angle - wing).sin(),
    };
    let p2 = Point2D {
        x: end.x - head_len * (angle + wing).cos(),
        y: end.y - head_len * (angle + wing).sin(),
    };
    (p1, p2)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn crop_and_pixelate_respect_bounds() {
        let mut img = BgraImage::solid(20, 20, [10, 20, 30, 255]);
        img.apply_pixelate(-5, -5, 10, 10, 4);
        let cropped = img.crop(5, 5, 10, 10).expect("crop should succeed");
        assert_eq!(cropped.width, 10);
        assert_eq!(cropped.height, 10);
        assert_eq!(&cropped.pixels[0..4], &[10, 20, 30, 255]);
    }

    #[test]
    fn flatten_draws_pen_stroke() {
        let img = BgraImage::solid(32, 32, [0, 0, 0, 255]);
        let mut doc = AnnotationDoc::default();
        doc.push(Annotation::Pen {
            points: vec![Point2D { x: 4.0, y: 4.0 }, Point2D { x: 20.0, y: 4.0 }],
            color: 0xFFFF_0000,
            width: 3.0,
        });
        let flat = img.flatten_with_annotations(&doc);
        let idx = (4 * 32 + 12) * 4;
        assert_eq!(flat.pixels[idx + 2], 255);
    }
}
