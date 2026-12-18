#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Point2D {
    pub x: f32,
    pub y: f32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ToolKind {
    Select,
    Pen,
    Highlighter,
    Arrow,
    Rect,
    Blur,
    Crop,
}

impl ToolKind {
    pub fn label(self) -> &'static str {
        match self {
            Self::Select => "Pan",
            Self::Pen => "Pen",
            Self::Highlighter => "Highlight",
            Self::Arrow => "Arrow",
            Self::Rect => "Rect",
            Self::Blur => "Blur",
            Self::Crop => "Crop",
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum Annotation {
    Pen {
        points: Vec<Point2D>,
        color: u32,
        width: f32,
    },
    Highlighter {
        points: Vec<Point2D>,
        color: u32,
        width: f32,
    },
    Arrow {
        start: Point2D,
        end: Point2D,
        color: u32,
        width: f32,
    },
    Rect {
        x0: f32,
        y0: f32,
        x1: f32,
        y1: f32,
        color: u32,
        width: f32,
    },
    Blur {
        x0: f32,
        y0: f32,
        x1: f32,
        y1: f32,
    },
}

/// Non-destructive annotation document with undo/redo stacks.
#[derive(Debug, Default, Clone)]
pub struct AnnotationDoc {
    pub items: Vec<Annotation>,
    undo_stack: Vec<Vec<Annotation>>,
    redo_stack: Vec<Vec<Annotation>>,
}

impl AnnotationDoc {
    pub fn push(&mut self, ann: Annotation) {
        self.undo_stack.push(self.items.clone());
        self.redo_stack.clear();
        self.items.push(ann);
    }

    pub fn undo(&mut self) -> bool {
        if let Some(prev) = self.undo_stack.pop() {
            self.redo_stack.push(std::mem::replace(&mut self.items, prev));
            true
        } else {
            false
        }
    }

    pub fn redo(&mut self) -> bool {
        if let Some(next) = self.redo_stack.pop() {
            self.undo_stack.push(std::mem::replace(&mut self.items, next));
            true
        } else {
            false
        }
    }

    pub fn can_undo(&self) -> bool {
        !self.undo_stack.is_empty()
    }

    pub fn can_redo(&self) -> bool {
        !self.redo_stack.is_empty()
    }

    pub fn clear(&mut self) {
        if !self.items.is_empty() {
            self.undo_stack.push(std::mem::take(&mut self.items));
            self.redo_stack.clear();
        }
    }

    /// Translates all annotations after a crop to `(dx, dy)`.
    pub fn offset_after_crop(&mut self, dx: f32, dy: f32) {
        for item in &mut self.items {
            match item {
                Annotation::Pen { points, .. } | Annotation::Highlighter { points, .. } => {
                    for p in points {
                        p.x -= dx;
                        p.y -= dy;
                    }
                }
                Annotation::Arrow { start, end, .. } => {
                    start.x -= dx;
                    start.y -= dy;
                    end.x -= dx;
                    end.y -= dy;
                }
                Annotation::Rect { x0, y0, x1, y1, .. } | Annotation::Blur { x0, y0, x1, y1 } => {
                    *x0 -= dx;
                    *y0 -= dy;
                    *x1 -= dx;
                    *y1 -= dy;
                }
            }
        }
        self.undo_stack.clear();
        self.redo_stack.clear();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn undo_redo_roundtrip() {
        let mut doc = AnnotationDoc::default();
        assert!(!doc.can_undo());
        doc.push(Annotation::Blur {
            x0: 0.0,
            y0: 0.0,
            x1: 10.0,
            y1: 10.0,
        });
        assert!(doc.can_undo());
        assert_eq!(doc.items.len(), 1);
        assert!(doc.undo());
        assert!(doc.items.is_empty());
        assert!(doc.can_redo());
        assert!(doc.redo());
        assert_eq!(doc.items.len(), 1);
    }
}
