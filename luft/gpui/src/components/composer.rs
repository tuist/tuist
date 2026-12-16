use gpui::{App, Div, Entity, Stateful, Window, div, prelude::*, px};

use crate::input::TextInput;
use crate::theme::Theme;

/// A single writing surface with secondary controls below the message.
pub fn composer(
    input: &Entity<TextInput>,
    controls: Option<Stateful<Div>>,
    send: Stateful<Div>,
    theme: Theme,
    window: &Window,
    cx: &App,
) -> Div {
    div().flex_none().px_4().py_3().child(
        div()
            .flex()
            .flex_col()
            .w_full()
            .max_w(px(760.))
            .mx_auto()
            .rounded_lg()
            .border_1()
            .border_color(if input.read(cx).focus_handle.is_focused(window) {
                theme.accent
            } else {
                theme.border
            })
            .bg(theme.background)
            .child(input.clone())
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap_2()
                    .px_2()
                    .pb_2()
                    .children(controls)
                    .child(div().flex_1())
                    .child(send),
            ),
    )
}
