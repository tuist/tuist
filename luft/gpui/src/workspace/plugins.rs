//! The organization's plugins, listed under the sidebar's sections, and the open one.
use super::{plugin_page::PluginPage, prompts::Guarded};
use crate::keyboard::KeyboardControl;
use crate::theme::{SIDEBAR_FONT_SIZE, Theme};
use gpui::{
    Context, Entity, FontWeight, IntoElement, ScrollHandle, SharedString, Subscription, Task,
    Window, div, prelude::*, svg,
};
use serde_json::Value;
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};
use tuist_app_core::plugins;
use tuist_session::Session;

pub(super) struct Plugins {
    session: Arc<Session>,
    handle: Option<String>,
    /// The last answer; a failed read keeps it.
    list: Value,
    /// Shows instead of the selected section until someone goes elsewhere.
    open: Option<Entity<PluginPage>>,
    active: bool,
    authorized: Arc<AtomicBool>,
    task: Option<Task<()>>,
    _activation: Subscription,
}

impl Drop for Plugins {
    fn drop(&mut self) {
        self.authorized.store(false, Ordering::SeqCst);
    }
}

impl Plugins {
    pub(super) fn new(
        session: Arc<Session>,
        handle: Option<String>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let mut this = Self {
            session,
            handle,
            list: Value::Null,
            open: None,
            active: window.is_window_active(),
            authorized: Arc::default(),
            task: None,
            _activation: cx.observe_window_activation(window, |this: &mut Self, window, cx| {
                this.active = window.is_window_active();
                this.follow(cx);
            }),
        };
        this.follow(cx);
        this
    }

    pub(super) fn set_account(&mut self, handle: Option<String>, cx: &mut Context<Self>) {
        if self.handle != handle {
            self.handle = handle;
            self.list = Value::Null;
            self.open = None;
            self.follow(cx);
            cx.notify();
        }
    }

    pub(super) fn page(&self) -> Option<Entity<PluginPage>> {
        self.open.clone()
    }

    pub(super) fn close(&mut self, cx: &mut Context<Self>) {
        if self.open.take().is_some() {
            cx.notify();
        }
    }

    fn show(
        &mut self,
        id: String,
        name: SharedString,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let Some(handle) = self.handle.clone() else {
            return;
        };
        let session = self.session.clone();
        self.open = Some(cx.new(|cx| PluginPage::new(session, handle, id, name, window, cx)));
        cx.notify();
    }

    /// Follows a rename of the open plugin, and closes it once it is deleted.
    fn settle(&mut self, cx: &mut Context<Self>) {
        let Some(open) = self.open.clone() else {
            return;
        };
        let found = self.list["plugins"]
            .as_array()
            .into_iter()
            .flatten()
            .find(|plugin| plugin["id"] == open.read(cx).id());
        match found.and_then(|plugin| plugin["name"].as_str()) {
            Some(name) => {
                let name = SharedString::from(name.to_owned());
                open.update(cx, |page, cx| page.rename(name, cx));
            }
            None => self.open = None,
        }
    }

    /// Rereads the list while the window is active, as often as the core asks.
    fn follow(&mut self, cx: &mut Context<Self>) {
        self.authorized.store(false, Ordering::SeqCst);
        self.task = None;
        let Some(handle) = self.handle.clone().filter(|_| self.active) else {
            return;
        };
        let authorized = Arc::new(AtomicBool::new(true));
        self.authorized = authorized.clone();
        let session = self.session.clone();
        self.task = Some(cx.spawn(async move |this, cx| {
            loop {
                let (session, handle, authorized) =
                    (session.clone(), handle.clone(), authorized.clone());
                let result = cx
                    .background_executor()
                    .spawn(async move {
                        plugins::call(
                            session.server(),
                            &handle,
                            &mut Guarded {
                                session: &session,
                                authorized: &authorized,
                            },
                        )
                    })
                    .await;
                let updated = this.update(cx, |this, cx| {
                    if let Ok(list) = result
                        && this.list != list
                    {
                        this.list = list;
                        this.settle(cx);
                        cx.notify();
                    }
                    this.list["refresh_after_seconds"].as_u64().unwrap_or(15)
                });
                let Ok(delay) = updated else {
                    return;
                };
                cx.background_executor()
                    .timer(Duration::from_secs(delay))
                    .await;
            }
        }));
    }

    pub(super) fn sidebar(
        &mut self,
        scroll: &ScrollHandle,
        theme: Theme,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Option<impl IntoElement + use<>> {
        let rows = self.list["plugins"]
            .as_array()
            .filter(|rows| !rows.is_empty())?
            .clone();
        let open = self.open.as_ref().map(|page| page.read(cx).id().to_owned());
        let mut list = div()
            .id("sidebar-plugins")
            .debug_selector(|| "sidebar-plugins".into())
            .flex()
            .flex_col()
            .flex_none()
            .child(
                div()
                    .id("sidebar-plugins-heading")
                    .role(gpui::Role::Heading)
                    .aria_level(2)
                    .mt_3()
                    .h_7()
                    .flex()
                    .items_center()
                    .px_1p5()
                    .text_size(SIDEBAR_FONT_SIZE)
                    .text_color(theme.text_muted)
                    .font_weight(FontWeight::MEDIUM)
                    .child(gpui::text!("Plugins")),
            );
        for plugin in rows {
            let id = plugin["id"].as_str().unwrap_or_default().to_owned();
            let name = SharedString::from(plugin["name"].as_str().unwrap_or_default().to_owned());
            let icon = plugin["icon"].as_str().unwrap_or(plugins::ICONS[0]);
            let selected = open.as_ref() == Some(&id);
            let selector = format!("plugin-{id}");
            list = list.child(
                div()
                    .id(SharedString::from(selector.clone()))
                    .debug_selector(move || selector.clone())
                    .flex()
                    .items_center()
                    .gap_2()
                    .h_7()
                    .flex_none()
                    .px_1p5()
                    .rounded_sm()
                    .cursor_default()
                    .text_size(SIDEBAR_FONT_SIZE)
                    .text_color(theme.text)
                    .when(selected, |row| {
                        row.bg(theme.accent.opacity(0.08))
                            .font_weight(FontWeight::MEDIUM)
                    })
                    .when(!selected, |row| row.hover(|row| row.bg(theme.row_hover)))
                    .keyboard_control(name.clone(), theme, Some(scroll), window, cx)
                    .when(selected, |row| row.aria_description("Current section"))
                    .child(
                        svg()
                            .path(format!("icons/plugins/{icon}.svg"))
                            .size_3p5()
                            .flex_none()
                            .text_color(if selected {
                                theme.accent
                            } else {
                                theme.text_muted
                            }),
                    )
                    .child(div().min_w_0().flex_1().truncate().child(name.clone()))
                    .on_click(cx.listener(move |this, _, window, cx| {
                        this.show(id.clone(), name.clone(), window, cx)
                    })),
            );
        }
        Some(list)
    }
}
