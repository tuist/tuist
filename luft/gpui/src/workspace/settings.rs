//! Desktop settings follow the Apple client's App / Account / Organizations
//! structure. Browsing organization settings never switches the workspace.
use gpui::{
    Context, Entity, FocusHandle, IntoElement, MouseButton, Render, SharedString, Subscription,
    Window, WindowControlArea, div, prelude::*, px,
};

use super::{Workspace, WorkspaceEvent};
use crate::components::{Button, Variant};
use crate::theme::Theme;

gpui::actions!(luft_settings, [CloseSettings]);

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Pane {
    App,
    Account,
    Organizations,
}

impl Pane {
    fn label(self) -> &'static str {
        match self {
            Self::App => "App",
            Self::Account => "Personal",
            Self::Organizations => "Organizations",
        }
    }
}

pub struct SettingsWindow {
    workspace: Entity<Workspace>,
    focus: FocusHandle,
    _workspace: Subscription,
    _theme: Subscription,
    _appearance: Subscription,
}

impl SettingsWindow {
    pub fn new(workspace: Entity<Workspace>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        workspace.update(cx, |workspace, cx| {
            workspace
                .subscriptions
                .update(cx, |panel, cx| panel.bind_window(window, cx));
        });
        let focus = cx.focus_handle();
        let tab = workspace.read(cx).settings_tab_focus[workspace.read(cx).settings_pane as usize]
            .clone();
        window.focus(&tab, cx);
        Self {
            _workspace: cx.observe(&workspace, |_, _, cx| cx.notify()),
            _theme: cx.observe_global::<crate::theme::ThemeState>(|_, cx| cx.notify()),
            _appearance: cx.observe_window_appearance(window, |_, _, cx| cx.notify()),
            workspace,
            focus,
        }
    }
}

impl Render for SettingsWindow {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = Theme::for_appearance(window.appearance(), cx);
        div()
            .size_full()
            .flex()
            .flex_col()
            .bg(theme.background)
            .track_focus(&self.focus)
            .on_action(
                cx.listener(|_, _: &crate::keyboard::NextFocus, window, cx| window.focus_next(cx)),
            )
            .on_action(
                cx.listener(|_, _: &crate::keyboard::PreviousFocus, window, cx| {
                    window.focus_prev(cx)
                }),
            )
            .on_action(
                cx.listener(|_, _: &crate::root::ShowSettings, window, _| window.activate_window()),
            )
            .on_action(cx.listener(|_, _: &CloseSettings, window, _| window.remove_window()))
            .on_key_down(|event, window, cx| {
                if event.keystroke.key == "escape" {
                    window.remove_window();
                    cx.stop_propagation();
                }
            })
            .child(
                div()
                    .id("settings-titlebar")
                    .role(gpui::Role::TitleBar)
                    .aria_label("Luft Settings")
                    .window_control_area(WindowControlArea::Drag)
                    .h(px(36.))
                    .flex_none()
                    .flex()
                    .items_center()
                    .px_4()
                    .when(cfg!(target_os = "macos"), |bar| bar.pl(px(80.)))
                    .bg(theme.sidebar)
                    .border_b_1()
                    .border_color(theme.border)
                    .text_xs()
                    .font_weight(gpui::FontWeight::MEDIUM)
                    .text_color(theme.text_muted)
                    .child(gpui::text!("Luft Settings"))
                    .on_mouse_down(MouseButton::Left, |event, window, _| {
                        if cfg!(target_os = "linux") {
                            window.start_window_move();
                        }
                        if cfg!(target_os = "macos") && event.click_count == 2 {
                            window.titlebar_double_click();
                        }
                    }),
            )
            .child(
                div().flex_1().min_h_0().child(
                    self.workspace
                        .update(cx, |workspace, cx| workspace.settings(window, cx)),
                ),
            )
    }
}

impl Workspace {
    pub fn settings_closed(&mut self, cx: &mut Context<Self>) {
        self.subscriptions
            .update(cx, |panel, cx| panel.set_visible(false, cx));
    }

    pub fn select_settings(&mut self, pane: Pane, cx: &mut Context<Self>) {
        self.settings_pane = pane;
        self.settings_section = 0;
        if pane == Pane::Organizations && self.settings_organization.is_none() {
            self.settings_organization = self
                .scope
                .read(cx)
                .organization()
                .or_else(|| self.scope.read(cx).organizations().first().cloned());
        }
        self.sync_settings(cx);
        cx.notify();
    }

    pub(super) fn sync_settings(&mut self, cx: &mut Context<Self>) {
        self.subscriptions.update(cx, |panel, cx| {
            panel.set_visible(
                self.settings_pane == Pane::Account && self.settings_section == 1,
                cx,
            );
        });
        let organization = if self.settings_pane == Pane::Organizations {
            self.settings_organization.clone()
        } else {
            None
        };
        self.mcp_servers.update(cx, |panel, cx| {
            panel.set_organization(organization.clone(), cx)
        });
        self.prompts
            .update(cx, |panel, cx| panel.set_organization(organization, cx));
    }

    fn settings(&self, window: &mut Window, cx: &mut Context<Self>) -> gpui::Stateful<gpui::Div> {
        let theme = Theme::for_appearance(window.appearance(), cx);
        let pane = self.settings_pane;
        let tabs = [Pane::App, Pane::Account, Pane::Organizations]
            .into_iter()
            .map(|choice| {
                Button::new(
                    SharedString::from(format!("settings-{}", choice.label())),
                    choice.label(),
                    Variant::Ghost,
                )
                .focus(
                    &self.settings_tab_focus[choice as usize]
                        .clone()
                        .tab_stop(choice == pane),
                )
                .render(None, window, cx, move |this, _, cx| {
                    this.select_settings(choice, cx)
                })
                .debug_selector(move || format!("settings-{}", choice.label()))
                .when(choice == pane, |tab| {
                    tab.bg(theme.row_selected).text_color(theme.text)
                })
                .role(gpui::Role::Tab)
                .aria_selected(choice == pane)
            })
            .collect::<Vec<_>>();
        let sections: &[&str] = match pane {
            Pane::App => &[],
            Pane::Account => &["Account Information", "AI Subscriptions", "MCP Servers"],
            Pane::Organizations => &["Saved Prompts", "MCP Servers"],
        };
        let section_tabs = sections
            .iter()
            .enumerate()
            .map(|(index, label)| {
                Button::new(
                    SharedString::from(format!("settings-section-{index}")),
                    *label,
                    Variant::Ghost,
                )
                .focus(
                    &self.settings_section_focus[index]
                        .clone()
                        .tab_stop(self.settings_section == index),
                )
                .render(None, window, cx, move |this, _, cx| {
                    this.settings_section = index;
                    this.sync_settings(cx);
                    cx.notify();
                })
                .debug_selector(move || format!("settings-section-{index}"))
                .when(self.settings_section == index, |tab| {
                    tab.bg(theme.row_selected)
                })
                .role(gpui::Role::Tab)
                .aria_selected(self.settings_section == index)
            })
            .collect::<Vec<_>>();
        let mut body = div()
            .flex()
            .flex_col()
            .gap_4()
            .w_full()
            .max_w(px(640.))
            .mx_auto();
        body = match (pane, self.settings_section) {
            (Pane::App, _) => body
                .child(
                    div()
                        .font_weight(gpui::FontWeight::SEMIBOLD)
                        .child(gpui::text!("Appearance")),
                )
                .child(self.themes(theme, window, cx))
                .child(
                    div()
                        .mt_4()
                        .font_weight(gpui::FontWeight::SEMIBOLD)
                        .child(gpui::text!("Updates")),
                )
                .child(gpui::text!(concat!("Luft ", env!("CARGO_PKG_VERSION"))))
                .child(
                    Button::new(
                        "settings-check-updates",
                        crate::updates::button_label(cx),
                        Variant::Secondary,
                    )
                    .render(
                        Some(&self.settings_scroll),
                        window,
                        cx,
                        |_, _, cx| cx.dispatch_action(&crate::updates::CheckForUpdates),
                    ),
                )
                .child(div().text_color(theme.text_muted).child(gpui::text!(
                    "Updates are verified before installation and require your approval."
                ))),
            (Pane::Account, 0) => body.child(self.profile(theme, window, cx)),
            (Pane::Account, 1) => body.child(self.subscriptions.clone()),
            (Pane::Account, _) => body.child(self.mcp_servers.clone()),
            (Pane::Organizations, _) if self.settings_organization.is_none() => {
                body.child(gpui::text!("No organizations")).child(
                    div()
                        .text_color(theme.text_muted)
                        .child(gpui::text!("Organizations you belong to appear here.")),
                )
            }
            (Pane::Organizations, 0) => body.child(self.prompts.clone()),
            (Pane::Organizations, _) => body.child(self.mcp_servers.clone()),
        };
        let mut content = div().flex().flex_1().min_h_0();
        if pane != Pane::App {
            let mut sidebar = div()
                .w(px(180.))
                .flex_none()
                .h_full()
                .p_3()
                .flex()
                .flex_col()
                .gap_1()
                .bg(theme.sidebar)
                .border_r_1()
                .border_color(theme.border);
            if pane == Pane::Account {
                sidebar = sidebar
                    .child(
                        div()
                            .p_2()
                            .rounded_sm()
                            .bg(theme.row_selected)
                            .child(gpui::text!(
                                self.account
                                    .handle
                                    .clone()
                                    .unwrap_or_else(|| "Personal account".into())
                            )),
                    )
                    .child(
                        div()
                            .text_xs()
                            .text_color(theme.text_muted)
                            .p_2()
                            .child(gpui::text!(self.server.to_string())),
                    )
                    .child(div().flex_1())
                    .child(
                        Button::new("settings-accounts", "Manage accounts…", Variant::Ghost)
                            .render(None, window, cx, |_, _, cx| {
                                cx.emit(WorkspaceEvent::Accounts)
                            }),
                    );
            } else {
                let names = self.scope.read(cx).organizations().to_vec();
                sidebar = sidebar.child(
                    div()
                        .id("settings-organizations")
                        .flex_1()
                        .min_h_0()
                        .overflow_y_scroll()
                        .children(names.into_iter().map(|name| {
                            let selected = self.settings_organization.as_ref() == Some(&name);
                            let choice = name.clone();
                            let selector = format!("settings-org-{name}");
                            Button::new(
                                SharedString::from(format!("settings-org-{name}")),
                                name,
                                Variant::Ghost,
                            )
                            .render(None, window, cx, move |this, _, cx| {
                                this.settings_organization = Some(choice.clone());
                                this.sync_settings(cx);
                                cx.notify();
                            })
                            .debug_selector(move || selector.clone())
                            .w_full()
                            .truncate()
                            .when(selected, |row| row.bg(theme.row_selected))
                        })),
                );
            }
            content = content.child(sidebar);
        }
        div()
            .id("settings-window")
            .size_full()
            .flex()
            .flex_col()
            .bg(theme.background)
            .text_color(theme.text)
            .text_sm()
            .line_height(gpui::relative(1.4))
            .child(
                div()
                    .id("settings-tabs")
                    .flex()
                    .flex_none()
                    .h(px(52.))
                    .items_center()
                    .justify_center()
                    .gap_2()
                    .border_b_1()
                    .border_color(theme.border)
                    .role(gpui::Role::TabList)
                    .aria_label("Settings")
                    .on_key_down(cx.listener(|this, event: &gpui::KeyDownEvent, window, cx| {
                        let index = this.settings_pane as usize;
                        let next = match event.keystroke.key.as_str() {
                            "left" => (index + 2) % 3,
                            "right" => (index + 1) % 3,
                            "home" => 0,
                            "end" => 2,
                            _ => return,
                        };
                        this.select_settings(
                            [Pane::App, Pane::Account, Pane::Organizations][next],
                            cx,
                        );
                        window.focus(&this.settings_tab_focus[next], cx);
                        cx.stop_propagation();
                    }))
                    .children(tabs),
            )
            .child(
                content.child(
                    div()
                        .flex()
                        .flex_col()
                        .flex_1()
                        .min_w_0()
                        .when(!sections.is_empty(), |column| {
                            column.child(
                                div()
                                    .id("settings-section-tabs")
                                    .flex()
                                    .flex_wrap()
                                    .gap_1()
                                    .p_3()
                                    .border_b_1()
                                    .border_color(theme.border)
                                    .role(gpui::Role::TabList)
                                    .aria_label(pane.label())
                                    .on_key_down(cx.listener(
                                        move |this, event: &gpui::KeyDownEvent, window, cx| {
                                            let count = sections.len();
                                            let index = this.settings_section;
                                            let next = match event.keystroke.key.as_str() {
                                                "left" => (index + count - 1) % count,
                                                "right" => (index + 1) % count,
                                                "home" => 0,
                                                "end" => count - 1,
                                                _ => return,
                                            };
                                            this.settings_section = next;
                                            this.sync_settings(cx);
                                            window.focus(&this.settings_section_focus[next], cx);
                                            cx.stop_propagation();
                                            cx.notify();
                                        },
                                    ))
                                    .children(section_tabs),
                            )
                        })
                        .child(
                            div()
                                .id("settings-body")
                                .flex_1()
                                .min_h_0()
                                .overflow_y_scroll()
                                .track_scroll(&self.settings_scroll)
                                .p_6()
                                .child(body),
                        ),
                ),
            )
    }
}
