use super::*;
use std::ops::Range;

// GPUI speaks UTF-16 with the OS. Keep byte offsets internally for slicing.
fn offset(text: &str, units: usize) -> usize {
    let mut n = 0;
    for (i, c) in text.char_indices() {
        n += c.len_utf16();
        if n > units {
            return i;
        }
    }
    text.len()
}
fn utf8(text: &str, r: Range<usize>) -> Range<usize> {
    offset(text, r.start)..offset(text, r.end.max(r.start))
}
#[derive(Default)]
pub struct Search {
    pub text: String,
    pub marked: Option<Range<usize>>,
    pub selection: Range<usize>,
}
impl Search {
    pub fn clear(&mut self) {
        *self = Self::default();
    }
    pub fn is_empty(&self) -> bool {
        self.text.is_empty()
    }
    fn units(&self, i: usize) -> usize {
        self.text[..i].encode_utf16().count()
    }
    fn utf16(&self, r: Range<usize>) -> Range<usize> {
        self.units(r.start)..self.units(r.end)
    }
    pub fn committed(&self) -> String {
        let mut text = self.text.clone();
        if let Some(range) = &self.marked {
            text.replace_range(range.clone(), "");
        }
        text
    }
    pub fn cancel(&mut self) {
        if self.marked.is_some() {
            self.replace(None, "", false, None);
        }
    }
    pub fn replace(
        &mut self,
        range: Option<Range<usize>>,
        s: &str,
        mark: bool,
        selection: Option<Range<usize>>,
    ) {
        let range = range
            .map(|r| utf8(&self.text, r))
            .or(self.marked.take())
            .unwrap_or_else(|| self.selection.clone());
        let start = range.start;
        let room = 256usize
            .saturating_sub(self.text.chars().count() - self.text[range.clone()].chars().count());
        let s: String = s.chars().filter(|c| !c.is_control()).take(room).collect();
        let end = start + s.len();
        self.text.replace_range(range, &s);
        self.marked = (mark && start != end).then_some(start..end);
        self.selection = selection
            .map(|r| utf8(&s, r))
            .map_or(end..end, |r| start + r.start..start + r.end);
    }
    pub fn backspace(&mut self) {
        if self.selection.is_empty() {
            self.selection.start = self.text[..self.selection.start]
                .char_indices()
                .next_back()
                .map_or(0, |(i, _)| i);
        }
        self.replace(None, "", false, None);
    }
}

impl Panel {
    pub fn field(&mut self) -> &mut Search {
        if self.page == Page::Home {
            &mut self.query
        } else {
            &mut self.filter
        }
    }
    pub fn stop_search(&mut self) {
        self.field().cancel();
        self.searching = false;
    }
    pub fn search_text(
        &self,
        placeholder: &'static str,
        font_size: f32,
        cx: &Context<Self>,
    ) -> Div {
        let field = if self.page == Page::Home {
            &self.query
        } else {
            &self.filter
        };
        let entity = cx.entity();
        let focus = self.focus.clone();
        let active = self.searching && self.confirm.is_none() && self.error.is_none();
        let display = if field.is_empty() && !active {
            placeholder.to_owned()
        } else {
            field.text.clone()
        };
        let marked = field.marked.clone();
        let cursor = field.selection.end;
        div().flex_1().min_w_0().h(px(18.)).overflow_hidden().child(
            canvas(
                |_, _, _| (),
                move |bounds, _, window, cx| {
                    let run = TextRun {
                        len: display.len(),
                        font: window.text_style().font(),
                        color: rgb(if !active && display == placeholder {
                            DIM
                        } else {
                            WHITE
                        })
                        .into(),
                        background_color: None,
                        underline: None,
                        strikethrough: None,
                    };
                    let line = window.text_system().shape_line(
                        display.into(),
                        px(font_size),
                        &[run],
                        None,
                    );
                    let shift = (line.x_for_index(cursor) - bounds.size.width + px(2.)).max(px(0.));
                    let origin = point(bounds.left() - shift, bounds.top());
                    let _ = line.paint(origin, bounds.size.height, window, cx);
                    if active {
                        if let Some(range) = marked {
                            let left = origin.x + line.x_for_index(range.start);
                            let right = origin.x + line.x_for_index(range.end);
                            window.paint_quad(fill(
                                Bounds::new(
                                    point(left, bounds.bottom() - px(1.)),
                                    size(right - left, px(1.)),
                                ),
                                rgb(BLUE),
                            ));
                        }
                        let caret = Bounds::new(
                            point(origin.x + line.x_for_index(cursor), origin.y + px(1.)),
                            size(px(1.), bounds.size.height - px(2.)),
                        );
                        window.paint_quad(fill(caret, rgb(BLUE)));
                        window.handle_input(&focus, ElementInputHandler::new(caret, entity), cx);
                    }
                },
            )
            .size_full(),
        )
    }
}
impl EntityInputHandler for Panel {
    fn text_for_range(
        &mut self,
        r: Range<usize>,
        actual: &mut Option<Range<usize>>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<String> {
        let f = self.field();
        let bytes = utf8(&f.text, r);
        *actual = Some(f.utf16(bytes.clone()));
        Some(f.text[bytes].to_owned())
    }
    fn selected_text_range(
        &mut self,
        _: bool,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<UTF16Selection> {
        if !self.searching {
            return None;
        }
        let f = self.field();
        Some(UTF16Selection {
            range: f.utf16(f.selection.clone()),
            reversed: false,
        })
    }
    fn marked_text_range(&self, _: &mut Window, _: &mut Context<Self>) -> Option<Range<usize>> {
        let f = if self.page == Page::Home {
            &self.query
        } else {
            &self.filter
        };
        f.marked.clone().map(|r| f.utf16(r))
    }
    fn unmark_text(&mut self, _: &mut Window, cx: &mut Context<Self>) {
        self.field().marked = None;
        cx.notify();
    }
    fn replace_text_in_range(
        &mut self,
        r: Option<Range<usize>>,
        s: &str,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.searching {
            self.field().replace(r, s, false, None);
            cx.notify();
        }
    }
    fn replace_and_mark_text_in_range(
        &mut self,
        r: Option<Range<usize>>,
        s: &str,
        sel: Option<Range<usize>>,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.searching {
            self.field().replace(r, s, true, sel);
            cx.notify();
        }
    }
    fn bounds_for_range(
        &mut self,
        _: Range<usize>,
        caret: Bounds<Pixels>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<Bounds<Pixels>> {
        Some(caret)
    }
    fn character_index_for_point(
        &mut self,
        _: Point<Pixels>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<usize> {
        let f = self.field();
        Some(f.units(f.selection.end))
    }
}
#[cfg(test)]
mod tests {
    use super::Search;
    #[test]
    fn commit_replaces_pinyin_once() {
        let mut f = Search::default();
        f.replace(None, "🐧", false, None);
        f.replace(None, "zh", true, None);
        f.replace(None, "zhong wen", true, Some(5..5));
        assert_eq!(f.committed(), "🐧");
        assert_eq!(f.utf16(f.selection.clone()), 7..7);
        f.replace(None, "中文", false, None);
        assert_eq!(f.text, "🐧中文");
        f.replace(Some(2..3), "汉", false, None);
        assert_eq!(f.text, "🐧汉文");
        f.backspace();
        assert_eq!(f.text, "🐧文");
    }
    #[test]
    fn cancelled_preedit_preserves_query() {
        let mut f = Search::default();
        f.replace(None, "进程", false, None);
        f.replace(None, "pin", true, None);
        f.cancel();
        assert_eq!(f.text, "进程");
        f.replace(None, "a", false, None);
        assert_eq!(f.text, "进程a");
    }
}
