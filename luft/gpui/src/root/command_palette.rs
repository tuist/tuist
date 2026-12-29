//! Zed's command palette pattern: a focused picker, query-filtered commands,
//! and restoration of the previous focus before executing the chosen action.
use gpui::{
    Context, Entity, EventEmitter, Focusable, MouseButton, Render, ScrollHandle, Subscription,
    Window, div, prelude::*, px,
};
use tuist_navigation::Tab;
use tuist_session::Status;

use super::Root;
use crate::input::{Submitted, TextInput};
use crate::theme::Theme;
use crate::workspace::settings::Pane;

gpui::actions!(luft_commands, [ToggleCommandPalette]);

#[derive(Clone, Copy)]
enum Command {
    Destination(Tab),
    Settings(Pane),
}

impl Command {
    fn label(self) -> &'static str {
        match self {
            Self::Destination(Tab::Home) => "Go to Home",
            Self::Destination(Tab::Threads) => "New Thread",
            Self::Destination(Tab::Lounges) => "New Lounge",
            Self::Destination(Tab::Dms) => "New Direct Message",
            Self::Destination(Tab::Profile) => "Open Personal Settings",
            Self::Settings(Pane::App) => "Open App Settings",
            Self::Settings(Pane::Account) => "Open Personal Settings",
            Self::Settings(Pane::Organizations) => "Open Organization Settings",
        }
    }
}

enum PaletteEvent {
    Run(Command),
    Dismiss,
}

pub(super) struct CommandPalette {
    input: Entity<TextInput>,
    commands: Vec<Command>,
    selected: usize,
    scroll: ScrollHandle,
    _input: Subscription,
    _submit: Subscription,
}

impl EventEmitter<PaletteEvent> for CommandPalette {}

impl CommandPalette {
    fn new(signed_in: bool, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let input = cx.new(|cx| TextInput::named("Search commands", "Search commands…", cx));
        window.focus(&input.focus_handle(cx), cx);
        let mut commands = vec![Command::Settings(Pane::App)];
        if signed_in {
            commands.extend([
                Command::Settings(Pane::Account),
                Command::Settings(Pane::Organizations),
                Command::Destination(Tab::Home),
                Command::Destination(Tab::Threads),
                Command::Destination(Tab::Lounges),
                Command::Destination(Tab::Dms),
            ]);
        }
        Self {
            _input: cx.observe(&input, |this, _, cx| {
                this.selected = 0;
                this.scroll.set_offset(gpui::Point::default());
                cx.notify();
            }),
            _submit: cx.subscribe(&input, |this, _, _: &Submitted, cx| this.confirm(cx)),
            input,
            commands,
            selected: 0,
            scroll: ScrollHandle::new(),
        }
    }

    fn matches(&self, cx: &gpui::App) -> Vec<Command> {
        let query = self.input.read(cx).value().to_lowercase();
        self.commands
            .iter()
            .copied()
            .filter(|command| {
                let label = command.label().to_lowercase();
                query.split_whitespace().all(|word| label.contains(word))
            })
            .collect()
    }

    fn confirm(&mut self, cx: &mut Context<Self>) {
        if let Some(command) = self.matches(cx).get(self.selected) {
            cx.emit(PaletteEvent::Run(*command));
        }
    }
}

impl Render for CommandPalette {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = Theme::for_appearance(window.appearance(), cx);
        let matches = self.matches(cx);
        let count = matches.len();
        div()
            .id("command-palette-overlay")
            .absolute()
            .inset_0()
            .occlude()
            .bg(theme.background.opacity(0.6))
            .flex()
            .justify_center()
            .items_start()
            .pt_8()
            .px_4()
            .on_mouse_down(
                MouseButton::Left,
                cx.listener(|_, _, _, cx| cx.emit(PaletteEvent::Dismiss)),
            )
            .on_action(
                cx.listener(|this, _: &crate::keyboard::NextFocus, window, cx| {
                    window.focus(&this.input.focus_handle(cx), cx);
                    cx.stop_propagation();
                }),
            )
            .on_action(
                cx.listener(|this, _: &crate::keyboard::PreviousFocus, window, cx| {
                    window.focus(&this.input.focus_handle(cx), cx);
                    cx.stop_propagation();
                }),
            )
            .on_key_down(cx.listener(move |this, event: &gpui::KeyDownEvent, _, cx| {
                match event.keystroke.key.as_str() {
                    "escape" => cx.emit(PaletteEvent::Dismiss),
                    "up" if count > 0 => this.selected = (this.selected + count - 1) % count,
                    "down" if count > 0 => this.selected = (this.selected + 1) % count,
                    _ => return,
                }
                this.scroll.scroll_to_item(this.selected);
                cx.stop_propagation();
                cx.notify();
            }))
            .child(
                div()
                    .id("command-palette")
                    .debug_selector(|| "command-palette".into())
                    .role(gpui::Role::Dialog)
                    .aria_label("Command menu")
                    .flex()
                    .flex_col()
                    .w_full()
                    .max_w(px(560.))
                    .max_h(gpui::relative(0.9))
                    .bg(theme.background)
                    .border_1()
                    .border_color(theme.border)
                    .rounded_lg()
                    .shadow_lg()
                    .on_mouse_down(MouseButton::Left, |_, _, cx| cx.stop_propagation())
                    .child(div().p_2().child(self.input.clone()))
                    .child(
                        div()
                            .id("command-results")
                            .role(gpui::Role::ListBox)
                            .aria_label("Commands")
                            .overflow_y_scroll()
                            .track_scroll(&self.scroll)
                            .min_h_0()
                            .p_1()
                            .when(count == 0, |list| {
                                list.child(
                                    div()
                                        .p_3()
                                        .text_color(theme.text_muted)
                                        .child(gpui::text!("No matching commands")),
                                )
                            })
                            .children(matches.into_iter().enumerate().map(|(index, command)| {
                                div()
                                    .id(index)
                                    .debug_selector(move || format!("command-{index}"))
                                    .role(gpui::Role::ListBoxOption)
                                    .aria_label(command.label())
                                    .aria_selected(index == self.selected)
                                    .px_3()
                                    .py_2()
                                    .rounded_md()
                                    .when(index == self.selected, |row| row.bg(theme.row_selected))
                                    .hover(move |row| row.bg(theme.row_hover))
                                    .on_click(cx.listener(move |_, _, _, cx| {
                                        cx.emit(PaletteEvent::Run(command))
                                    }))
                                    .child(gpui::text!(command.label()))
                            })),
                    )
                    .child(
                        div()
                            .border_t_1()
                            .border_color(theme.border)
                            .px_3()
                            .py_2()
                            .text_xs()
                            .text_color(theme.text_muted)
                            .child(gpui::text!("↑↓ Navigate    Enter Open    Esc Close")),
                    ),
            )
    }
}

impl Root {
    pub(super) fn toggle_command_palette(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.palette.is_some() {
            self.close_command_palette(window, cx);
            return;
        }
        if self.busy || self.editing_accounts {
            return;
        }
        if self.menu.is_some() {
            self.close_menu(window, cx);
        }
        self.palette_previous_focus = window.focused(cx);
        let signed_in = matches!(self.status, Some(Status::SignedIn(_)));
        let palette = cx.new(|cx| CommandPalette::new(signed_in, window, cx));
        self.palette_events =
            Some(
                cx.subscribe_in(&palette, window, |this, _, event, window, cx| {
                    this.close_command_palette(window, cx);
                    if let PaletteEvent::Run(command) = event {
                        match command {
                            Command::Destination(tab) => this.show(*tab, window, cx),
                            Command::Settings(pane) => this.open_settings(*pane, window, cx),
                        }
                    }
                }),
            );
        self.palette = Some(palette);
        cx.notify();
    }

    pub(super) fn close_command_palette(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.palette = None;
        self.palette_events = None;
        if let Some(focus) = self.palette_previous_focus.take() {
            window.focus(&focus, cx);
        }
        cx.notify();
    }
}
