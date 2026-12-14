use gpui::{
    App, Context, Entity, EventEmitter, FocusHandle, FontWeight, IntoElement, KeyBinding, Pixels,
    Render, ScrollHandle, SharedString, Subscription, Window, actions, div, prelude::*, px, svg,
};
use std::{cell::Cell, rc::Rc, sync::Arc};
use tuist_navigation::{Navigation, Tab as Destination};
use tuist_session::{Account, Session};

use crate::assets;
use crate::components::{Button, Variant};
use crate::keyboard::KeyboardControl;
use crate::theme::{Theme, ThemeState};
use tuist_app_core::theme as theme_catalog;

pub(crate) mod home;
mod live;
mod lounges;
mod mcp_servers;
mod preview;
mod prompts;
mod releases;
pub(crate) mod settings;
mod socket;
mod subscriptions;
mod sync;
mod threads;

use lounges::{LoungesPanel, Scope};
use mcp_servers::McpServersPanel;
use subscriptions::SubscriptionsPanel;
use threads::ThreadsPanel;

actions!(
    tuist_workspace,
    [ShowHome, ShowThreads, ShowLounges, ShowDms, ShowProfile]
);

/// Settings are a separate window, not a workspace destination.
const DOCK: [Destination; 4] = [
    Destination::Home,
    Destination::Threads,
    Destination::Lounges,
    Destination::Dms,
];

/// Modifier+1 to 6 select the dock's destinations in order, as in chat apps.
/// Application shortcuts use Cmd on the macOS development host.
pub fn init(cx: &mut App) {
    let keys = if cfg!(target_os = "macos") {
        ["cmd-1", "cmd-2", "cmd-3", "cmd-4", "cmd-5", "cmd-6"]
    } else {
        ["ctrl-1", "ctrl-2", "ctrl-3", "ctrl-4", "ctrl-5", "ctrl-6"]
    };
    cx.bind_keys([
        KeyBinding::new(keys[0], ShowHome, None),
        KeyBinding::new(keys[1], ShowThreads, None),
        KeyBinding::new(keys[2], ShowLounges, None),
        KeyBinding::new(keys[3], ShowDms, None),
        KeyBinding::new(keys[5], ShowProfile, None),
        KeyBinding::new(
            "escape",
            prompts::DismissPrompts,
            Some("OrganizationPrompts"),
        ),
    ]);
}

pub enum WorkspaceEvent {
    SignOut,
    Settings(settings::Pane),
    Accounts,
}

fn title(destination: Destination) -> &'static str {
    match destination {
        Destination::Home => "Home",
        Destination::Threads => "Threads",
        Destination::Lounges => "Lounges",
        Destination::Dms => "DMs",
        Destination::Profile => "Profile",
        Destination::Ops => "Ops",
    }
}

fn icon(destination: Destination) -> &'static str {
    match destination {
        Destination::Home => assets::HOME_ICON,
        Destination::Threads => assets::THREADS_ICON,
        Destination::Lounges => assets::LOUNGES_ICON,
        Destination::Dms => assets::DMS_ICON,
        Destination::Profile => assets::PROFILE_ICON,
        Destination::Ops => assets::OPS_ICON,
    }
}

/// Initials stand in for an avatar image, which the token contract does not provide.
pub fn avatar(label: &str, size: Pixels, theme: Theme) -> gpui::Div {
    let initials: String = label
        .chars()
        .filter(|c| c.is_alphanumeric())
        .take(2)
        .flat_map(char::to_uppercase)
        .collect();
    div()
        .size(size)
        .flex_none()
        .rounded_full()
        .bg(theme.accent)
        .text_color(theme.accent_foreground)
        .font_weight(FontWeight::SEMIBOLD)
        .flex()
        .items_center()
        .justify_center()
        .child(if initials.is_empty() {
            "?".to_owned()
        } else {
            initials
        })
}

/// The signed-in shell, laid out like Zed's workspace: a left dock of
/// destinations next to the selected one, under the application title bar.
pub struct Workspace {
    navigation: Entity<Navigation>,
    account: Account,
    server: SharedString,
    scroll: ScrollHandle,
    sidebar_scroll: ScrollHandle,
    sidebar_width: Option<Pixels>,
    sidebar_resize_focus: FocusHandle,
    settings_scroll: ScrollHandle,
    threads: Entity<ThreadsPanel>,
    _sync: Entity<sync::ReadSync>,
    home: Entity<home::HomePanel>,
    lounges: Entity<LoungesPanel>,
    dms: Entity<LoungesPanel>,
    scope: Entity<Scope>,
    organization_scroll: ScrollHandle,
    switcher_open: bool,
    switcher_focus: FocusHandle,
    switcher_menu_focus: FocusHandle,
    switcher_selected: usize,
    switcher_bounds: Rc<Cell<gpui::Bounds<Pixels>>>,
    settings_pane: settings::Pane,
    settings_section: usize,
    settings_organization: Option<String>,
    settings_tab_focus: [FocusHandle; 3],
    settings_section_focus: [FocusHandle; 3],
    settings_themes_open: bool,
    subscriptions: Entity<SubscriptionsPanel>,
    releases: Entity<releases::ReleasesPanel>,
    mcp_servers: Entity<McpServersPanel>,
    prompts: Entity<prompts::PromptsPanel>,
    /// One per destination, so closing a preview can return focus to the sidebar.
    destination_focus: [FocusHandle; Destination::ALL.len()],
    _appearance: Subscription,
    _navigation: Subscription,
    _scope: Subscription,
    _releases: Subscription,
    _theme: Subscription,
    _conversations: [Subscription; 3],
}

impl EventEmitter<WorkspaceEvent> for Workspace {}

struct ResizeSidebar;

impl Workspace {
    pub fn new(
        account: Account,
        server: SharedString,
        session: Arc<Session>,
        navigation: Entity<Navigation>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let handle = account.handle.clone();
        let sync = cx.new(|cx| {
            sync::ReadSync::new(
                session.clone(),
                handle.clone(),
                navigation.clone(),
                window,
                cx,
            )
        });
        let home = cx.new(|cx| {
            home::HomePanel::new(
                session.clone(),
                handle.clone(),
                navigation.clone(),
                window,
                cx,
            )
        });
        let scope = cx.new(|cx| Scope::new(session.clone(), handle.clone(), window, cx));
        let [lounges, dms] = [Destination::Lounges, Destination::Dms].map(|tab| {
            cx.new(|cx| {
                LoungesPanel::new(tab, session.clone(), scope.clone(), navigation.clone(), cx)
            })
        });
        let subscriptions = cx.new(|cx| SubscriptionsPanel::new(session.clone(), window, cx));
        let scroll = ScrollHandle::new();
        let settings_scroll = ScrollHandle::new();
        let releases = cx.new(|cx| {
            releases::ReleasesPanel::new(session.clone(), &account, scroll.clone(), window, cx)
        });
        let mcp_servers = cx.new(|cx| McpServersPanel::new(session.clone(), None, cx));
        let prompts = cx.new(|cx| {
            prompts::PromptsPanel::new(session.clone(), None, false, settings_scroll.clone(), cx)
        });
        let threads = cx.new(|cx| {
            let mut panel = ThreadsPanel::new(
                session,
                handle,
                navigation.clone(),
                sync.clone(),
                window,
                cx,
            );
            panel.bind_scope(scope.clone(), cx);
            panel
        });
        let observer = cx.observe(&navigation, |this: &mut Self, navigation, cx| {
            this.sync_subscriptions(cx);
            if navigation.read(cx).tab != Destination::Ops {
                this.releases.update(cx, |panel, cx| panel.close(cx));
            }
            cx.notify();
        });
        let release_observer = cx.observe(&releases, |_, _, cx| cx.notify());
        let conversation_observers = [
            cx.observe(&threads, |_, _, cx| cx.notify()),
            cx.observe(&lounges, |_, _, cx| cx.notify()),
            cx.observe(&dms, |_, _, cx| cx.notify()),
        ];
        let mut workspace = Self {
            navigation,
            account,
            server,
            scroll,
            sidebar_scroll: ScrollHandle::new(),
            sidebar_width: None,
            sidebar_resize_focus: cx.focus_handle().tab_stop(true),
            settings_scroll,
            threads,
            _sync: sync,
            home,
            lounges,
            dms,
            scope: scope.clone(),
            organization_scroll: ScrollHandle::new(),
            switcher_open: false,
            switcher_focus: cx.focus_handle().tab_stop(true),
            switcher_menu_focus: cx.focus_handle(),
            switcher_selected: 0,
            switcher_bounds: Rc::new(Cell::new(gpui::Bounds::default())),
            settings_pane: settings::Pane::App,
            settings_section: 0,
            settings_organization: None,
            settings_tab_focus: std::array::from_fn(|_| cx.focus_handle().tab_stop(true)),
            settings_section_focus: std::array::from_fn(|_| cx.focus_handle().tab_stop(true)),
            settings_themes_open: false,
            subscriptions,
            releases,
            mcp_servers,
            prompts,
            destination_focus: Destination::ALL.map(|_| cx.focus_handle().tab_stop(true)),
            _appearance: cx.observe_window_appearance(window, |_, _, cx| cx.notify()),
            _navigation: observer,
            _scope: cx.observe(&scope, |this: &mut Self, scope, cx| {
                let handle = scope.read(cx).handle();
                this.home
                    .update(cx, |panel, cx| panel.set_account(handle.clone(), cx));
                this.releases
                    .update(cx, |panel, cx| panel.set_account(handle, cx));
                if this.settings_pane == settings::Pane::Organizations
                    && this.settings_organization.is_none()
                {
                    this.settings_organization = scope.read(cx).organizations().first().cloned();
                    this.sync_settings(cx);
                }
                cx.notify();
            }),
            _releases: release_observer,
            _theme: cx.observe_global::<crate::theme::ThemeState>(|_, cx| cx.notify()),
            _conversations: conversation_observers,
        };
        workspace.sync_subscriptions(cx);
        workspace
    }

    /// Completes the MCP server sign-in `luft://mcp-callback` answered.
    pub fn complete_mcp_server(&mut self, url: String, cx: &mut Context<Self>) {
        self.mcp_servers
            .update(cx, |panel, cx| panel.complete(url, cx));
    }

    fn sync_subscriptions(&mut self, cx: &mut Context<Self>) {
        let navigation = self.navigation.read(cx);
        let home_visible = navigation.tab == Destination::Home && navigation.preview.is_none();
        let handle = self.scope.read(cx).handle();
        self.home
            .update(cx, |panel, cx| panel.set_account(handle, cx));
        self.home
            .update(cx, |panel, cx| panel.set_visible(home_visible, cx));
    }

    /// Opens a collection's creation flow or selects a persistent destination.
    pub fn show(&mut self, destination: Destination, window: &mut Window, cx: &mut Context<Self>) {
        if destination == Destination::Profile {
            cx.emit(WorkspaceEvent::Settings(settings::Pane::Account));
            return;
        }
        self.navigation.update(cx, |navigation, cx| {
            if destination == Destination::Threads {
                navigation.navigate(tuist_navigation::Route::Luft(
                    tuist_app_core::navigation::Destination::NewThread { dictate: false },
                ));
            } else {
                navigation.select(destination);
            }
            cx.notify();
        });
        if matches!(destination, Destination::Lounges | Destination::Dms) {
            window.focus(&self.destination_focus[destination as usize], cx);
            let panel = if destination == Destination::Lounges {
                &self.lounges
            } else {
                &self.dms
            };
            panel.update(cx, |panel, cx| panel.compose(window, cx));
        } else if destination != Destination::Threads {
            window.focus(&self.destination_focus[destination as usize], cx);
        }
    }

    fn sidebar_size(&self, window: &Window) -> Pixels {
        let rem = window.rem_size();
        self.sidebar_width.unwrap_or(rem * 12.5).clamp(
            rem * 10.,
            (window.viewport_size().width - rem * 20.).clamp(rem * 10., rem * 24.),
        )
    }

    fn sidebar(
        &self,
        theme: Theme,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let current = self.navigation.read(cx).tab;
        div()
            .id("primary-navigation")
            .debug_selector(|| "primary-navigation".into())
            .role(gpui::Role::Navigation)
            .aria_label("Primary navigation")
            .relative()
            .flex()
            .flex_col()
            .w(self.sidebar_size(window))
            .h_full()
            .flex_none()
            .pt_2()
            .pb_2()
            .bg(theme.sidebar)
            .border_r_1()
            .border_color(theme.border)
            .on_drag_move::<ResizeSidebar>(cx.listener(
                |this, event: &gpui::DragMoveEvent<ResizeSidebar>, _, cx| {
                    this.sidebar_width = Some(event.event.position.x - event.bounds.left());
                    cx.notify();
                },
            ))
            .child(self.organizations(theme, window, cx))
            .child(
                div()
                    .id("sidebar-conversations")
                    .debug_selector(|| "sidebar-conversations".into())
                    .flex()
                    .flex_col()
                    .flex_1()
                    .min_h_0()
                    .gap_0p5()
                    .px_1p5()
                    .overflow_y_scroll()
                    .track_scroll(&self.sidebar_scroll)
                    .children(DOCK.into_iter().map(|destination| {
                        let navigation = self.navigation.read(cx);
                        let conversation = match destination {
                            Destination::Threads => navigation.luft.thread_id.is_some(),
                            Destination::Lounges => navigation.luft.lounge_id.is_some(),
                            Destination::Dms => navigation.luft.dm_id.is_some(),
                            _ => false,
                        };
                        let selected = destination == current && !conversation;
                        let section = matches!(
                            destination,
                            Destination::Threads | Destination::Lounges | Destination::Dms
                        );
                        let row = if section {
                            div()
                                .flex()
                                .items_center()
                                .gap_2()
                                .mt_3()
                                .px_1p5()
                                .child(
                                    svg()
                                        .path(icon(destination))
                                        .size_3p5()
                                        .flex_none()
                                        .text_color(theme.text_muted),
                                )
                                .child(
                                    div()
                                        .flex_1()
                                        .text_size(crate::theme::SIDEBAR_FONT_SIZE)
                                        .text_color(theme.text_muted)
                                        .font_weight(FontWeight::MEDIUM)
                                        .child(gpui::text!(title(destination))),
                                )
                                .child(
                                    Button::new(
                                        SharedString::from(format!("new-{}", title(destination))),
                                        "+",
                                        Variant::Ghost,
                                    )
                                    .focus(&self.destination_focus[destination as usize])
                                    .render(
                                        Some(&self.sidebar_scroll),
                                        window,
                                        cx,
                                        move |this, window, cx| this.show(destination, window, cx),
                                    )
                                    .debug_selector(move || {
                                        format!("navigation-{}", title(destination))
                                    })
                                    .aria_label(match destination {
                                        Destination::Threads => "New thread",
                                        Destination::Lounges => "New lounge",
                                        _ => "New direct message",
                                    })
                                    .cursor_default()
                                    .w_7()
                                    .h_7()
                                    .justify_center(),
                                )
                                .into_any_element()
                        } else {
                            div()
                                .id(title(destination))
                                .debug_selector(move || {
                                    format!("navigation-{}", title(destination))
                                })
                                .flex()
                                .items_center()
                                .gap_2()
                                .h_7()
                                .flex_none()
                                .px_1p5()
                                .rounded_sm()
                                .cursor_default()
                                .text_size(crate::theme::SIDEBAR_FONT_SIZE)
                                .text_color(theme.text)
                                .when(selected, |row| {
                                    row.bg(theme.accent.opacity(0.08))
                                        .font_weight(FontWeight::MEDIUM)
                                })
                                .when(!selected, |row| row.hover(|row| row.bg(theme.row_hover)))
                                .keyboard_control_focused(
                                    title(destination),
                                    theme,
                                    Some(&self.sidebar_scroll),
                                    Some(&self.destination_focus[destination as usize]),
                                    window,
                                    cx,
                                )
                                .when(selected, |row| row.aria_description("Current section"))
                                .when(!section, |row| {
                                    row.child(
                                        svg()
                                            .path(icon(destination))
                                            .size_3p5()
                                            .flex_none()
                                            .text_color(if selected {
                                                theme.accent
                                            } else {
                                                theme.text_muted
                                            }),
                                    )
                                })
                                .child(
                                    div()
                                        .min_w_0()
                                        .flex_1()
                                        .truncate()
                                        .child(title(destination)),
                                )
                                .on_click(cx.listener(move |this, _, _, cx| {
                                    this.navigation.update(cx, |navigation, cx| {
                                        navigation.select(destination);
                                        cx.notify();
                                    });
                                }))
                                .into_any_element()
                        };
                        let children = match destination {
                            Destination::Threads => self.threads.update(cx, |panel, cx| {
                                panel.sidebar(&self.sidebar_scroll, theme, window, cx)
                            }),
                            Destination::Lounges | Destination::Dms => {
                                let panel = if destination == Destination::Lounges {
                                    &self.lounges
                                } else {
                                    &self.dms
                                };
                                panel.update(cx, |panel, cx| {
                                    panel.sidebar(&self.sidebar_scroll, theme, window, cx)
                                })
                            }
                            _ => div(),
                        };
                        div()
                            .flex()
                            .flex_col()
                            .flex_none()
                            .child(
                                div()
                                    .id(("sidebar-heading", destination as usize))
                                    .when(section, |heading| {
                                        heading.role(gpui::Role::Heading).aria_level(2)
                                    })
                                    .child(row),
                            )
                            .child(children)
                    })),
            )
            .child(gpui::deferred(
                div()
                    .id("sidebar-resize-handle")
                    .debug_selector(|| "sidebar-resize-handle".into())
                    .keyboard_control_focused(
                        "Resize sidebar",
                        theme,
                        None,
                        Some(&self.sidebar_resize_focus),
                        window,
                        cx,
                    )
                    .role(gpui::Role::Splitter)
                    .aria_value(format!("{}", f32::from(self.sidebar_size(window))))
                    .a11y_synthetic_children(|tree| {
                        tree.parent_node()
                            .set_orientation(gpui::Orientation::Vertical)
                    })
                    .absolute()
                    .top_0()
                    .h_full()
                    // A six-pixel hit tolerance straddles the one-pixel pane boundary.
                    .right(px(-3.))
                    .w(px(6.))
                    .cursor_col_resize()
                    .occlude()
                    .hover(|handle| handle.bg(theme.row_selected))
                    .on_drag(ResizeSidebar, |_, _, _, cx| {
                        cx.stop_propagation();
                        cx.new(|_| gpui::EmptyView)
                    })
                    .on_key_down(cx.listener(|this, event: &gpui::KeyDownEvent, window, cx| {
                        let width = this.sidebar_size(window);
                        this.sidebar_width = match event.keystroke.key.as_str() {
                            "left" => Some(width - window.rem_size()),
                            "right" => Some(width + window.rem_size()),
                            "home" => Some(window.rem_size() * 10.),
                            "end" => Some(window.rem_size() * 24.),
                            _ => return,
                        };
                        cx.stop_propagation();
                        cx.notify();
                    }))
                    .on_mouse_down(
                        gpui::MouseButton::Left,
                        cx.listener(|this, _, window, cx| {
                            window.focus(&this.sidebar_resize_focus, cx);
                            cx.stop_propagation();
                        }),
                    )
                    .on_mouse_up(
                        gpui::MouseButton::Left,
                        cx.listener(|this, event: &gpui::MouseUpEvent, _, cx| {
                            if event.click_count == 2 {
                                this.sidebar_width = None;
                                cx.notify();
                            }
                        }),
                    ),
            ))
    }

    fn organizations(
        &self,
        theme: Theme,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let scope = self.scope.read(cx);
        let selected = scope.organization();
        let names = std::iter::once(None)
            .chain(scope.organizations().iter().cloned().map(Some))
            .collect::<Vec<_>>();
        let settings_index = names.len();
        let label = selected
            .clone()
            .or_else(|| self.account.handle.clone())
            .unwrap_or_else(|| "Personal account".into());
        let personal = self
            .account
            .handle
            .clone()
            .unwrap_or_else(|| "Personal account".into());
        let trigger_bounds = self.switcher_bounds.clone();
        div()
            .id("workspace-switcher-header")
            .debug_selector(|| "workspace-switcher-header".into())
            .relative()
            .flex()
            .items_center()
            .flex_none()
            .w_full()
            .px_1p5()
            .pb_2()
            .child(
                Button::new("workspace-switcher", "", Variant::Ghost)
                    .focus(&self.switcher_focus)
                    .render(None, window, cx, |this, window, cx| {
                        this.toggle_workspace_menu(window, cx);
                    })
                    .debug_selector(|| "workspace-switcher".into())
                    .w_full()
                    .min_w_0()
                    .h_8()
                    .gap_0()
                    .px_1p5()
                    .rounded_md()
                    .bg(theme.row_hover)
                    .text_size(crate::theme::SIDEBAR_FONT_SIZE)
                    .font_weight(FontWeight::MEDIUM)
                    .cursor_default()
                    .aria_label(format!("Switch organization, {label}"))
                    .aria_expanded(self.switcher_open)
                    .a11y_synthetic_children(|tree| {
                        tree.parent_node()
                            .set_has_popup(gpui::accesskit::HasPopup::Menu)
                    })
                    .when(self.switcher_open, |button| button.bg(theme.row_selected))
                    .on_key_down(cx.listener(|this, event: &gpui::KeyDownEvent, window, cx| {
                        if matches!(event.keystroke.key.as_str(), "down" | "up") {
                            if !this.switcher_open {
                                this.toggle_workspace_menu(window, cx);
                            }
                            cx.stop_propagation();
                        }
                    }))
                    .child(
                        svg()
                            .path(if selected.is_some() { assets::SERVER_ICON } else { assets::PROFILE_ICON })
                            .size_4()
                            .flex_none()
                            .mr_2()
                            .text_color(theme.text_muted),
                    )
                    .child(div().min_w_0().flex_1().truncate().mr_2().child(label))
                    .child(
                        svg()
                            .path("icons/chevron-down.svg")
                            .size_3p5()
                            .flex_none()
                            .text_color(theme.text_muted),
                    )
                    .child(
                        gpui::canvas(
                            move |bounds, _, _| trigger_bounds.set(bounds),
                            |_, _, _, _| {},
                        )
                        .absolute()
                        .inset_0(),
                    ),
            )
            .when(self.switcher_open, |section| {
                section.child(
                    gpui::deferred(
                        gpui::anchored()
                            .attach(self.switcher_bounds.get(), gpui::Anchor::BottomLeft)
                            .offset(gpui::point(px(0.), px(4.)))
                            .snap_to_window_with_margin(px(8.))
                            .child(
                                div()
                                    .id("workspace-menu")
                                    .debug_selector(|| "workspace-menu".into())
                                    .role(gpui::Role::Menu)
                                    .aria_label("Switch organization")
                                    .track_focus(&self.switcher_menu_focus)
                                    .occlude()
                                    .w_64()
                                    .text_size(crate::theme::SIDEBAR_FONT_SIZE)
                                    .p_1()
                                    .rounded_md()
                                    .bg(theme.background)
                                    .border_1()
                                    .border_color(theme.border)
                                    .shadow_lg()
                                    .on_mouse_down_out(cx.listener(
                                        |this, event: &gpui::MouseDownEvent, window, cx| {
                                            if !this.switcher_bounds.get().contains(&event.position)
                                            {
                                                this.close_workspace_menu(window, cx);
                                            }
                                        },
                                    ))
                                    .on_key_down(cx.listener(
                                        |this, event: &gpui::KeyDownEvent, window, cx| {
                                            let count =
                                                this.scope.read(cx).organizations().len() + 2;
                                            match event.keystroke.key.as_str() {
                                                "escape" => this.close_workspace_menu(window, cx),
                                                "tab" => {
                                                    this.close_workspace_menu(window, cx);
                                                    if event.keystroke.modifiers.shift {
                                                        window.focus_prev(cx);
                                                    } else {
                                                        window.focus_next(cx);
                                                    }
                                                }
                                                "up" => {
                                                    this.switcher_selected =
                                                        (this.switcher_selected + count - 1) % count
                                                }
                                                "down" => {
                                                    this.switcher_selected =
                                                        (this.switcher_selected + 1) % count
                                                }
                                                "home" => this.switcher_selected = 0,
                                                "end" => this.switcher_selected = count - 1,
                                                "enter" | "space" => {}
                                                _ => return,
                                            }
                                            if this.switcher_selected < count - 1 {
                                                this.organization_scroll
                                                    .scroll_to_item(this.switcher_selected);
                                            }
                                            cx.stop_propagation();
                                            cx.notify();
                                        },
                                    ))
                                    .on_key_up(cx.listener(
                                        |this, event: &gpui::KeyUpEvent, window, cx| {
                                            if matches!(
                                                event.keystroke.key.as_str(),
                                                "enter" | "space"
                                            ) && !event.keystroke.modifiers.modified()
                                            {
                                                if this.switcher_selected == this.scope.read(cx).organizations().len() + 1 {
                                                    this.open_organization_settings(window, cx);
                                                    cx.stop_propagation();
                                                    return;
                                                }
                                                let choice = if this.switcher_selected == 0 {
                                                    None
                                                } else {
                                                    this.scope
                                                        .read(cx)
                                                        .organizations()
                                                        .get(this.switcher_selected - 1)
                                                        .cloned()
                                                };
                                                this.choose_organization(choice, cx);
                                                window.focus(&this.switcher_focus, cx);
                                                cx.stop_propagation();
                                            }
                                        },
                                    ))
                                    .child(
                                        div().px_2().py_1().text_xs().text_color(theme.text_muted)
                                            .child("Switch organization"),
                                    )
                                    .child(
                                        div()
                                            .id("sidebar-organizations")
                                            .max_h(
                                                (window.viewport_size().height - window.rem_size() * 11.)
                                                    .max(window.rem_size() * 6.25),
                                            )
                                            .overflow_y_scroll()
                                            .track_scroll(&self.organization_scroll)
                                            .children(names.into_iter().enumerate().map(
                                                |(index, name)| {
                                                    let current = selected == name;
                                                    let label = name
                                                        .clone()
                                                        .unwrap_or_else(|| personal.clone());
                                                    let selector = format!(
                                                        "sidebar-organization-{}",
                                                        name.as_deref().unwrap_or("personal")
                                                    );
                                                    let choice = name.clone();
                                                    let accessible = cx.weak_entity();
                                                    let accessible_choice = choice.clone();
                                                    div()
                                                        .id(SharedString::from(selector.clone()))
                                                        .debug_selector(move || selector.clone())
                                                        .role(gpui::Role::MenuItemRadio)
                                                        .aria_label(if name.is_none() {
                                                            format!("{label}, Personal")
                                                        } else {
                                                            label.clone()
                                                        })
                                                        .aria_toggled(if current {
                                                            gpui::Toggled::True
                                                        } else {
                                                            gpui::Toggled::False
                                                        })
                                                        .when(
                                                            index == self.switcher_selected,
                                                            |row| {
                                                                row.aria_active_descendant()
                                                                    .bg(theme.row_selected)
                                                            },
                                                        )
                                                        .flex()
                                                        .items_center()
                                                        .gap_2()
                                                        .px_2()
                                                        .py_1()
                                                        .rounded_sm()
                                                        .hover(|row| row.bg(theme.row_hover))
                                                        .child(
                                                            svg()
                                                                .path(if name.is_some() { assets::SERVER_ICON } else { assets::PROFILE_ICON })
                                                                .size_4()
                                                                .flex_none()
                                                                .text_color(theme.text_muted),
                                                        )
                                                        .child(
                                                            div()
                                                                .min_w_0()
                                                                .flex_1()
                                                                .flex()
                                                                .flex_col()
                                                                .child(
                                                                    div()
                                                                        .whitespace_normal()
                                                                        .child(label),
                                                                )
                                                                .when(name.is_none(), |row| {
                                                                    row.child(
                                                                        div()
                                                                            .text_xs()
                                                                            .text_color(
                                                                                theme.text_muted,
                                                                            )
                                                                            .child("Personal"),
                                                                    )
                                                                }),
                                                        )
                                                        .child(div().w_4().flex_none().child(
                                                            if current { "✓" } else { "" },
                                                        ))
                                                        .on_a11y_action(
                                                            gpui::AccessibleAction::Click,
                                                            move |_, window, cx| {
                                                                let _ = accessible.update(
                                                                    cx,
                                                                    |this, cx| {
                                                                        this.choose_organization(
                                                                            accessible_choice
                                                                                .clone(),
                                                                            cx,
                                                                        );
                                                                        window.focus(
                                                                            &this.switcher_focus,
                                                                            cx,
                                                                        );
                                                                    },
                                                                );
                                                            },
                                                        )
                                                        .on_click(cx.listener(
                                                            move |this, _, window, cx| {
                                                                this.choose_organization(
                                                                    choice.clone(),
                                                                    cx,
                                                                );
                                                                window.focus(
                                                                    &this.switcher_focus,
                                                                    cx,
                                                                );
                                                            },
                                                        ))
                                                },
                                            )),
                                    )
                                    .child(
                                        div().mt_1().pt_1().border_t_1().border_color(theme.border)
                                            .child(
                                                div().id("organization-settings-menu-item")
                                                    .debug_selector(|| "organization-settings-menu-item".into())
                                                    .role(gpui::Role::MenuItem)
                                                    .aria_label("Organization settings…")
                                                    .when(self.switcher_selected == settings_index, |row| {
                                                        row.aria_active_descendant().bg(theme.row_selected)
                                                    })
                                                    .flex().items_center().gap_2().px_2().h_8().rounded_sm()
                                                    .hover(|row| row.bg(theme.row_hover))
                                                    .child(svg().path(assets::OPS_ICON).size_4().text_color(theme.text_muted))
                                                    .child("Organization settings…")
                                                    .on_click(cx.listener(|this, _, window, cx| this.open_organization_settings(window, cx)))
                                                    .on_a11y_action(gpui::AccessibleAction::Click, {
                                                        let weak = cx.weak_entity();
                                                        move |_, window, cx| {
                                                            let _ = weak.update(cx, |this, cx| this.open_organization_settings(window, cx));
                                                        }
                                                    }),
                                            ),
                                    ),
                            ),
                    )
                    .with_priority(1),
                )
            })
    }

    fn toggle_workspace_menu(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.switcher_open {
            self.close_workspace_menu(window, cx);
        } else {
            self.switcher_open = true;
            let scope = self.scope.read(cx);
            self.switcher_selected = scope
                .organization()
                .and_then(|name| {
                    scope
                        .organizations()
                        .iter()
                        .position(|candidate| *candidate == name)
                        .map(|index| index + 1)
                })
                .unwrap_or(0);
            self.organization_scroll
                .scroll_to_item(self.switcher_selected);
            window.focus(&self.switcher_menu_focus, cx);
            cx.notify();
        }
    }

    fn close_workspace_menu(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.switcher_open = false;
        window.focus(&self.switcher_focus, cx);
        cx.notify();
    }

    fn open_organization_settings(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.close_workspace_menu(window, cx);
        self.settings_organization = self.scope.read(cx).organization();
        cx.emit(WorkspaceEvent::Settings(settings::Pane::Organizations));
    }

    /// Switching workspaces clears every previous account's conversation and
    /// preview, but keeps the current destination.
    fn choose_organization(&mut self, organization: Option<String>, cx: &mut Context<Self>) {
        self.switcher_open = false;
        if self.scope.read(cx).organization() == organization {
            cx.notify();
            return;
        }
        self.navigation.update(cx, |navigation, cx| {
            navigation.reset();
            cx.notify();
        });
        self.scope
            .update(cx, |scope, cx| scope.select_organization(organization, cx));
    }

    /// What the person operates. Release review is the only part on the desktop yet;
    /// opened, it takes the whole page.
    fn ops(&self, theme: Theme, cx: &mut Context<Self>) -> impl IntoElement {
        if self.releases.read(cx).is_open() {
            return div()
                .w_full()
                .min_w_0()
                .px_8()
                .py_6()
                .child(self.releases.clone());
        }
        div()
            .flex()
            .flex_col()
            .w_full()
            .max_w(px(640.))
            .mx_auto()
            .px_8()
            .py_6()
            .child(
                div()
                    .pb_1()
                    .text_xs()
                    .font_weight(FontWeight::MEDIUM)
                    .text_color(theme.text_muted)
                    .child(gpui::text!("Release review")),
            )
            .child(self.releases.clone())
    }

    /// Personal account information, separate from app and organization settings.
    fn profile(
        &self,
        theme: Theme,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let handle = self.account.handle.clone();
        let email = self.account.email.clone();
        let name = handle
            .clone()
            .or_else(|| email.clone())
            .unwrap_or_else(|| "Tuist".into());
        let section = |label: &'static str| {
            div()
                .pt_4()
                .pb_1()
                .text_xs()
                .font_weight(FontWeight::MEDIUM)
                .text_color(theme.text_muted)
                .child(gpui::text!(label))
        };
        let row = |id: &'static str| {
            div()
                .id(id)
                .flex()
                .items_center()
                .justify_between()
                .gap_4()
                .min_h(px(36.))
                .border_b_1()
                .border_color(theme.border)
        };
        let value = |id: &'static str, label: &'static str, value: String| {
            row(id)
                .role(gpui::Role::Group)
                .aria_label(label)
                .child(div().child(label))
                .child(
                    div()
                        .truncate()
                        .text_color(theme.text_muted)
                        .child(gpui::text!(value)),
                )
        };
        let mut link = |id: &'static str, label: &'static str, url: &'static str| {
            row(id)
                .cursor_pointer()
                .hover(|row| row.text_color(theme.accent))
                .keyboard_control(label, theme, Some(&self.settings_scroll), window, cx)
                .on_a11y_action(gpui::AccessibleAction::Click, move |_, _, cx| {
                    cx.open_url(url)
                })
                .on_click(move |_, _, cx| cx.open_url(url))
                .child(label)
                .child(
                    svg()
                        .path(assets::EXTERNAL_LINK_ICON)
                        .size(px(14.))
                        .text_color(theme.text_muted),
                )
        };
        let terms = link("terms", "Terms of Service", "https://tuist.dev/terms");
        let privacy = link("privacy", "Privacy Policy", "https://tuist.dev/privacy");
        let help = link("help", "Get help", "mailto:contact@tuist.dev");
        div()
            .flex()
            .flex_col()
            .w_full()
            .max_w(px(640.))
            .mx_auto()
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap_3()
                    .child(avatar(&name, px(48.), theme).text_base())
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .min_w_0()
                            .child(
                                div()
                                    .text_base()
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .truncate()
                                    .child(gpui::text!(
                                        id = "profile-handle",
                                        handle.map_or(name, |handle| format!("@{handle}"))
                                    )),
                            )
                            .child(
                                div()
                                    .text_color(theme.text_muted)
                                    .truncate()
                                    .child(gpui::text!(self.server.to_string())),
                            ),
                    ),
            )
            .child(section("Account"))
            .child(value(
                "email",
                "Email",
                email.unwrap_or_else(|| "Not provided".into()),
            ))
            .child(value("server", "Server", self.server.to_string()))
            .child(section("Legal"))
            .child(terms)
            .child(privacy)
            .child(section("Support"))
            .child(help)
            .child(value(
                "app-version",
                "App version",
                env!("CARGO_PKG_VERSION").into(),
            ))
            .child(
                div().flex().pt_6().child(
                    div()
                        .id("sign-out")
                        .px_3()
                        .py_1()
                        .rounded_sm()
                        .border_1()
                        .border_color(theme.border)
                        .text_color(theme.error)
                        .cursor_pointer()
                        .hover(|button| button.bg(theme.row_hover))
                        .keyboard_control(
                            "Sign out",
                            theme,
                            Some(&self.settings_scroll),
                            window,
                            cx,
                        )
                        .child("Sign out")
                        .on_a11y_action(gpui::AccessibleAction::Click, {
                            let workspace = cx.weak_entity();
                            move |_, _, cx| {
                                let _ =
                                    workspace.update(cx, |_, cx| cx.emit(WorkspaceEvent::SignOut));
                            }
                        })
                        .on_click(cx.listener(|_, _, _, cx| cx.emit(WorkspaceEvent::SignOut))),
                ),
            )
    }

    /// One previewed choice per theme: the desktop's Omarchy theme while one is
    /// active, then the core's catalog, Noora first.
    fn themes(
        &self,
        theme: Theme,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let state = cx.try_global::<ThemeState>().cloned().unwrap_or_default();
        let dark = matches!(
            window.appearance(),
            gpui::WindowAppearance::Dark | gpui::WindowAppearance::VibrantDark
        );
        let choices = state
            .omarchy
            .map(|palette| (crate::theme::OMARCHY, "Desktop", palette))
            .into_iter()
            .chain(
                theme_catalog::themes()
                    .iter()
                    .map(|choice| (choice.id, choice.name, choice.palette(dark).into())),
            );
        let mut tiles = Vec::new();
        for (id, name, palette) in choices {
            let selected = id == state.current();
            if !self.settings_themes_open && !selected {
                continue;
            }
            let swatch = Theme::from_palette(palette);
            let line = |width: f32, color| div().h(px(4.)).w(px(width)).rounded_full().bg(color);
            tiles.push(
                div()
                    .id(SharedString::from(format!("theme-{id}")))
                    .flex()
                    .flex_col()
                    .gap_1p5()
                    .w(px(136.))
                    .p_1p5()
                    .rounded_md()
                    .border_1()
                    .border_color(if selected { theme.accent } else { theme.border })
                    .when(selected, |tile| tile.bg(theme.row_selected))
                    .when(!selected, |tile| {
                        tile.hover(|tile| tile.bg(theme.row_hover))
                    })
                    .cursor_pointer()
                    .keyboard_control(name, theme, Some(&self.settings_scroll), window, cx)
                    .role(gpui::Role::RadioButton)
                    .aria_toggled(if selected {
                        gpui::Toggled::True
                    } else {
                        gpui::Toggled::False
                    })
                    .on_a11y_action(gpui::AccessibleAction::Click, move |_, _, cx| {
                        crate::theme::select(id, cx)
                    })
                    .on_click(move |_, _, cx| crate::theme::select(id, cx))
                    .child(
                        div()
                            .flex()
                            .h(px(48.))
                            .rounded_sm()
                            .overflow_hidden()
                            .border_1()
                            .border_color(swatch.border)
                            .bg(swatch.background)
                            .child(div().w(px(28.)).h_full().bg(swatch.sidebar))
                            .child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .flex_1()
                                    .gap_1()
                                    .p_1p5()
                                    .child(line(52., swatch.text))
                                    .child(line(36., swatch.text_muted))
                                    .child(
                                        div()
                                            .mt_auto()
                                            .h(px(10.))
                                            .w(px(30.))
                                            .rounded_sm()
                                            .bg(swatch.accent),
                                    ),
                            ),
                    )
                    .child(div().text_xs().truncate().child(name)),
            );
        }
        div()
            .id("themes")
            .role(gpui::Role::RadioGroup)
            .aria_label("Theme")
            .flex()
            .flex_col()
            .gap_2()
            .pt_1()
            .child(
                div()
                    .text_xs()
                    .text_color(theme.text_muted)
                    .child(gpui::text!(
                        "Tuist follows the system appearance. Other themes have their own."
                    )),
            )
            .child(div().flex().flex_wrap().gap_2().children(tiles))
            .child(
                Button::new(
                    "choose-theme",
                    if self.settings_themes_open {
                        "Show selected theme"
                    } else {
                        "Choose theme…"
                    },
                    Variant::Ghost,
                )
                .render(Some(&self.settings_scroll), window, cx, |this, _, cx| {
                    this.settings_themes_open = !this.settings_themes_open;
                    cx.notify();
                })
                .aria_expanded(self.settings_themes_open),
            )
    }

    fn content(
        &self,
        theme: Theme,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let navigation = self.navigation.read(cx);
        let selected = navigation.tab;
        let preview = navigation.preview.clone();
        div()
            .flex()
            .flex_col()
            .flex_1()
            .h_full()
            .min_w_0()
            .when(preview.is_some(), |column| {
                column.child(
                    div()
                        .id("workspace-heading")
                        .debug_selector(|| "workspace-heading".into())
                        .role(gpui::Role::Heading)
                        .aria_label("Preview")
                        .aria_level(1)
                        .flex()
                        .items_center()
                        .h(px(40.))
                        .px_3()
                        .border_b_1()
                        .border_color(theme.border)
                        .font_weight(FontWeight::MEDIUM)
                        .child("Preview"),
                )
            })
            .child(match (preview, selected) {
                (None, Destination::Home) => div()
                    .flex_1()
                    .min_h_0()
                    .child(self.home.clone())
                    .into_any_element(),
                // Conversations scroll their own body so its composer stays docked at the bottom.
                (None, Destination::Threads) => div()
                    .flex_1()
                    .min_h_0()
                    .child(self.threads.clone())
                    .into_any_element(),
                (None, Destination::Lounges) => div()
                    .flex_1()
                    .min_h_0()
                    .child(self.lounges.clone())
                    .into_any_element(),
                (None, Destination::Dms) => div()
                    .flex_1()
                    .min_h_0()
                    .child(self.dms.clone())
                    .into_any_element(),
                (preview, _) => div()
                    .id("workspace-scroll")
                    .flex_1()
                    .min_h_0()
                    .overflow_y_scroll()
                    .when(self.releases.read(cx).is_open(), |body| {
                        body.overflow_x_scroll()
                    })
                    .track_scroll(&self.scroll)
                    .child(match preview {
                        Some(preview) => self
                            .preview_detail(preview, theme, window, cx)
                            .into_any_element(),
                        None if selected == Destination::Ops => {
                            self.ops(theme, cx).into_any_element()
                        }
                        None => self.profile(theme, window, cx).into_any_element(),
                    })
                    .into_any_element(),
            })
    }
}

impl Render for Workspace {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = Theme::for_appearance(window.appearance(), cx);
        div()
            .flex()
            .flex_col()
            .size_full()
            .on_key_down(cx.listener(|this, event: &gpui::KeyDownEvent, window, cx| {
                if event.keystroke.key == "escape" && this.switcher_open {
                    this.switcher_open = false;
                    window.focus(&this.switcher_focus, cx);
                    cx.stop_propagation();
                    cx.notify();
                }
            }))
            .bg(theme.background)
            .text_color(theme.text)
            .text_sm()
            .child(
                div()
                    .flex()
                    .flex_1()
                    .min_h_0()
                    .w_full()
                    .child(self.sidebar(theme, window, cx))
                    .child(self.content(theme, window, cx)),
            )
    }
}
