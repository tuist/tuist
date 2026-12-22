//! The organization's plugins, listed under the sidebar's sections.
use super::prompts::Guarded;
use crate::theme::{SIDEBAR_FONT_SIZE, Theme};
use gpui::{
    Context, FontWeight, IntoElement, SharedString, Subscription, Task, Window, div, prelude::*,
    svg,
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
            self.follow(cx);
            cx.notify();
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

    /// Nothing to open yet, so the rows are plain text and not controls.
    pub(super) fn sidebar(&self, theme: Theme) -> Option<impl IntoElement + use<>> {
        sidebar(&self.list, theme)
    }
}

fn sidebar(list: &Value, theme: Theme) -> Option<impl IntoElement + use<>> {
    let rows = list["plugins"].as_array().filter(|rows| !rows.is_empty())?;
    Some(
        div()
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
            )
            .children(rows.iter().enumerate().map(|(index, plugin)| {
                let name =
                    SharedString::from(plugin["name"].as_str().unwrap_or_default().to_owned());
                let icon = plugin["icon"].as_str().unwrap_or(plugins::ICONS[0]);
                div()
                    .id(("plugin", index))
                    .role(gpui::Role::ListItem)
                    .aria_label(name.clone())
                    .flex()
                    .items_center()
                    .gap_2()
                    .h_7()
                    .flex_none()
                    .px_1p5()
                    .text_size(SIDEBAR_FONT_SIZE)
                    .text_color(theme.text)
                    .child(
                        svg()
                            .path(format!("icons/plugins/{icon}.svg"))
                            .size_3p5()
                            .flex_none()
                            .text_color(theme.text_muted),
                    )
                    .child(div().min_w_0().flex_1().truncate().child(name))
            })),
    )
}
