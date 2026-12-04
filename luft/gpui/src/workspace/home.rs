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
        self.data = None;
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
                this.data = result
                    .ok()
                    .and_then(|data| home::present(&data, now()).ok());
                this.failed = this.data.is_none();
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
        let compact = window.viewport_size().width < px(600.);
        let mut body = div()
            .id("home")
            .w_full()
            .max_w(px(780.))
            .px(if compact { px(24.) } else { px(48.) })
            .py_8()
            .flex()
            .flex_col()
            .gap_6()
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
                    .flex_col()
                    .gap_2()
                    .child(
                        div()
                            .text_size(px(34.))
                            .font_weight(FontWeight::SEMIBOLD)
                            .child(gpui::text!("Your briefing")),
                    )
                    .child(
                        div()
                            .text_sm()
                            .text_color(theme.text_muted)
                            .child(gpui::text!("A little context. A clear next step.")),
                    ),
            )
            .child(
                div()
                    .flex()
                    .items_center()
                    .flex_wrap()
                    .gap_2()
                    .text_xs()
                    .text_color(theme.text_muted)
                    .child(gpui::text!(
                        self.data
                            .as_ref()
                            .and_then(|data| data["snapshot"]["generated_at"].as_str())
                            .map(|time| format!("Updated {time}"))
                            .unwrap_or_else(|| "Your threads, in perspective".into())
                    ))
                    .child(
                        Button::new("refresh-home", "Refresh", Variant::Ghost)
                            .enabled(!self.busy)
                            .render(Some(&self.scroll), window, cx, |this, _, cx| {
                                this.request(true, cx)
                            }),
                    ),
            );
        if let Some(data) = &self.data {
            if data["reason"] == "sign_in_required" {
                body = body.child(gpui::text!("Sign out and sign in again to load Home."));
            } else if data["status"] == "unavailable" {
                body = body.child(gpui::text!("Home is unavailable. You may need to connect your ChatGPT subscription in Profile."));
            } else {
                if data["status"] == "refreshing" {
                    body = body.child(
                        div()
                            .text_sm()
                            .text_color(theme.text_muted)
                            .child(gpui::text!("Updating your briefing…")),
                    );
                }
                if let Some(snapshot) = data.get("snapshot").filter(|v| !v.is_null()) {
                    let briefing = &snapshot["briefing"];
                    if !briefing["lead"].is_null() {
                        let row = &briefing["lead"];
                        body = body.child(
                            div()
                                .flex()
                                .flex_col()
                                .gap_4()
                                .border_l_2()
                                .border_color(theme.accent)
                                .pl_5()
                                .py_2()
                                .child(
                                    div()
                                        .text_sm()
                                        .text_color(theme.text_muted)
                                        .child(gpui::text!("Needs you")),
                                )
                                .child(
                                    div()
                                        .text_size(px(if compact { 25. } else { 30. }))
                                        .font_weight(FontWeight::MEDIUM)
                                        .child(gpui::text!(
                                            row["title"].as_str().unwrap_or_default().to_owned()
                                        )),
                                )
                                .child(div().text_base().text_color(theme.text_muted).child(
                                    gpui::text!(
                                        row["summary"].as_str().unwrap_or_default().to_owned()
                                    ),
                                ))
                                .child(div().flex().child(self.thread_action(
                                    row,
                                    0,
                                    "Open thread".into(),
                                    Variant::Secondary,
                                    window,
                                    cx,
                                ))),
                        );
                    }
                    let mut index = 1;
                    for (key, heading) in [("asks", "Also needs you"), ("updates", "Worth knowing")]
                    {
                        let rows = briefing[key].as_array().cloned().unwrap_or_default();
                        if rows.is_empty() {
                            continue;
                        }
                        let mut section = div()
                            .flex()
                            .flex_col()
                            .gap_3()
                            .pt_5()
                            .border_t_1()
                            .border_color(theme.border)
                            .child(
                                div()
                                    .text_sm()
                                    .font_weight(FontWeight::MEDIUM)
                                    .text_color(theme.text_muted)
                                    .child(gpui::text!(heading)),
                            );
                        for row in rows {
                            section = section.child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .gap_1()
                                    .child(
                                        self.thread_action(
                                            &row,
                                            index,
                                            row["title"].as_str().unwrap_or_default().to_owned(),
                                            Variant::Ghost,
                                            window,
                                            cx,
                                        )
                                        .px_0()
                                        .h_auto()
                                        .py_1()
                                        .when(key == "asks", |button| {
                                            button.font_weight(FontWeight::MEDIUM)
                                        }),
                                    )
                                    .child(div().text_sm().text_color(theme.text_muted).child(
                                        gpui::text!(
                                            row["summary"].as_str().unwrap_or_default().to_owned()
                                        ),
                                    )),
                            );
                            index += 1;
                        }
                        body = body.child(section);
                    }
                    if snapshot["items"]
                        .as_array()
                        .is_none_or(|rows| rows.is_empty())
                    {
                        body = body.child(div().py_6().flex().flex_col().gap_3()
                            .child(div().text_xl().child(gpui::text!("A quiet moment")))
                            .child(div().text_sm().text_color(theme.text_muted).child(gpui::text!(
                                "No highlights in this snapshot. Your threads may still need attention."
                            ))));
                    }
                } else {
                    body = body.child(gpui::text!(
                        "Your Home is being prepared. Check back shortly."
                    ));
                }
            }
        } else {
            body = body.child(gpui::text!(if self.failed {
                "Home needs a connection. Refresh to try again."
            } else {
                "Loading Home…"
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
                panel.data = Some(serde_json::json!({"status":if state == "refreshing" {"refreshing"} else if state == "unavailable" {"unavailable"} else {"ready"},"snapshot":{"generated_at":"Simulated just now","items":rows,"briefing":briefing}}));
            }
            panel.failed = state == "failed";
            panel
        })).expect("open Home preview");
        cx.activate(true);
    });
}
