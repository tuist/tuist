use std::sync::Arc;

use gpui::{
    AnyView, Context, Entity, FocusHandle, IntoElement, Render, ScrollHandle, SharedString,
    Subscription, Task, Window, div, prelude::*,
};
use tuist_navigation::{Navigation, Route, Tab};
use tuist_session::{Accounts, SavedAccount, Session, Status};
use url::Url;

use crate::accounts::{AccountAction, AccountsPanel};
use crate::keyboard::KeyboardControl;
use crate::login::{LogIn, LoginEvent};
use crate::workspace::settings::{Pane, SettingsWindow};
use crate::workspace::{
    ShowDms, ShowHome, ShowLounges, ShowProfile, ShowThreads, Workspace, WorkspaceEvent,
};

mod command_palette;
mod titlebar;
pub use command_palette::ToggleCommandPalette;
pub use titlebar::{ShowSettings, ToggleAccountMenu, init};
// These tests locate controls with GPUI debug selectors, which GPUI records only
// with debug assertions, so the optimized release graph cannot run them.
#[cfg(all(test, debug_assertions))]
mod tests;

enum Operation {
    Accounts,
    Menu,
    Switch(SavedAccount),
    Connect(Url),
    SignOut,
    Sync,
}

enum Outcome {
    Accounts(Vec<SavedAccount>, Arc<Session>, Status, bool),
    Connect(Arc<Session>),
    Home(Arc<Session>, Result<Status, String>, bool),
}

/// Switches between the signed-out and signed-in screens. Features own their
/// state; this view only owns which one is shown.
pub struct Root {
    session: Arc<Session>,
    accounts: Accounts,
    navigation: Entity<Navigation>,
    screen: AnyView,
    status: Option<Status>,
    editing_accounts: bool,
    busy: bool,
    show_account_progress: bool,
    error: Option<SharedString>,
    task: Option<Task<()>>,
    menu: Option<Vec<SavedAccount>>,
    saved_accounts: Vec<SavedAccount>,
    menu_selected: usize,
    focus: FocusHandle,
    avatar_focus: FocusHandle,
    settings_focus: FocusHandle,
    menu_focus: FocusHandle,
    menu_previous_focus: Option<FocusHandle>,
    menu_scroll: ScrollHandle,
    palette: Option<Entity<command_palette::CommandPalette>>,
    palette_previous_focus: Option<FocusHandle>,
    palette_events: Option<Subscription>,
    settings_scroll: ScrollHandle,
    settings_open: bool,
    settings_window: Option<gpui::WindowHandle<SettingsWindow>>,
    github_window: Option<gpui::WindowHandle<LogIn>>,
    github_events: Option<Subscription>,
    _settings_release: Option<Subscription>,
    _screen_events: Subscription,
    _activation: Subscription,
    _theme: Subscription,
    _appearance: Subscription,
    _updates: Subscription,
}

impl Root {
    pub fn new(
        session: Arc<Session>,
        accounts: Accounts,
        status: Result<Status, String>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        // Other Tuist clients share the credentials, so a sign-in or sign-out
        // from the CLI or the macOS app shows up when the window is focused.
        let activation = cx.observe_window_activation(window, |this, window, cx| {
            if window.is_window_active() && !this.editing_accounts {
                this.perform(Operation::Sync, window, cx);
            }
            if let Ok(workspace) = this.screen.clone().downcast::<Workspace>() {
                workspace.update(cx, |_, cx| cx.notify());
            }
        });
        let navigation = cx.new(|_| Navigation::default());
        let (screen, status, events) =
            Self::screen_for(&session, &accounts, &navigation, status, window, cx);
        let focus = cx.focus_handle();
        window.focus(&focus, cx);
        let saved_accounts = match &status {
            Some(Status::SignedIn(account)) => vec![SavedAccount {
                server: session.server().to_string(),
                id: account.id.clone(),
                handle: account.handle.clone(),
                email: account.email.clone(),
                rejected: false,
            }],
            _ => Vec::new(),
        };
        Self {
            session,
            accounts,
            navigation,
            screen,
            status,
            editing_accounts: false,
            busy: false,
            show_account_progress: false,
            error: None,
            task: None,
            menu: None,
            saved_accounts,
            menu_selected: 0,
            focus,
            avatar_focus: cx.focus_handle().tab_stop(true),
            settings_focus: cx.focus_handle().tab_stop(true),
            menu_focus: cx.focus_handle(),
            menu_previous_focus: None,
            menu_scroll: ScrollHandle::new(),
            palette: None,
            palette_previous_focus: None,
            palette_events: None,
            settings_scroll: ScrollHandle::new(),
            settings_open: false,
            settings_window: None,
            github_window: None,
            github_events: None,
            _settings_release: None,
            _screen_events: events,
            _activation: activation,
            _theme: cx.observe_global::<crate::theme::ThemeState>(|_, cx| cx.notify()),
            _appearance: cx.observe_window_appearance(window, |_, _, cx| cx.notify()),
            _updates: cx.observe_global::<crate::updates::UpdateState>(|_, cx| cx.notify()),
        }
    }

    /// A destination shortcut: leaves the account menu or settings for the
    /// signed-in workspace's destination. Signed out, there is none.
    fn show(&mut self, destination: Tab, window: &mut Window, cx: &mut Context<Self>) {
        if self.busy || self.editing_accounts || !matches!(self.status, Some(Status::SignedIn(_))) {
            return;
        }
        if self.menu.is_some() {
            self.close_menu(window, cx);
        }
        if self.palette.is_some() {
            self.close_command_palette(window, cx);
        }
        self.settings_open = false;
        if let Ok(workspace) = self.screen.clone().downcast::<Workspace>() {
            workspace.update(cx, |workspace, cx| workspace.show(destination, window, cx));
        }
        cx.notify();
    }

    pub fn receive_urls(&mut self, urls: Vec<String>, window: &mut Window, cx: &mut Context<Self>) {
        for url in urls {
            if matches!(
                Route::parse(&url, self.session.server()),
                Ok(Route::Profile | Route::Luft(tuist_app_core::navigation::Destination::Profile))
            ) && matches!(self.status, Some(Status::SignedIn(_)))
                && !self.editing_accounts
            {
                self.open_settings(Pane::Account, window, cx);
                continue;
            }
            // An agent's link for a missing GitHub identity opens the Connect GitHub
            // window, where the person starts the browser sign-in themselves.
            if matches!(
                Route::parse(&url, self.session.server()),
                Ok(Route::Luft(
                    tuist_app_core::navigation::Destination::ConnectGitHub
                ))
            ) && matches!(self.status, Some(Status::SignedIn(_)))
                && !self.editing_accounts
            {
                self.connect_github(window, cx);
                continue;
            }
            if url.starts_with("luft://mcp-callback") {
                if let Ok(workspace) = self.screen.clone().downcast::<Workspace>() {
                    workspace.update(cx, |workspace, cx| workspace.complete_mcp_server(url, cx));
                }
                continue;
            }
            if Route::parse(&url, self.session.server()).is_err()
                && !url.starts_with(&format!(
                    "{}/luft/",
                    self.session.server().as_str().trim_end_matches('/')
                ))
                && Route::is_server_web_url(&url, self.session.server())
            {
                cx.open_url(&url);
                continue;
            }
            self.navigation.update(cx, |navigation, cx| {
                navigation.receive(&url, self.session.server());
                if matches!(self.status, Some(Status::SignedIn(_))) && !self.editing_accounts {
                    navigation.resume();
                }
                cx.notify();
            });
        }
        cx.notify();
    }

    fn perform(&mut self, operation: Operation, window: &mut Window, cx: &mut Context<Self>) {
        if self.busy {
            return;
        }
        if matches!(
            operation,
            Operation::Accounts | Operation::Switch(_) | Operation::Connect(_) | Operation::SignOut
        ) {
            if let Some(handle) = self.github_window.take() {
                let _ = handle.update(cx, |_, window, _| window.remove_window());
            }
            self.close_settings(cx);
        }
        let blocking = !matches!(operation, Operation::Menu);
        self.busy = blocking;
        self.show_account_progress = blocking && !matches!(operation, Operation::Sync);
        self.error = None;
        let previous_focus = window.focused(cx);
        let previous_screen = self.screen.entity_id();
        // Covered inputs must not keep receiving typing or button activation.
        if blocking {
            window.focus(&self.focus, cx);
        }
        let session = self.session.clone();
        let accounts = self.accounts.clone();
        let work = cx.background_executor().spawn(async move {
            let (session, reset) = match operation {
                Operation::Accounts | Operation::Menu => {
                    let menu = matches!(operation, Operation::Menu);
                    let saved = accounts.list(session.server())?;
                    let session = Arc::new(accounts.current_session(session.server().clone())?);
                    let status = session.status()?;
                    return Ok(Outcome::Accounts(saved, session, status, menu));
                }
                Operation::Connect(server) => {
                    return accounts
                        .connect(session.server(), server)
                        .map(|session| Outcome::Connect(Arc::new(session)));
                }
                Operation::Switch(target) => (accounts.switch(session.server(), &target)?, true),
                Operation::SignOut => {
                    accounts.sign_out(&session)?;
                    (accounts.current_session(session.server().clone())?, true)
                }
                Operation::Sync => {
                    accounts.preserve(session.server())?;
                    (accounts.current_session(session.server().clone())?, false)
                }
            };
            let status = session.status().map_err(|error| error.to_string());
            Ok(Outcome::Home(Arc::new(session), status, reset))
        });
        self.task = Some(cx.spawn_in(window, async move |this, cx| {
            let result = work.await;
            let _ = this.update_in(cx, |this, window, cx| {
                this.busy = false;
                this.show_account_progress = false;
                match result {
                    Ok(Outcome::Accounts(accounts, session, status, menu)) => {
                        this.saved_accounts = accounts.clone();
                        if this.status.as_ref() != Some(&status) {
                            this.reset_navigation(cx);
                            this.home(session.clone(), Ok(status.clone()), false, window, cx);
                        }
                        this.session = session;
                        this.status = Some(status);
                        if menu {
                            // Keep an open menu's geometry and selection stable.
                            // Refreshed metadata is used the next time it opens;
                            // completion never reopens a dismissed menu.
                            cx.notify();
                            return;
                        }
                        let id = match &this.status {
                            Some(Status::SignedIn(account)) => Some(account.id.clone()),
                            _ => None,
                        };
                        let server = this.session.server().to_string();
                        let panel =
                            cx.new(|cx| AccountsPanel::new(accounts, server, id, window, cx));
                        this._screen_events = cx.subscribe_in(
                            &panel,
                            window,
                            |this, _, event, window, cx| match event {
                                AccountAction::Select(account) => {
                                    this.perform(Operation::Switch(account.clone()), window, cx)
                                }
                                AccountAction::Connect(server) => {
                                    this.perform(Operation::Connect(server.clone()), window, cx)
                                }
                                AccountAction::Close => {
                                    this.perform(Operation::Sync, window, cx);
                                }
                            },
                        );
                        this.screen = panel.into();
                        this.editing_accounts = true;
                    }
                    Ok(Outcome::Connect(session)) => {
                        this.editing_accounts = true;
                        let (screen, _, events) =
                            Self::log_in(&session, &this.accounts, None, window, cx);
                        this.screen = screen;
                        this._screen_events = events;
                    }
                    Ok(Outcome::Home(session, status, reset)) => {
                        // A focus refresh must also notice a CLI/macOS account change,
                        // not just the transition between signed in and signed out.
                        let changed = this.status.as_ref() != status.as_ref().ok();
                        if reset || changed || this.editing_accounts {
                            let reset = reset
                                || changed && matches!(this.status, Some(Status::SignedIn(_)));
                            this.home(session, status, reset, window, cx);
                        }
                    }
                    Err(error) => this.error = Some(error.to_string().into()),
                }
                if this.screen.entity_id() == previous_screen
                    && this.focus.is_focused(window)
                    && let Some(focus) = previous_focus
                {
                    window.focus(&focus, cx);
                }
                cx.notify();
            });
        }));
        cx.notify();
    }

    fn home(
        &mut self,
        session: Arc<Session>,
        status: Result<Status, String>,
        reset: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.close_settings(cx);
        if self.palette.is_some() {
            self.close_command_palette(window, cx);
        }
        if reset {
            self.reset_navigation(cx);
        }
        let (screen, status, events) = Self::screen_for(
            &session,
            &self.accounts,
            &self.navigation,
            status,
            window,
            cx,
        );
        self.session = session;
        self.screen = screen;
        self.status = status;
        self._screen_events = events;
        self.editing_accounts = false;
        self.menu = None;
        self.settings_open = false;
        if matches!(self.status, Some(Status::SignedIn(_))) {
            window.focus(&self.avatar_focus, cx);
            if self.navigation.read(cx).tab == Tab::Profile {
                self.navigation.update(cx, |navigation, cx| {
                    navigation.select(Tab::Home);
                    cx.notify();
                });
                self.open_settings(Pane::Account, window, cx);
            }
        }
        cx.notify();
    }

    fn reset_navigation(&mut self, cx: &mut Context<Self>) {
        self.navigation.update(cx, |nav, cx| {
            // Pending routes were validated for the previous account/server.
            *nav = Navigation::default();
            cx.notify();
        });
    }

    fn screen_for(
        session: &Arc<Session>,
        accounts: &Accounts,
        navigation: &Entity<Navigation>,
        status: Result<Status, String>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> (AnyView, Option<Status>, Subscription) {
        match status {
            Ok(Status::SignedIn(account)) => {
                let server: SharedString = session
                    .server()
                    .as_str()
                    .trim_end_matches('/')
                    .to_owned()
                    .into();
                navigation.update(cx, |nav, cx| {
                    nav.resume();
                    cx.notify();
                });
                let view = cx.new(|cx| {
                    Workspace::new(
                        account.clone(),
                        server,
                        session.clone(),
                        navigation.clone(),
                        window,
                        cx,
                    )
                });
                let events =
                    cx.subscribe_in(&view, window, |this, _, event, window, cx| match event {
                        WorkspaceEvent::SignOut => this.perform(Operation::SignOut, window, cx),
                        WorkspaceEvent::Accounts => this.perform(Operation::Accounts, window, cx),
                        WorkspaceEvent::Settings(pane) => this.open_settings(*pane, window, cx),
                    });
                (view.into(), Some(Status::SignedIn(account)), events)
            }
            status => {
                let known = status.as_ref().ok().cloned();
                let error = match status {
                    Ok(Status::Rejected) => Some("Your session expired. Sign in again.".into()),
                    Err(error) => Some(error.into()),
                    _ => None,
                };
                let (view, _, events) = Self::log_in(session, accounts, error, window, cx);
                (view, known, events)
            }
        }
    }

    fn log_in(
        session: &Arc<Session>,
        accounts: &Accounts,
        error: Option<SharedString>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> (AnyView, Option<Status>, Subscription) {
        let view = cx.new(|cx| LogIn::new(session.clone(), accounts.clone(), error, window, cx));
        let events = cx.subscribe_in(&view, window, |this, _, event: &LoginEvent, window, cx| {
            match event {
                LoginEvent::SignedIn(session) => {
                    // Status is local; schedule the read outside the UI thread.
                    this.session = session.clone();
                    if this.editing_accounts {
                        this.reset_navigation(cx);
                    }
                    this.perform(Operation::Sync, window, cx);
                }
                LoginEvent::Accounts => this.perform(Operation::Accounts, window, cx),
                // Only the Connect GitHub window, which the title bar owns, sends this.
                LoginEvent::GitHubConnected => {}
            }
        });
        (view.into(), None, events)
    }
}

impl Render for Root {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = crate::theme::Theme::for_appearance(window.appearance(), cx);
        let obscured = self.busy || self.menu.is_some() || self.palette.is_some();
        div()
            .id("application")
            .role(gpui::Role::Pane)
            .aria_label("Luft")
            .track_focus(&self.focus)
            .flex()
            .flex_col()
            .size_full()
            .relative()
            .bg(theme.background)
            .text_color(theme.text)
            .text_sm()
            .line_height(gpui::relative(1.4))
            .on_action(cx.listener(|this, _: &ToggleCommandPalette, window, cx| {
                this.toggle_command_palette(window, cx);
            }))
            .on_action(cx.listener(|this, _: &ToggleAccountMenu, window, cx| {
                this.toggle_account_menu(window, cx);
            }))
            .on_action(cx.listener(|this, _: &ShowSettings, window, cx| {
                this.open_settings(Pane::App, window, cx);
            }))
            .on_action(cx.listener(|this, _: &ShowThreads, window, cx| {
                this.show(Tab::Threads, window, cx);
            }))
            .on_action(cx.listener(|this, _: &ShowHome, window, cx| {
                this.show(Tab::Home, window, cx);
            }))
            .on_action(cx.listener(|this, _: &ShowLounges, window, cx| {
                this.show(Tab::Lounges, window, cx);
            }))
            .on_action(cx.listener(|this, _: &ShowDms, window, cx| {
                this.show(Tab::Dms, window, cx);
            }))
            .on_action(cx.listener(|this, _: &ShowProfile, window, cx| {
                this.show(Tab::Profile, window, cx);
            }))
            .on_action(
                cx.listener(|this, _: &crate::keyboard::NextFocus, window, cx| {
                    if !this.busy {
                        if this.menu.is_some() {
                            this.close_menu(window, cx);
                        }
                        window.focus_next(cx);
                    }
                }),
            )
            .on_action(
                cx.listener(|this, _: &crate::keyboard::PreviousFocus, window, cx| {
                    if !this.busy {
                        if this.menu.is_some() {
                            this.close_menu(window, cx);
                        }
                        window.focus_prev(cx);
                    }
                }),
            )
            .on_key_down(cx.listener(|this, event: &gpui::KeyDownEvent, window, cx| {
                if event.keystroke.key == "escape" && this.settings_open && !this.busy {
                    this.settings_open = false;
                    window.focus(&this.avatar_focus, cx);
                    cx.stop_propagation();
                    cx.notify();
                }
            }))
            .child(self.title_bar(theme, window, cx))
            .child(
                div()
                    .id("application-content")
                    .role(gpui::Role::Pane)
                    .a11y_synthetic_children(move |tree| {
                        if obscured {
                            tree.parent_node().set_hidden();
                        }
                    })
                    .flex_1()
                    .min_h_0()
                    .overflow_hidden()
                    .child(if self.settings_open {
                        self.settings(theme, window, cx).into_any_element()
                    } else {
                        self.screen.clone().into_any_element()
                    }),
            )
            .child(
                div()
                    .id("application-status")
                    .role(gpui::Role::Status)
                    .a11y_synthetic_children(move |tree| {
                        tree.parent_node().set_live(gpui::accesskit::Live::Polite);
                        if obscured {
                            tree.parent_node().set_hidden();
                        }
                    })
                    .flex_none()
                    .flex()
                    .items_center()
                    .justify_between()
                    .h(gpui::px(24.))
                    .px_3()
                    .border_t_1()
                    .border_color(theme.border)
                    .bg(theme.sidebar)
                    .text_xs()
                    .text_color(theme.text_muted)
                    .child(gpui::text!(concat!("Luft ", env!("CARGO_PKG_VERSION"))))
                    .when(
                        !matches!(self.status, Some(Status::SignedIn(_))),
                        |status| {
                            status.child(
                                div()
                                    .id("check-for-updates")
                                    .cursor_pointer()
                                    .text_color(theme.accent)
                                    .keyboard_control(
                                        crate::updates::button_label(cx),
                                        theme,
                                        None,
                                        window,
                                        cx,
                                    )
                                    .child(crate::updates::button_label(cx))
                                    .on_click(cx.listener(|_, _, _, cx| {
                                        cx.dispatch_action(&crate::updates::CheckForUpdates);
                                    })),
                            )
                        },
                    ),
            )
            .when(self.show_account_progress, |column| {
                column.child(
                    crate::accessibility::announcement(
                        "account-operation",
                        "Updating accounts…",
                        false,
                    )
                    .absolute()
                    .inset_0()
                    .occlude()
                    .bg(theme.background.opacity(0.8))
                    .flex()
                    .items_center()
                    .justify_center()
                    .text_color(theme.text_muted),
                )
            })
            .when_some(self.error.clone(), |column, error| {
                column.child(
                    crate::accessibility::announcement("account-error", error, true)
                        .px_4()
                        .py_2()
                        .bg(theme.sidebar)
                        .text_sm()
                        .text_color(theme.error),
                )
            })
            .when_some(self.navigation.read(cx).error, |column, error| {
                column.child(
                    div()
                        .flex()
                        .justify_between()
                        .px_4()
                        .py_2()
                        .bg(theme.sidebar)
                        .text_color(theme.error)
                        .text_sm()
                        .child(crate::accessibility::announcement(
                            "link-error",
                            error.to_string(),
                            true,
                        ))
                        .child(
                            div()
                                .id("dismiss-link-error")
                                .cursor_pointer()
                                .keyboard_control("Dismiss link error", theme, None, window, cx)
                                .child("Dismiss")
                                .on_click(cx.listener(|this, _, _, cx| {
                                    this.navigation.update(cx, |nav, cx| {
                                        nav.error = None;
                                        cx.notify();
                                    });
                                    cx.notify();
                                })),
                        ),
                )
            })
            .when(self.menu.is_some(), |column| {
                column.child(self.account_menu(theme, window, cx))
            })
            .when_some(self.palette.clone(), |column, palette| {
                column.child(palette)
            })
    }
}
