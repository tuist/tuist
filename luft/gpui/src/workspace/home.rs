use super::prompts::Guarded;
use crate::{
    components::{Button, Variant},
    theme::Theme,
};
use gpui::{
    Context, Entity, FontWeight, IntoElement, Render, ScrollHandle, Subscription, Task, Window,
    div, prelude::*, px,
};
use serde_json::Value;
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use tuist_app_core::home;
use tuist_navigation::{Navigation, Route};
use tuist_session::Session;

pub struct HomePanel {
    session: Option<Arc<Session>>,
    handle: Option<String>,
    navigation: Entity<Navigation>,
    data: Option<Value>,
    failed: bool,
    busy: bool,
    visible: bool,
    authorized: Arc<AtomicBool>,
    scroll: ScrollHandle,
    task: Option<Task<()>>,
    poll: Option<Task<()>>,
    activation: Subscription,
}

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}

impl Drop for HomePanel {
    fn drop(&mut self) {
        self.authorized.store(false, Ordering::SeqCst);
    }
}

impl HomePanel {
    pub fn new(
        session: Arc<Session>,
        handle: Option<String>,
        navigation: Entity<Navigation>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        Self::build(Some(session), handle, navigation, window, cx)
    }

    fn build(
        session: Option<Arc<Session>>,
        handle: Option<String>,
        navigation: Entity<Navigation>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        Self {
            session,
            handle,
            navigation,
            data: None,
            failed: false,
            busy: false,
            visible: false,
            authorized: Arc::new(AtomicBool::new(true)),
            scroll: ScrollHandle::new(),
            task: None,
            poll: None,
            activation: cx.observe_window_activation(window, |this: &mut Self, window, cx| {
                this.set_visible(
                    window.is_window_active()
                        && this.navigation.read(cx).tab == tuist_navigation::Tab::Home,
                    cx,
                );
            }),
        }
    }

    pub fn set_account(&mut self, handle: Option<String>, cx: &mut Context<Self>) {
        if self.handle == handle {
            return;
        }
        let visible = self.visible;
        self.set_visible(false, cx);
        self.handle = handle;
        self.data = None;
        self.set_visible(visible, cx);
    }

    pub fn set_visible(&mut self, visible: bool, cx: &mut Context<Self>) {
        if self.session.is_none() {
            return;
        }
        if self.visible == visible {
            return;
        }
        self.visible = visible;
        self.authorized.store(false, Ordering::SeqCst);
        self.authorized = Arc::new(AtomicBool::new(visible));
        self.task = None;
        self.poll = None;
        self.busy = false;
        if visible {
            self.request(false, cx);
            self.poll = Some(cx.spawn(async move |this, cx| {
                loop {
                    cx.background_executor().timer(Duration::from_secs(1)).await;
                    if this
                        .update(cx, |this, cx| {
                            if let Some(data) = &this.data {
                                this.data = home::present(data, now()).ok();
                            }
                            cx.notify();
                        })
                        .is_err()
                    {
                        break;
                    }
                }
            }));
        }
        cx.notify();
    }

    fn request(&mut self, refresh: bool, cx: &mut Context<Self>) {
        if self.busy || !self.visible {
            return;
        }
        let Some(handle) = self.handle.clone() else {
            self.failed = true;
            cx.notify();
            return;
        };
        self.busy = true;
        let Some(session) = self.session.clone() else {
            return;
        };
        let authorized = self.authorized.clone();
        let current = authorized.clone();
        let work = cx.background_executor().spawn(async move {
            home::call(
                session.server(),
                &handle,
                refresh,
                now(),
                &mut Guarded {
                    session: &session,
                    authorized: &authorized,
                },
            )
        });
        self.task = Some(cx.spawn(async move |this, cx| {
            let result = work.await;
            let mut delay = 60;
            let _ = this.update(cx, |this, cx| {
                if !current.load(Ordering::SeqCst) {
                    return;
                }
                this.busy = false;
                // A failed request keeps showing the last briefing, marked stale.
                this.failed = result.is_err();
                this.data = home::merge(result, this.data.take(), now()).0.ok();
                delay = this
                    .data
                    .as_ref()
                    .and_then(|d| d["refresh_after_seconds"].as_u64())
                    .unwrap_or(60);
                cx.notify();
            });
            cx.background_executor()
                .timer(Duration::from_secs(delay))
                .await;
            let _ = this.update(cx, |this, cx| {
                if current.load(Ordering::SeqCst) {
                    this.request(false, cx);
                }
            });
        }));
        cx.notify();
    }
}

impl Render for HomePanel {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = Theme::for_appearance(window.appearance(), cx);
        let mut body = div()
            .id("home")
            .w_full()
            .max_w(px(780.))
            .px_6()
            .py_5()
            .flex()
            .flex_col()
            .gap_5()
            .text_sm()
            .line_height(gpui::relative(1.4))
            .text_color(theme.text)
            .when(self.session.is_none(), |body| {
                body.child(
                    div()
                        .text_xs()
                        .text_color(theme.text_muted)
                        .child(gpui::text!("Simulated Home — no connection or account")),
                )
            })
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(
                        div()
                            .text_base()
                            .font_weight(FontWeight::SEMIBOLD)
                            .child(gpui::text!("Needs your attention")),
                    )
                    .when(
                        self.data.as_ref().is_some_and(|data| {
                            data["status"] == "refreshing" && !data["snapshot"].is_null()
                        }),
                        |row| {
                            row.child(
                                div()
                                    .text_xs()
                                    .text_color(theme.text_muted)
                                    .child(gpui::text!("Updating…")),
                            )
                        },
                    )
                    .when(self.failed, |row| {
                        row.child(
                            Button::new("retry-home", "Retry", Variant::Ghost)
                                .enabled(!self.busy)
                                .render(Some(&self.scroll), window, cx, |this, _, cx| {
                                    this.request(true, cx)
                                }),
                        )
                    }),
            );
        if let Some(data) = &self.data {
            if data["reason"] == "sign_in_required" {
                body = body.child(gpui::text!("Sign out and sign in again to load Home."));
            } else if data["status"] == "unavailable" {
                let reason = data["reason"].as_str();
                body = body.child(gpui::text!(match reason {
                    Some("chatgpt_not_connected") => "Home uses your ChatGPT subscription to prepare your briefing. Connect it in Profile.",
                    Some("chatgpt_reconnect") => "Your ChatGPT connection stopped working. Reconnect it in Profile to get your briefing.",
                    _ => "Your briefing couldn't be prepared. Luft will try again shortly.",
                }));
                if matches!(reason, Some("chatgpt_not_connected" | "chatgpt_reconnect")) {
                    body = body.child(div().child(self.profile_action(window, cx)));
                }
            } else {
                if let Some(snapshot) = data.get("snapshot").filter(|v| !v.is_null()) {
                    let briefing = &snapshot["briefing"];
                    let note = match data["reason"].as_str() {
                        Some("chatgpt_not_connected") => {
                            Some("Connect ChatGPT in Profile to update this briefing.")
                        }
                        Some("chatgpt_reconnect") => {
                            Some("Reconnect ChatGPT in Profile to update this briefing.")
                        }
                        Some("generation_failed") => {
                            Some("This briefing couldn't be updated. Luft will try again shortly.")
                        }
                        _ if data["stale"] == true && data["status"] != "refreshing" => Some(
                            "This briefing may be out of date. Luft will update it when it can.",
                        ),
                        _ => None,
                    };
                    if let Some(note) = note {
                        body = body.child(
                            div()
                                .text_xs()
                                .text_color(theme.text_muted)
                                .child(gpui::text!(note)),
                        );
                    }
                    if let Some(opener) = briefing["opener"].as_str() {
                        body = body.child(gpui::text!(opener.to_owned()));
                    }
                    let asks: Vec<_> = std::iter::once(&briefing["lead"])
                        .filter(|row| !row.is_null())
                        .chain(briefing["asks"].as_array().into_iter().flatten())
                        .collect();
                    if asks.is_empty() {
                        body = body.child(
                            div()
                                .flex()
                                .flex_col()
                                .gap_1()
                                .child(gpui::text!(if data["status"] == "refreshing" {
                                    "Checking for requests…"
                                } else {
                                    "No requests surfaced"
                                }))
                                .child(div().text_sm().text_color(theme.text_muted).child(
                                    gpui::text!(
                                        "Based on the recent thread conversations checked."
                                    ),
                                )),
                        );
                    }
                    let ask_count = asks.len();
                    for (rows, heading) in [
                        (asks, None),
                        (
                            briefing["updates"]
                                .as_array()
                                .into_iter()
                                .flatten()
                                .collect(),
                            Some("For your information"),
                        ),
                    ] {
                        if rows.is_empty() {
                            continue;
                        }
                        let mut section = div().flex().flex_col().gap_3().when_some(
                            heading,
                            |section, heading| {
                                section
                                    .pt_4()
                                    .border_t_1()
                                    .border_color(theme.border)
                                    .child(
                                        div()
                                            .text_sm()
                                            .font_weight(FontWeight::MEDIUM)
                                            .text_color(theme.text_muted)
                                            .child(gpui::text!(heading)),
                                    )
                            },
                        );
                        for (index, row) in rows.into_iter().enumerate() {
                            let lead_label = match row["lead_kind"].as_str() {
                                Some("decision") => Some("Review decision"),
                                Some("blocker") => Some("Unblock"),
                                _ => None,
                            };
                            section = section.child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .gap_1()
                                    .when_some(lead_label, |row, label| {
                                        row.child(
                                            div()
                                                .text_xs()
                                                .text_color(theme.text_muted)
                                                .child(gpui::text!(label)),
                                        )
                                    })
                                    .child(
                                        self.thread_action(
                                            row,
                                            index + if heading.is_some() { ask_count } else { 0 },
                                            row["title"].as_str().unwrap_or_default().to_owned(),
                                            Variant::Ghost,
                                            window,
                                            cx,
                                        )
                                        .px_0()
                                        .h_auto()
                                        .py_1()
                                        .when(heading.is_none(), |button| {
                                            button.font_weight(FontWeight::MEDIUM)
                                        }),
                                    )
                                    .child(div().text_sm().text_color(theme.text_muted).child(
                                        gpui::text!(
                                            row["summary"].as_str().unwrap_or_default().to_owned()
                                        ),
                                    )),
                            );
                        }
                        body = body.child(section);
                    }
                } else {
                    body = body.child(gpui::text!("Checking your conversations…"));
                }
            }
        } else {
            body = body.child(gpui::text!(if self.failed {
                "Couldn't load Home. Check your connection and retry."
            } else {
                "Checking your conversations…"
            }));
        }
        let _ = &self.activation;
        div()
            .size_full()
            .bg(theme.background)
            .flex()
            .flex_col()
            .min_h_0()
            .when(self.session.is_none(), |preview| {
                preview
                    .on_action(|_: &crate::keyboard::NextFocus, window, cx| {
                        window.focus_next(cx);
                    })
                    .on_action(|_: &crate::keyboard::PreviousFocus, window, cx| {
                        window.focus_prev(cx);
                    })
            })
            .child(
                div()
                    .id("home-scroll")
                    .flex_1()
                    .min_h_0()
                    .overflow_y_scroll()
                    .track_scroll(&self.scroll)
                    .flex()
                    .flex_col()
                    .items_center()
                    .child(body),
            )
    }
}

impl HomePanel {
    fn profile_action(
        &self,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> gpui::Stateful<gpui::Div> {
        Button::new("home-profile", "Open Profile", Variant::Primary).render(
            Some(&self.scroll),
            window,
            cx,
            |this, _, cx| {
                if let Ok(link) = tuist_app_core::navigation::Link::parse("/profile") {
                    this.navigation.update(cx, |nav, cx| {
                        nav.navigate(Route::Luft(link.destination));
                        cx.notify();
                    });
                }
            },
        )
    }

    fn thread_action(
        &self,
        row: &Value,
        index: usize,
        label: String,
        variant: Variant,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> gpui::Stateful<gpui::Div> {
        let path = row["path"].as_str().unwrap_or_default().to_owned();
        Button::new(("home-thread", index), label, variant).render(
            Some(&self.scroll),
            window,
            cx,
            move |this, _, cx| {
                if let Ok(link) = tuist_app_core::navigation::Link::parse(&path) {
                    this.navigation.update(cx, |nav, cx| {
                        nav.navigate(Route::Luft(link.destination));
                        cx.notify();
                    });
                }
            },
        )
    }
}

/// A real GPUI Home surface with simulated data, no session, files or requests.
pub fn run_preview(state: String) {
    gpui_platform::application().with_assets(crate::assets::Assets).run(move |cx: &mut gpui::App| {
        crate::theme::init(cx);
        crate::keyboard::init(cx);
        cx.on_window_closed(|cx, _| { if cx.windows().is_empty() { cx.quit(); } }).detach();
        let bounds = gpui::Bounds::centered(None, gpui::size(gpui::px(900.), gpui::px(650.)), cx);
        cx.open_window(gpui::WindowOptions {
            window_bounds: Some(gpui::WindowBounds::Windowed(bounds)),
            titlebar: Some(gpui::TitlebarOptions { title: Some("Luft · Home preview".into()), ..Default::default() }),
            ..Default::default()
        }, |window, cx| cx.new(|cx| {
            let navigation = cx.new(|_| Navigation::default());
            let mut panel = HomePanel::build(None, None, navigation, window, cx);
            if state != "loading" && state != "failed" {
                let mut rows = serde_json::json!([
                    {"title":"Release review is waiting for you","summary":"The build is ready. Your review is needed before the release can move forward.","reason":"mention","priority":"needs_you","path":"/threads/00000000-0000-0000-0000-000000000001"},
                    {"title":"A second look at the onboarding copy","summary":"Maya shared a shorter introduction and asked for your take on the first-run experience.","reason":"mention","priority":"needs_you","path":"/threads/00000000-0000-0000-0000-000000000003"},
                    {"title":"Cache rollout update","summary":"The team has narrowed down the remaining validation work in the conversation you joined.","reason":"participation","priority":"worth_knowing","path":"/threads/00000000-0000-0000-0000-000000000002"}
                ]);
                if state == "empty" { rows = serde_json::json!([]); }
                let briefing = home::briefing(rows.as_array().unwrap());
                panel.data = Some(serde_json::json!({"status":if state == "refreshing" {"refreshing"} else if state == "unavailable" || state == "not_connected" {"unavailable"} else {"ready"},"snapshot":{"generated_at":"Simulated just now","items":rows,"briefing":briefing}}));
                if let Some(data) = panel.data.as_mut() {
                    match state.as_str() {
                        "not_connected" => data["reason"] = "chatgpt_not_connected".into(),
                        "stale" => data["stale"] = true.into(),
                        "reconnect" => data["reason"] = "chatgpt_reconnect".into(),
                        _ => {}
                    }
                }
            }
            panel.failed = state == "failed";
            panel
        })).expect("open Home preview");
        cx.activate(true);
    });
}

#[cfg(all(test, debug_assertions))]
mod tests {
    use super::*;
    use gpui::{KeyUpEvent, Keystroke, TestAppContext};

    #[gpui::test]
    fn keyboard_opens_requests_before_informational_updates(cx: &mut TestAppContext) {
        cx.update(crate::keyboard::init);
        let rows = serde_json::json!([
            {"title":"An update", "summary":"Background information", "priority":"worth_knowing", "path":"/threads/00000000-0000-0000-0000-000000000001"},
            {"title":"Review a change", "summary":"Your review is requested", "priority":"needs_you", "path":"/threads/00000000-0000-0000-0000-000000000002"},
            {"title":"Answer a question", "summary":"Your answer is requested", "priority":"needs_you", "path":"/threads/00000000-0000-0000-0000-000000000003"}
        ]);
        let (panel, cx) = cx.add_window_view(|window, cx| {
            let navigation = cx.new(|_| Navigation::default());
            let mut panel = HomePanel::build(None, None, navigation, window, cx);
            panel.data = Some(serde_json::json!({"status":"ready", "snapshot":{"briefing":home::briefing(rows.as_array().unwrap())}}));
            panel
        });
        cx.update(|window, _| window.activate_window());
        for expected in [
            "00000000-0000-0000-0000-000000000002",
            "00000000-0000-0000-0000-000000000003",
            "00000000-0000-0000-0000-000000000001",
        ] {
            cx.run_until_parked();
            cx.update(|window, cx| window.draw(cx).clear(cx));
            cx.update(|window, cx| window.focus_next(cx));
            cx.simulate_keystrokes("enter");
            cx.simulate_event(KeyUpEvent {
                keystroke: Keystroke::parse("enter").unwrap(),
            });
            panel.read_with(cx, |panel, cx| {
                assert_eq!(
                    panel.navigation.read(cx).luft.thread_id.as_deref(),
                    Some(expected)
                );
            });
        }
    }
}
