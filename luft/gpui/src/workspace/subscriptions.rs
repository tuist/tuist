use std::sync::Arc;
use std::time::Duration;

use gpui::{
    Context, Entity, Focusable, FontWeight, IntoElement, Render, SharedString, Subscription, Task,
    Window, div, prelude::*, px,
};
use serde_json::{Value, json};
use tuist_app_core::{AI_SUBSCRIPTIONS, ai_subscriptions, model_routing};
use tuist_session::Session;

use super::threads::Http;
use crate::components::{Button, Variant};
use crate::input::{Submitted, TextInput};
use crate::theme::Theme;

/// A pending ChatGPT device sign-in.
struct Login {
    id: String,
    code: SharedString,
    url: String,
    interval: u64,
    failed: bool,
}

/// Profile's AI subscriptions, which threads run on: the connected ones, each
/// with the session it is, then the types not connected yet. While Profile shows in
/// the active window it follows the `ai_subscriptions` live socket, so a
/// subscription connected on another device or on Tuist shows at once.
pub struct SubscriptionsPanel {
    session: Arc<Session>,
    /// The connected subscriptions.
    list: Option<Vec<Value>>,
    /// The subscription types that can still be added.
    available: Vec<String>,
    unavailable: bool,
    error: Option<SharedString>,
    /// A connect or disconnect is in flight.
    busy: bool,
    /// Connecting Claude: the instructions and the paste button show.
    claude: bool,
    login: Option<Login>,
    /// The subscription being renamed, with the field its name is edited in.
    renaming: Option<String>,
    name: Entity<TextInput>,
    /// Model routing as `model_routing` shapes it; None until loaded or when
    /// the server doesn't offer it.
    routing: Option<Value>,
    /// The route whose choices show.
    route: Option<String>,
    visible: bool,
    active: bool,
    live: Option<Task<()>>,
    load: Option<Task<()>>,
    change: Option<Task<()>>,
    poll: Option<Task<()>>,
    _activation: Subscription,
    _named: Subscription,
}

impl SubscriptionsPanel {
    pub fn new(session: Arc<Session>, window: &mut Window, cx: &mut Context<Self>) -> Self {
        let name = cx.new(|cx| TextInput::named("Subscription name", "Name", cx));
        let named = cx.subscribe(&name, |this, _, _: &Submitted, cx| this.rename(cx));
        Self {
            session,
            list: None,
            available: Vec::new(),
            unavailable: false,
            error: None,
            busy: false,
            claude: false,
            login: None,
            renaming: None,
            name,
            routing: None,
            route: None,
            visible: false,
            active: window.is_window_active(),
            live: None,
            load: None,
            change: None,
            poll: None,
            // Changes made while away show when the socket joins again.
            _activation: cx.observe_window_activation(window, |this, window, cx| {
                this.active = window.is_window_active();
                this.sync(cx);
            }),
            _named: named,
        }
    }

    pub fn bind_window(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.active = window.is_window_active();
        self._activation = cx.observe_window_activation(window, |this, window, cx| {
            this.active = window.is_window_active();
            this.sync(cx);
        });
        self.sync(cx);
    }

    /// Whether Account settings shows; the socket stays open only then.
    pub fn set_visible(&mut self, visible: bool, cx: &mut Context<Self>) {
        self.visible = visible;
        self.sync(cx);
    }

    fn sync(&mut self, cx: &mut Context<Self>) {
        if !(self.visible && self.active) {
            // Dropping the task drops its socket, which closes the connection.
            self.live = None;
            return;
        }
        if self.live.is_some() {
            return;
        }
        // The socket also reloads when it joins; this covers a server without it.
        self.reload(cx);
        // The topic names no account: the subscriptions are the person's.
        self.live = Some(super::live::follow(
            self.session.clone(),
            String::new(),
            AI_SUBSCRIPTIONS,
            cx,
            |this, cx| {
                // A change in flight answers with the list anyway.
                if this.busy {
                    return false;
                }
                this.reload(cx);
                true
            },
        ));
    }

    /// Runs one core operation off the UI thread.
    fn run(
        &self,
        operation: &'static str,
        args: Value,
        cx: &mut Context<Self>,
    ) -> Task<Result<Value, &'static str>> {
        let session = self.session.clone();
        let call = if operation.contains("model_rout") {
            model_routing::call
        } else {
            ai_subscriptions::call
        };
        cx.background_executor().spawn(async move {
            call(
                session.server(),
                operation,
                &args,
                &mut Http { session: &session },
            )
        })
    }

    fn reload(&mut self, cx: &mut Context<Self>) {
        let work = self.run("ai_subscriptions", json!({}), cx);
        self.load = Some(cx.spawn(async move |this, cx| {
            let result = work.await;
            let _ = this.update(cx, |this, cx| {
                match result {
                    Ok(data) => this.show(&data),
                    Err(_) => this.unavailable = this.list.is_none(),
                }
                cx.notify();
            });
        }));
        // Routes pick from the subscriptions, so they reload together.
        self.reload_routing(cx);
    }

    fn reload_routing(&mut self, cx: &mut Context<Self>) {
        let routing = self.run("model_routing", json!({}), cx);
        cx.spawn(async move |this, cx| {
            if let Ok(data) = routing.await {
                let _ = this.update(cx, |this, cx| {
                    this.routing = Some(data);
                    cx.notify();
                });
            }
        })
        .detach();
    }

    fn show(&mut self, data: &Value) {
        if let Some(list) = data["subscriptions"].as_array() {
            self.list = Some(list.clone());
            self.available = data["available"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|item| item["provider"].as_str().map(str::to_owned))
                .collect();
            self.unavailable = false;
        }
    }

    /// Runs a connect or disconnect, then shows the list it answers with.
    fn change(&mut self, operation: &'static str, args: Value, cx: &mut Context<Self>) {
        self.busy = true;
        self.error = None;
        let work = self.run(operation, args, cx);
        self.change = Some(cx.spawn(async move |this, cx| {
            let result = work.await;
            let _ = this.update(cx, |this, cx| {
                this.busy = false;
                match result {
                    Ok(data) if data.get("routes").is_some() => this.routing = Some(data),
                    Ok(data) => {
                        this.show(&data);
                        this.claude = false;
                        this.renaming = None;
                        // Connecting or disconnecting a ChatGPT subscription
                        // shows or hides routing.
                        this.reload_routing(cx);
                    }
                    // The core's messages are fixed and carry no credentials.
                    Err(error) => this.error = Some(error.into()),
                }
                cx.notify();
            });
        }));
        cx.notify();
    }

    /// Sends the token `claude setup-token` printed, from the clipboard, so it
    /// is never typed into or shown on screen.
    fn paste_claude_token(&mut self, cx: &mut Context<Self>) {
        let token = cx
            .read_from_clipboard()
            .and_then(|item| item.text())
            .filter(|text| !text.trim().is_empty());
        match token {
            Some(token) => self.change("connect_claude", json!({"token": token}), cx),
            None => {
                self.error =
                    Some("Copy the token claude setup-token prints, then try again.".into());
                cx.notify();
            }
        }
    }

    fn start_chatgpt(&mut self, cx: &mut Context<Self>) {
        self.busy = true;
        self.error = None;
        let work = self.run("start_chatgpt_login", json!({}), cx);
        self.change = Some(cx.spawn(async move |this, cx| {
            let result = work.await;
            let _ = this.update(cx, |this, cx| {
                this.busy = false;
                match result {
                    Ok(data) => {
                        let id = data["login_id"].as_str().unwrap_or_default().to_owned();
                        if !id.is_empty() {
                            this.login = Some(Login {
                                id,
                                code: data["user_code"]
                                    .as_str()
                                    .unwrap_or_default()
                                    .to_owned()
                                    .into(),
                                url: data["verification_url"]
                                    .as_str()
                                    .unwrap_or_default()
                                    .to_owned(),
                                interval: data["interval"].as_u64().unwrap_or(5).max(1),
                                failed: false,
                            });
                            this.poll_chatgpt(cx);
                        }
                    }
                    Err(error) => this.error = Some(error.into()),
                }
                cx.notify();
            });
        }));
        cx.notify();
    }

    /// Asks every `interval` seconds until the person approves the code or the sign-in ends.
    fn poll_chatgpt(&mut self, cx: &mut Context<Self>) {
        let Some(login) = &self.login else { return };
        let (id, interval, session) = (login.id.clone(), login.interval, self.session.clone());
        self.poll = Some(cx.spawn(async move |this, cx| {
            loop {
                cx.background_executor()
                    .timer(Duration::from_secs(interval))
                    .await;
                let (session, id) = (session.clone(), id.clone());
                let result = cx
                    .background_executor()
                    .spawn(async move {
                        ai_subscriptions::call(
                            session.server(),
                            "poll_chatgpt_login",
                            &json!({"login_id": id}),
                            &mut Http { session: &session },
                        )
                    })
                    .await;
                // Offline for a moment counts as pending.
                let status = result
                    .ok()
                    .and_then(|data| data["status"].as_str().map(str::to_owned));
                let finished = this
                    .update(cx, |this, cx| match status.as_deref() {
                        Some("connected") => {
                            this.login = None;
                            this.reload(cx);
                            cx.notify();
                            true
                        }
                        Some("failed") => {
                            if let Some(login) = &mut this.login {
                                login.failed = true;
                            }
                            cx.notify();
                            true
                        }
                        _ => false,
                    })
                    .unwrap_or(true);
                if finished {
                    return;
                }
            }
        }));
    }

    fn cancel_chatgpt(&mut self, cx: &mut Context<Self>) {
        self.poll = None;
        if let Some(login) = self.login.take()
            && !login.failed
        {
            self.run("cancel_chatgpt_login", json!({"login_id": login.id}), cx)
                .detach();
        }
        cx.notify();
    }

    /// Saves the name typed for the subscription being renamed; an empty
    /// name goes back to its type.
    fn rename(&mut self, cx: &mut Context<Self>) {
        let Some(id) = self.renaming.clone() else {
            return;
        };
        let name = self.name.read(cx).value().trim().to_owned();
        self.change(
            "rename_ai_subscription",
            json!({"id": id, "name": name}),
            cx,
        );
    }

    /// One subscription: the name the person gave it or its type, which
    /// session it is, and Rename and Disconnect; or, while renaming, its name.
    fn row(&mut self, item: &Value, window: &mut Window, cx: &mut Context<Self>) -> gpui::Div {
        let theme = Theme::for_appearance(window.appearance(), cx);
        let id = item["id"].as_str().unwrap_or_default().to_owned();
        let provider = item["provider"].as_str().unwrap_or_default().to_owned();
        let type_name = name(&provider);
        let given = item["name"]
            .as_str()
            .filter(|name| !name.is_empty())
            .map(str::to_owned);
        // A Claude token names no account; it is the session.
        let session = match item["account"]
            .as_str()
            .filter(|account| !account.is_empty())
        {
            Some(account) => account.to_owned(),
            None if provider == "claude" => "Subscription token".to_owned(),
            None => "Connected".to_owned(),
        };
        let row = div()
            .flex()
            .items_center()
            .justify_between()
            .gap_4()
            .min_h(px(44.))
            .border_b_1()
            .border_color(theme.border);
        if self.renaming.as_deref() == Some(id.as_str()) {
            return row.child(div().flex_1().child(self.name.clone())).child(
                div()
                    .flex()
                    .gap_2()
                    .child(
                        Button::new(
                            SharedString::from(format!("save-name-{id}")),
                            "Save",
                            Variant::Primary,
                        )
                        .enabled(!self.busy)
                        .render(None, window, cx, |this, _, cx| this.rename(cx)),
                    )
                    .child(
                        Button::new(
                            SharedString::from(format!("cancel-name-{id}")),
                            "Cancel",
                            Variant::Secondary,
                        )
                        .render(None, window, cx, |this, _, cx| {
                            this.renaming = None;
                            cx.notify();
                        }),
                    ),
            );
        }
        let (title, detail) = match &given {
            Some(given) => (given.clone(), format!("{type_name} · {session}")),
            None => (type_name.clone(), session),
        };
        let rename = Button::new(
            SharedString::from(format!("rename-{id}")),
            "Rename",
            Variant::Secondary,
        )
        .enabled(!self.busy)
        .render(None, window, cx, {
            let (id, given) = (id.clone(), given.clone().unwrap_or_default());
            move |this, window, cx| {
                this.error = None;
                this.renaming = Some(id.clone());
                this.name
                    .update(cx, |input, cx| input.set_value(given.clone(), cx));
                let handle = this.name.focus_handle(cx);
                window.focus(&handle, cx);
                cx.notify();
            }
        });
        let disconnect = Button::new(
            SharedString::from(format!("disconnect-{id}")),
            "Disconnect",
            Variant::Secondary,
        )
        .enabled(!self.busy)
        .render(None, window, cx, move |this, _, cx| {
            this.change("disconnect_ai_subscription", json!({"id": id}), cx)
        });
        row.child(
            div().flex().flex_col().child(gpui::text!(title)).child(
                div()
                    .text_xs()
                    .text_color(theme.text_muted)
                    .child(gpui::text!(detail)),
            ),
        )
        .child(div().flex().gap_2().child(rename).child(disconnect))
    }

    /// The types a subscription can be added for, each a button that starts connecting one.
    fn add_row(&mut self, window: &mut Window, cx: &mut Context<Self>) -> Option<gpui::Div> {
        if self.available.is_empty() {
            return None;
        }
        let pending = self.claude || self.login.is_some();
        let buttons: Vec<_> = self
            .available
            .clone()
            .into_iter()
            .map(|provider| {
                Button::new(
                    SharedString::from(format!("add-{provider}")),
                    SharedString::from(format!("Add {}…", name(&provider))),
                    Variant::Secondary,
                )
                .enabled(!self.busy && !pending)
                .render(None, window, cx, move |this, _, cx| {
                    if provider == "claude" {
                        this.error = None;
                        this.claude = true;
                        cx.notify();
                    } else {
                        this.start_chatgpt(cx);
                    }
                })
            })
            .collect();
        Some(
            div()
                .flex()
                .items_center()
                .gap_2()
                .min_h(px(44.))
                .children(buttons),
        )
    }
}

impl SubscriptionsPanel {
    /// Which subscription, model and effort each route runs on: one row per
    /// route with its summary, which opens its choices, each saved when picked.
    fn routing_rows(
        &mut self,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Vec<gpui::AnyElement> {
        let theme = Theme::for_appearance(window.appearance(), cx);
        // Hidden until a ChatGPT subscription is connected for routes to pick from.
        let Some(routing) = self
            .routing
            .clone()
            .filter(|routing| routing["available"] == true)
        else {
            return Vec::new();
        };
        let mut rows = vec![
            div()
                .pt_4()
                .pb_1()
                .font_weight(FontWeight::SEMIBOLD)
                .child("Model routing")
                .into_any_element(),
        ];
        for route in routing["routes"].as_array().cloned().unwrap_or_default() {
            let id = route["route"].as_str().unwrap_or_default().to_owned();
            let open = self.route.as_deref() == Some(id.as_str());
            let warning = route["warning"].as_str().map(str::to_owned);
            let summary = if warning.is_some() {
                "Subscription disconnected".to_owned()
            } else {
                route["summary"].as_str().unwrap_or_default().to_owned()
            };
            let toggle = Button::new(
                SharedString::from(format!("route-{id}")),
                if open { "Done" } else { "Change…" },
                Variant::Secondary,
            )
            .render(None, window, cx, {
                let id = id.clone();
                move |this, _, cx| {
                    this.route = if this.route.as_deref() == Some(id.as_str()) {
                        None
                    } else {
                        Some(id.clone())
                    };
                    cx.notify();
                }
            });
            rows.push(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .gap_4()
                    .min_h(px(44.))
                    .border_b_1()
                    .border_color(theme.border)
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .child(gpui::text!(
                                route["title"].as_str().unwrap_or_default().to_owned()
                            ))
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(if warning.is_some() {
                                        theme.error
                                    } else {
                                        theme.text_muted
                                    })
                                    .child(gpui::text!(summary)),
                            ),
                    )
                    .child(toggle)
                    .into_any_element(),
            );
            if !open {
                continue;
            }
            if let Some(warning) = warning {
                rows.push(
                    div()
                        .py_1()
                        .text_xs()
                        .text_color(theme.error)
                        .child(gpui::text!(warning))
                        .into_any_element(),
                );
            }
            for (label, key, list) in [
                ("Subscription", "subscription_id", "subscriptions"),
                ("Model", "model", "models"),
                ("Reasoning effort", "effort", "efforts"),
            ] {
                let buttons: Vec<_> = route[list]
                    .as_array()
                    .cloned()
                    .unwrap_or_default()
                    .into_iter()
                    .enumerate()
                    .map(|(index, choice)| {
                        let selected = choice["id"] == route[key];
                        // A subscription's account follows its name.
                        let name = choice["label"].as_str().unwrap_or_default();
                        let label = match choice["detail"].as_str() {
                            Some(detail) => format!("{name} · {detail}"),
                            None => name.to_owned(),
                        };
                        Button::new(
                            SharedString::from(format!("route-{id}-{key}-{index}")),
                            SharedString::from(label),
                            if selected {
                                Variant::Primary
                            } else {
                                Variant::Secondary
                            },
                        )
                        .enabled(!self.busy && !selected)
                        .render(None, window, cx, {
                            let id = id.clone();
                            move |this, _, cx| {
                                this.change(
                                    "set_model_route",
                                    json!({"route": id, key: choice["id"]}),
                                    cx,
                                )
                            }
                        })
                    })
                    .collect();
                rows.push(
                    div()
                        .flex()
                        .flex_col()
                        .gap_1()
                        .py_2()
                        .child(div().text_xs().text_color(theme.text_muted).child(label))
                        .child(div().flex().flex_wrap().gap_2().children(buttons))
                        .into_any_element(),
                );
            }
            rows.push(
                div()
                    .text_xs()
                    .text_color(theme.text_muted)
                    .child(gpui::text!(
                        route["detail"].as_str().unwrap_or_default().to_owned()
                    ))
                    .into_any_element(),
            );
        }
        rows.push(
            div()
                .py_2()
                .text_xs()
                .text_color(theme.text_muted)
                .child("Auto follows Luft's defaults. A route never switches to another subscription: if the one it uses is disconnected, it stops until you choose another.")
                .into_any_element(),
        );
        rows
    }
}

/// A provider's display name; unknown providers show by their ID.
fn name(provider: &str) -> String {
    match provider {
        "claude" => "Claude".to_owned(),
        "chatgpt" => "ChatGPT".to_owned(),
        other => other.to_owned(),
    }
}

impl Render for SubscriptionsPanel {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = Theme::for_appearance(window.appearance(), cx);
        let note = |text: SharedString| {
            div()
                .py_2()
                .text_xs()
                .text_color(theme.text_muted)
                .child(gpui::text!(text))
        };
        let rows: Vec<_> = match self.list.clone() {
            Some(list) => {
                let mut rows: Vec<_> = list
                    .iter()
                    .map(|item| self.row(item, window, cx).into_any_element())
                    .collect();
                rows.extend(self.add_row(window, cx).map(IntoElement::into_any_element));
                rows
            }
            None if self.unavailable => {
                vec![
                    note("AI subscriptions are not available for this account.".into())
                        .into_any_element(),
                ]
            }
            None => vec![note("Loading…".into()).into_any_element()],
        };
        let routing = self.routing_rows(window, cx);
        let claude = self.claude.then(|| {
            div()
                .flex()
                .flex_col()
                .gap_2()
                .py_3()
                .child(note(
                    "Run claude setup-token in a terminal, sign in, and copy the token it prints. It is not an Anthropic API key."
                        .into(),
                ))
                .child(
                    div()
                        .flex()
                        .gap_2()
                        .child(
                            Button::new("paste-claude-token", "Paste token and connect", Variant::Primary)
                                .enabled(!self.busy)
                                .render(None, window, cx, |this, _, cx| this.paste_claude_token(cx)),
                        )
                        .child(
                            Button::new("cancel-claude", "Cancel", Variant::Secondary).render(
                                None,
                                window,
                                cx,
                                |this, _, cx| {
                                    this.claude = false;
                                    this.error = None;
                                    cx.notify();
                                },
                            ),
                        ),
                )
        });
        let login = self.login.as_ref().map(|login| {
            let (code, url, failed) = (login.code.clone(), login.url.clone(), login.failed);
            div()
                .flex()
                .flex_col()
                .gap_2()
                .py_3()
                .child(note(if failed {
                    "The sign-in expired or was refused. Cancel and connect again.".into()
                } else {
                    "Open OpenAI, sign in with your ChatGPT account and enter this code. Luft connects as soon as you approve it.".into()
                }))
                .child(
                    div()
                        .id("chatgpt-code")
                        .role(gpui::Role::Label)
                        .aria_label("ChatGPT sign-in code")
                        .text_xl()
                        .font_weight(FontWeight::SEMIBOLD)
                        .font_family("monospace")
                        .child(gpui::text!(code.to_string())),
                )
                .child(
                    div()
                        .flex()
                        .gap_2()
                        .when(!failed, |buttons| {
                            buttons
                                .child(Button::new("open-openai", "Open OpenAI", Variant::Primary).render(
                                    None,
                                    window,
                                    cx,
                                    move |_, _, cx| cx.open_url(&url),
                                ))
                                .child(Button::new("copy-chatgpt-code", "Copy code", Variant::Secondary).render(
                                    None,
                                    window,
                                    cx,
                                    move |_, _, cx| {
                                        cx.write_to_clipboard(gpui::ClipboardItem::new_string(code.to_string()))
                                    },
                                ))
                        })
                        .child(Button::new("cancel-chatgpt", "Cancel", Variant::Secondary).render(
                            None,
                            window,
                            cx,
                            |this, _, cx| this.cancel_chatgpt(cx),
                        )),
                )
        });
        div()
            .id("ai-subscriptions")
            .role(gpui::Role::Group)
            .aria_label("AI subscriptions")
            .flex()
            .flex_col()
            .children(rows)
            .children(claude)
            .children(login)
            .children(self.error.clone().map(|error| div().py_2().text_color(theme.error).child(gpui::text!(error))))
            .child(note(
                "Threads run on a ChatGPT subscription, the first you connected unless Model Routing picks another. Claude subscriptions can be saved, but Claude doesn't allow them to run Luft threads yet."
                    .into(),
            ))
            .children(routing)
    }
}
