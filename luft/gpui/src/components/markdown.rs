//! CommonMark rendered as native text, never HTML or a web view.
use std::{iter::Peekable, sync::Arc};

use gpui::{
    App, Div, FontStyle, FontWeight, HighlightStyle, InteractiveText, IntoElement, RenderOnce,
    ScrollHandle, SharedString, StrikethroughStyle, StyledText, UnderlineStyle, Window, div,
    prelude::*, px,
};
use pulldown_cmark::{CodeBlockKind, Event, Options, Parser, Tag};

use crate::{keyboard::KeyboardControl, theme::Theme};

const CODE_FONT: &str = if cfg!(target_os = "macos") {
    "Menlo"
} else if cfg!(target_os = "windows") {
    "Consolas"
} else {
    "monospace"
};

#[derive(Clone, Debug, Default, PartialEq)]
struct Mark {
    bold: bool,
    italic: bool,
    strike: bool,
    code: bool,
    link: Option<String>,
}

#[derive(Debug, PartialEq)]
enum Block {
    Paragraph,
    Heading(u8),
    Quote,
    List(Option<u64>),
    Item,
    Code(String),
    Table,
    Row,
    Cell,
    Rule,
}

#[derive(Debug, PartialEq)]
enum Node {
    Span(String, Mark),
    Block(Block, Vec<Node>),
}

fn link_target(target: &str) -> Option<String> {
    let url = url::Url::parse(target).ok()?;
    matches!(url.scheme(), "https" | "http" | "mailto").then(|| url.to_string())
}

fn parse(source: &str) -> Vec<Node> {
    let options =
        Options::ENABLE_STRIKETHROUGH | Options::ENABLE_TASKLISTS | Options::ENABLE_TABLES;
    nodes(
        &mut Parser::new_ext(source, options).peekable(),
        Mark::default(),
    )
}

fn nodes<'a>(events: &mut Peekable<impl Iterator<Item = Event<'a>>>, mark: Mark) -> Vec<Node> {
    let mut result = Vec::new();
    while let Some(event) = events.next() {
        match event {
            Event::Start(tag) => {
                let mut nested = mark.clone();
                let block = match tag {
                    Tag::Paragraph => Some(Block::Paragraph),
                    Tag::Heading { level, .. } => Some(Block::Heading(level as u8)),
                    Tag::BlockQuote(_) => Some(Block::Quote),
                    Tag::List(start) => Some(Block::List(start)),
                    Tag::Item => Some(Block::Item),
                    Tag::CodeBlock(kind) => Some(Block::Code(match kind {
                        CodeBlockKind::Fenced(info) => {
                            info.split_whitespace().next().unwrap_or("").to_owned()
                        }
                        CodeBlockKind::Indented => String::new(),
                    })),
                    Tag::Table(_) => Some(Block::Table),
                    Tag::TableHead => {
                        nested.bold = true;
                        Some(Block::Row)
                    }
                    Tag::TableRow => Some(Block::Row),
                    Tag::TableCell => Some(Block::Cell),
                    Tag::Strong => {
                        nested.bold = true;
                        None
                    }
                    Tag::Emphasis => {
                        nested.italic = true;
                        None
                    }
                    Tag::Strikethrough => {
                        nested.strike = true;
                        None
                    }
                    Tag::Link { dest_url, .. } => {
                        nested.link = link_target(&dest_url);
                        None
                    }
                    Tag::Image { dest_url, .. } => {
                        // Preserve the alt text and destination without tracking pixels or remote loads.
                        nested.link = link_target(&dest_url);
                        result.push(Node::Span("Image: ".into(), nested.clone()));
                        None
                    }
                    _ => None,
                };
                let children = nodes(events, nested);
                if let Some(block) = block {
                    result.push(Node::Block(block, children));
                } else {
                    result.extend(children);
                }
            }
            Event::End(_) => break,
            Event::Text(text) | Event::Html(text) | Event::InlineHtml(text) => {
                result.push(Node::Span(text.into_string(), mark.clone()));
            }
            Event::Code(text) => result.push(Node::Span(
                text.into_string(),
                Mark {
                    code: true,
                    ..mark.clone()
                },
            )),
            Event::SoftBreak => result.push(Node::Span(" ".into(), mark.clone())),
            Event::HardBreak => result.push(Node::Span("\n".into(), mark.clone())),
            Event::Rule => result.push(Node::Block(Block::Rule, vec![])),
            Event::TaskListMarker(checked) => result.push(Node::Span(
                if checked { "☑ " } else { "☐ " }.into(),
                mark.clone(),
            )),
            _ => {}
        }
    }
    result
}

#[derive(IntoElement)]
pub struct Markdown {
    source: String,
    theme: Theme,
    scroll: Option<ScrollHandle>,
}

impl Markdown {
    pub fn new(source: String, theme: Theme) -> Self {
        Self {
            source,
            theme,
            scroll: None,
        }
    }

    pub fn scroll(mut self, scroll: &ScrollHandle) -> Self {
        self.scroll = Some(scroll.clone());
        self
    }
}

impl RenderOnce for Markdown {
    fn render(self, window: &mut Window, cx: &mut App) -> impl IntoElement {
        let parsed = window.use_keyed_state("parsed-markdown", cx, |_, _| {
            (self.source.clone(), Arc::new(parse(&self.source)))
        });
        if parsed.read(cx).0 != self.source {
            parsed.update(cx, |parsed, _| {
                *parsed = (self.source.clone(), Arc::new(parse(&self.source)));
            });
        }
        let nodes = parsed.read(cx).1.clone();
        render_nodes(&nodes, "md", self.theme, self.scroll.as_ref(), window, cx)
            .whitespace_normal()
            .line_height(gpui::rems(1.5))
    }
}

fn render_nodes(
    nodes: &[Node],
    path: &str,
    theme: Theme,
    scroll: Option<&ScrollHandle>,
    window: &mut Window,
    cx: &mut App,
) -> Div {
    let mut column = div().flex().flex_col().gap_2().min_w_0();
    let mut spans = Vec::new();
    for (index, node) in nodes.iter().enumerate() {
        let id = format!("{path}-{index}");
        match node {
            Node::Span(text, mark) => spans.push((text.as_str(), mark)),
            Node::Block(block, children) => {
                if !spans.is_empty() {
                    column = column.child(inline(
                        &spans,
                        format!("{id}-text"),
                        theme,
                        scroll,
                        window,
                        cx,
                    ));
                    spans.clear();
                }
                let element = match block {
                    Block::Rule => div().h(px(1.)).my_2().bg(theme.border),
                    Block::Code(language) => {
                        let code = plain_text(children);
                        div()
                            .flex()
                            .flex_col()
                            .gap_2()
                            .min_w_0()
                            .p_3()
                            .rounded_md()
                            .bg(theme.sidebar)
                            .when(!language.is_empty(), |block| {
                                block.child(
                                    div()
                                        .text_xs()
                                        .text_color(theme.text_muted)
                                        .child(gpui::text!(language.clone())),
                                )
                            })
                            .child(
                                div()
                                    .id(SharedString::from(format!("{id}-code")))
                                    .debug_selector(|| "markdown-code".into())
                                    .overflow_x_scroll()
                                    .child(
                                        div()
                                            .whitespace_nowrap()
                                            .font_family(CODE_FONT)
                                            .text_sm()
                                            .child(gpui::text!(
                                                code.trim_end_matches('\n').to_owned()
                                            )),
                                    ),
                            )
                    }
                    Block::List(start) => {
                        let mut list = div().flex().flex_col().gap_1().min_w_0();
                        for (index, item) in children.iter().enumerate() {
                            let body = match item {
                                Node::Block(Block::Item, body) => body.as_slice(),
                                _ => std::slice::from_ref(item),
                            };
                            let marker = if start.is_none()
                                && matches!(plain_text(body).chars().next(), Some('☑' | '☐'))
                            {
                                String::new()
                            } else {
                                start.map_or_else(
                                    || "•".into(),
                                    |start| format!("{}.", start + index as u64),
                                )
                            };
                            list = list.child(
                                div()
                                    .flex()
                                    .items_start()
                                    .gap_2()
                                    .min_w_0()
                                    .child(
                                        div()
                                            .min_w(px(20.))
                                            .flex_none()
                                            .text_color(theme.text_muted)
                                            .child(gpui::text!(marker)),
                                    )
                                    .child(
                                        render_nodes(
                                            body,
                                            &format!("{id}-{index}"),
                                            theme,
                                            scroll,
                                            window,
                                            cx,
                                        )
                                        .flex_1(),
                                    ),
                            );
                        }
                        list
                    }
                    _ => {
                        let body = render_nodes(children, &id, theme, scroll, window, cx);
                        match block {
                            Block::Heading(level) => body
                                .font_weight(FontWeight::SEMIBOLD)
                                .text_size(px(match level {
                                    1 => 22.,
                                    2 => 19.,
                                    _ => 16.,
                                })),
                            Block::Quote => body
                                .pl_3()
                                .border_l_2()
                                .border_color(theme.border)
                                .text_color(theme.text_muted),
                            Block::Table => div().min_w_0().child(
                                div()
                                    .id(SharedString::from(id.clone()))
                                    .debug_selector(|| "markdown-table".into())
                                    .overflow_x_scroll()
                                    .child(body.gap_0()),
                            ),
                            Block::Row => body
                                .flex_row()
                                .gap_0()
                                .border_b_1()
                                .border_color(theme.border),
                            Block::Cell => body.flex_1().min_w(px(140.)).p_2(),
                            _ => body,
                        }
                    }
                };
                column = column.child(element);
            }
        }
    }
    if !spans.is_empty() {
        column = column.child(inline(
            &spans,
            format!("{path}-text"),
            theme,
            scroll,
            window,
            cx,
        ));
    }
    column
}

fn plain_text(nodes: &[Node]) -> String {
    nodes
        .iter()
        .map(|node| match node {
            Node::Span(text, _) => text.clone(),
            Node::Block(_, children) => plain_text(children),
        })
        .collect()
}

fn inline(
    spans: &[(&str, &Mark)],
    id: String,
    theme: Theme,
    scroll: Option<&ScrollHandle>,
    window: &mut Window,
    cx: &mut App,
) -> Div {
    let mut text = String::new();
    let mut highlights = Vec::new();
    let mut fonts = Vec::new();
    let mut links: Vec<(std::ops::Range<usize>, String)> = Vec::new();
    for (span, mark) in spans {
        let start = text.len();
        text.push_str(span);
        let range = start..text.len();
        let highlight = HighlightStyle {
            font_weight: mark.bold.then_some(FontWeight::BOLD),
            font_style: mark.italic.then_some(FontStyle::Italic),
            background_color: mark.code.then_some(theme.row_hover),
            color: mark.link.as_ref().map(|_| theme.accent),
            underline: mark.link.as_ref().map(|_| UnderlineStyle {
                thickness: px(1.),
                color: Some(theme.accent),
                wavy: false,
            }),
            strikethrough: mark.strike.then_some(StrikethroughStyle {
                thickness: px(1.),
                color: Some(theme.text_muted),
            }),
            ..Default::default()
        };
        highlights.push((range.clone(), highlight));
        if mark.code {
            fonts.push((range.clone(), CODE_FONT.into()));
        }
        if let Some(url) = &mark.link {
            if let Some((previous, _)) = links.last_mut().filter(|(previous, previous_url)| {
                previous.end == range.start && previous_url == url
            }) {
                previous.end = range.end;
            } else {
                links.push((range, url.clone()));
            }
        }
    }
    if links.is_empty() {
        return div().child(InteractiveText::new(
            SharedString::from(id),
            StyledText::new(text)
                .with_highlights(highlights)
                .with_font_family_overrides(fonts),
        ));
    }
    // A paragraph is one keyboard stop. Arrows choose among its links; Enter opens
    // the selected link. Pointer clicks still hit the individual inline ranges.
    let state = window.use_keyed_state(SharedString::from(id.clone()), cx, |_, cx| {
        (cx.focus_handle().tab_stop(true), 0usize)
    });
    let (focus, selected) = state.read(cx).clone();
    let selected = selected.min(links.len() - 1);
    if focus.is_focused(window) {
        for (range, highlight) in &mut highlights {
            if range.start < links[selected].0.end && range.end > links[selected].0.start {
                highlight.background_color = Some(theme.row_selected);
            }
        }
    }
    let styled = StyledText::new(text.clone())
        .with_highlights(highlights)
        .with_font_family_overrides(fonts);
    let url = links[selected].1.clone();
    let label = format!("{}: {}", &text[links[selected].0.clone()], url);
    let count = links.len();
    let ranges = links.iter().map(|(range, _)| range.clone()).collect();
    let keyboard_links = links.clone();
    let accessible_url = url.clone();
    div().child(
        div()
            .id(SharedString::from(format!("{id}-links")))
            .keyboard_control_focused(label, theme, scroll, Some(&focus), window, cx)
            .role(gpui::Role::Link)
            .aria_description(
                "Enter opens the link. Left and Right choose another link in this paragraph.",
            )
            .on_a11y_action(gpui::AccessibleAction::Click, move |_, _, cx| {
                cx.open_url(&accessible_url)
            })
            .on_key_down(move |event, _, cx| {
                match event.keystroke.key.as_str() {
                    "enter" | "space" => cx.open_url(&keyboard_links[selected].1),
                    "left" => state.update(cx, |(_, index), cx| {
                        *index = (selected + count - 1) % count;
                        cx.notify();
                    }),
                    "right" => state.update(cx, |(_, index), cx| {
                        *index = (selected + 1) % count;
                        cx.notify();
                    }),
                    _ => return,
                }
                cx.stop_propagation();
            })
            .child(
                InteractiveText::new(SharedString::from(id), styled)
                    .on_click(ranges, move |index, _, cx| cx.open_url(&links[index].1)),
            ),
    )
}

#[cfg(all(test, debug_assertions))]
mod tests {
    use super::*;
    use gpui::{Context, Render, TestAppContext, VisualTestContext, size};

    struct Transcript(String);

    impl Render for Transcript {
        fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
            let theme = Theme::for_appearance(window.appearance(), cx);
            div()
                .size_full()
                .p_4()
                .child(Markdown::new(self.0.clone(), theme))
        }
    }

    fn draw(cx: &mut VisualTestContext) {
        cx.run_until_parked();
        for _ in 0..2 {
            cx.update(|window, cx| window.draw(cx).clear(cx));
        }
    }

    #[gpui::test]
    fn links_are_keyboard_accessible_safe_and_follow_message_updates(cx: &mut TestAppContext) {
        let (view, cx) = cx.add_window_view(|_, _| Transcript(
            "[unsafe](javascript:alert%281%29) [local](file:///tmp/test) [data](data:text/html,hello)\n\n[**É😀**](https://tuist.dev) and [`docs`](https://tuist.dev/docs)".into()
        ));
        cx.update(|window, _| window.activate_window());
        draw(cx);
        cx.update(|window, cx| window.focus_next(cx));
        cx.simulate_keystrokes("enter");
        assert_eq!(cx.opened_url().as_deref(), Some("https://tuist.dev/"));
        cx.simulate_keystrokes("right");
        draw(cx);
        cx.simulate_keystrokes("enter");
        assert_eq!(cx.opened_url().as_deref(), Some("https://tuist.dev/docs"));
        // A streamed edit changes both the paragraph and its link count.
        view.update(cx, |view, cx| {
            view.0 = "[Email](mailto:hello@tuist.dev)".into();
            cx.notify();
        });
        draw(cx);
        cx.update(|window, cx| window.focus_next(cx));
        cx.simulate_keystrokes("enter");
        assert_eq!(cx.opened_url().as_deref(), Some("mailto:hello@tuist.dev"));
    }

    #[gpui::test]
    fn long_code_and_tables_stay_inside_a_compact_message(cx: &mut TestAppContext) {
        let (_, cx) = cx.add_window_view(|_, _| Transcript(format!(
            "# Result\n\n- **Ready** with `inline code`\n  - *Nested* and ~~old~~\n\n> Keep the context.\n\n| Build | Result | Duration |\n| --- | --- | --- |\n| macOS | Passed | 42s |\n\n```rust\nlet url = \"{}\";", "x".repeat(300)
        )));
        cx.simulate_resize(size(px(360.), px(640.)));
        draw(cx);
        for selector in ["markdown-code", "markdown-table"] {
            let bounds = cx.debug_bounds(selector).unwrap();
            assert!(
                bounds.left() >= px(16.) && bounds.right() <= px(344.),
                "{selector}: {bounds:?}"
            );
        }
    }
}
