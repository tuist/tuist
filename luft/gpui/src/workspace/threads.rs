use std::sync::{Arc, Mutex, atomic::Ordering};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use gpui::{
    Context, Div, Entity, Focusable, FontWeight, IntoElement, Render, ScrollHandle, SharedString,
    Subscription, Task, Window, div, prelude::*, px, svg,
};
use serde_json::{Value, json};
use tuist_app_core::navigation::Destination;
use tuist_app_core::{
    INBOX, Threads, Transport,
    store::{self, Store},
};
use tuist_navigation::{Navigation, Route};
use tuist_session::Session;
use url::Url;

use super::{
    lounges::Scope,
    prompts::{Guarded, PromptEvent, PromptsPanel},
    sync::ReadSync,
};
use crate::components::{Button, Variant, composer, message};
use crate::input::{Submitted, TextInput};
use crate::keyboard::KeyboardControl;
use crate::theme::Theme;

/// Sends the core's thread and lounge requests with the desktop session's token.
pub(super) struct Http<'a> {
    pub(super) session: &'a Session,
}

impl Transport for Http<'_> {
    fn send(
        &mut self,
        method: &str,
        url: Url,
        body: Option<Value>,
    ) -> Result<(u64, Value), &'static str> {
        self.send_guarded(method, url, body, || true)
    }
}

impl Http<'_> {
    /// Release reviews invalidate queued work even if token refresh was blocked.
    pub(super) fn send_guarded(
        &mut self,
        method: &str,
        url: Url,
        body: Option<Value>,
        authorized: impl Fn() -> bool,
    ) -> Result<(u64, Value), &'static str> {
        if !authorized() {
            return Err("The release session changed. Open it again.");
        }
        let token = self
            .session
            .access_token()
            .map_err(|_| "Sign in again to continue")?;
        // reqwest's TLS takes the process-wide provider; see `rustls` in the workspace manifest.
        let _ = rustls::crypto::aws_lc_rs::default_provider().install_default();
        let client = reqwest::blocking::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .timeout(Duration::from_secs(30))
            .build()
            .map_err(|_| "Server request failed")?;
        let method =
            reqwest::Method::from_bytes(method.as_bytes()).map_err(|_| "Server request failed")?;
        let mut request = client
            .request(method, url)
            .bearer_auth(token)
            .header("Accept", "application/json");
        if let Some(body) = body {
            request = request
                .header("Content-Type", "application/json")
                .body(body.to_string());
        }
        if !authorized() {
            return Err("The release session changed. Open it again.");
        }
        let response = request.send().map_err(|_| "Server request failed")?;
        let status = u64::from(response.status().as_u16());
        let text = response.text().unwrap_or_default();
        Ok((status, serde_json::from_str(&text).unwrap_or(Value::Null)))
    }
}

/// The person's conversations. They run on the server: starting one asks
/// only what to talk about, never for a repository, machine or model.
pub struct ThreadsPanel {
    session: Arc<Session>,
    handle: Option<String>,
    personal: Option<String>,
    organization: Option<String>,
    scope: Option<Subscription>,
    picker: Option<Entity<PromptsPanel>>,
    picked: Option<Subscription>,
    focus_composer: bool,
    sync: Entity<ReadSync>,
    navigation: Entity<Navigation>,
    route_id: Option<String>,
    _navigation: Subscription,
    threads: Arc<Mutex<Threads>>,
    list: Vec<Value>,
    available: bool,
    /// The session predates Luft's first-party client, so the server refuses it.
    sign_in_required: bool,
    loaded: bool,
    open: Option<Value>,
    pending: Option<Value>,
    error: Option<SharedString>,
    busy: bool,
    prompt: Entity<TextInput>,
    reply: Entity<TextInput>,
    scroll: ScrollHandle,
    /// A scroll to the bottom was requested and lands at the next prepaint.
    jumping: bool,
    /// Messages or work arrived while the reader was away from the bottom.
    new_activity: bool,
    suggestions_scroll: ScrollHandle,
    task: Option<Task<()>>,
    inbox_request: Option<Task<()>>,
    inbox_busy: bool,
    follow: Option<Task<()>>,
    /// Whether the window is in front; the inbox is followed only then.
    active: bool,
    /// The inbox's live socket keeps both the sidebar and list current.
    inbox: Option<Task<()>>,
    _activation: Subscription,
    _submitted: [Subscription; 4],
}

impl ThreadsPanel {
    pub fn new(
        session: Arc<Session>,
        handle: Option<String>,
        navigation: Entity<Navigation>,
        sync: Entity<ReadSync>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let prompt = cx.new(|cx| TextInput::multiline("What do you want to talk about?", cx));
        let reply = cx.new(|cx| TextInput::named("Reply", "Write a reply…", cx).embedded());
        let submitted = [
            cx.subscribe(&prompt, |this, _, _: &Submitted, cx| this.start(cx)),
            cx.subscribe(&reply, |this, _, _: &Submitted, cx| this.send(cx)),
            cx.observe(&reply, |_, _, cx| cx.notify()),
            cx.observe(&prompt, |_, _, cx| cx.notify()),
        ];
        let mut panel = Self {
            session,
            personal: handle.clone(),
            handle,
            organization: None,
            scope: None,
            picker: None,
            picked: None,
            focus_composer: navigation.read(cx).luft.compose.is_some(),
            sync,
            _navigation: cx.observe(&navigation, |this, _, cx| this.sync_navigation(cx)),
            navigation,
            route_id: None,
            threads: Arc::new(Mutex::new(Threads::new())),
            list: Vec::new(),
            available: true,
            sign_in_required: false,
            loaded: false,
            open: None,
            pending: None,
            error: None,
            busy: false,
            prompt,
            reply,
            scroll: ScrollHandle::new(),
            jumping: false,
            new_activity: false,
            suggestions_scroll: ScrollHandle::new(),
            task: None,
            inbox_request: None,
            inbox_busy: false,
            follow: None,
            active: window.is_window_active(),
            inbox: None,
            // Changes made while away show when the socket joins again.
            _activation: cx.observe_window_activation(window, |this, window, cx| {
                this.active = window.is_window_active();
                this.sync_inbox(cx);
            }),
            _submitted: submitted,
        };
        panel.request("threads", json!({}), cx);
        if panel.navigation.read(cx).luft.thread_id.is_some() {
            panel.sync_navigation(cx);
        }
        panel.sync_inbox(cx);
        panel
    }

    pub fn bind_scope(&mut self, scope: Entity<Scope>, cx: &mut Context<Self>) {
        self.organization = scope.read(cx).organization();
        self.scope = Some(cx.observe(&scope, |this, scope, cx| {
            let organization = scope.read(cx).organization();
            if this.organization != organization {
                this.organization = organization;
                this.picker = None;
                this.choose_account(scope.read(cx).handle(), cx);
                cx.notify();
            }
        }));
    }

    #[cfg(test)]
    pub(super) fn account_handle(&self) -> Option<String> {
        self.handle.clone()
    }

    fn choose_account(&mut self, handle: Option<String>, cx: &mut Context<Self>) {
        self.sync
            .update(cx, |sync, cx| sync.set_account(handle.clone(), cx));
        self.task = None;
        self.inbox_request = None;
        self.inbox_busy = false;
        self.follow = None;
        self.inbox = None;
        self.picker = None;
        self.picked = None;
        self.handle = handle;
        self.busy = false;
        self.loaded = false;
        self.open = None;
        self.pending = None;
        self.route_id = None;
        self.error = None;
        self.available = true;
        self.sign_in_required = false;
        self.list.clear();
        self.threads = Arc::new(Mutex::new(Threads::new()));
        self.prompt
            .update(cx, |input, cx| input.set_value(String::new(), cx));
        self.reply
            .update(cx, |input, cx| input.set_value(String::new(), cx));
        self.request("threads", json!({}), cx);
    }

    fn can_pick(&self) -> bool {
        self.handle.is_some()
            && self.handle != self.personal
            && !self.busy
            && !self.open.as_ref().is_some_and(|thread| {
                thread["reauthorization_required"] == true
                    || thread["messages"].as_array().is_some_and(|messages| {
                        messages
                            .iter()
                            .any(|message| message["decision"]["status"] == "pending")
                    })
            })
    }

    fn show_picker(&mut self, cx: &mut Context<Self>) {
        if !self.can_pick() {
            return;
        }
        let picker = cx.new(|cx| {
            PromptsPanel::new(
                self.session.clone(),
                self.handle.clone(),
                true,
                ScrollHandle::new(),
                cx,
            )
        });
        self.picked = Some(cx.subscribe(&picker, |this, _, event: &PromptEvent, cx| {
            if matches!(event, PromptEvent::Chosen(_)) && !this.can_pick() {
                return;
            }
            let input = if this.open.is_some() {
                &this.reply
            } else {
                &this.prompt
            };
            if let PromptEvent::Chosen(name) = event
                && let Ok(draft) = tuist_app_core::prompts::draft(
                    &json!({"name": name, "content": input.read(cx).value()}),
                )
            {
                input.update(cx, |input, cx| {
                    input.set_value(draft["content"].as_str().unwrap_or_default().to_owned(), cx)
                });
            }
            this.picker = None;
            this.focus_composer = true;
            cx.notify();
        }));
        self.picker = Some(picker);
        cx.notify();
    }

    fn sync_navigation(&mut self, cx: &mut Context<Self>) {
        cx.notify();
        if self.navigation.read(cx).luft.compose.is_some() {
            self.focus_composer = true;
        }
        let id = self.navigation.read(cx).luft.thread_id.clone();
        if id == self.route_id && (id.is_none() || self.open.is_some() || self.busy) {
            return;
        }
        self.task = None;
        self.busy = false;
        self.route_id = id.clone();
        self.picker = None;
        self.picked = None;
        self.open = None;
        self.pending = None;
        self.follow = None;
        self.reply
            .update(cx, |input, cx| input.set_value(String::new(), cx));
        match id {
            Some(id) => self.request("thread", json!({"id":id}), cx),
            None => self.request("threads", json!({}), cx),
        }
        self.sync_inbox(cx);
    }

    /// Follows the inbox in the active window, where threads are on
    /// and the session can use them, so a thread that starts working, answers or finishes
    /// changes its row without Refresh. The core's `Live` decides when to connect,
    /// heartbeat and reconnect, and how often the list may reload (`refresh_ms`).
    fn sync_inbox(&mut self, cx: &mut Context<Self>) {
        let wanted =
            self.active && self.available && !self.sign_in_required && self.handle.is_some();
        if !wanted {
            // Dropping the task drops its socket, which closes the connection.
            self.inbox = None;
            return;
        }
        if self.inbox.is_some() {
            return;
        }
        let (Some(handle), session) = (self.handle.clone(), self.session.clone()) else {
            return;
        };
        self.inbox = Some(super::live::follow(
            session,
            handle,
            INBOX,
            cx,
            |this, cx| {
                // Sidebar reads never replace a conversation fetch or send.
                if this.inbox_busy {
                    return false;
                }
                this.request("threads", json!({}), cx);
                true
            },
        ));
    }

    fn navigate(&mut self, destination: Destination, cx: &mut Context<Self>) {
        self.navigation.update(cx, |nav, cx| {
            nav.navigate(Route::Luft(destination));
            cx.notify();
        });
    }

    /// Runs one core operation off the UI thread.
    fn request(&mut self, operation: &'static str, args: Value, cx: &mut Context<Self>) {
        let Some(handle) = self.handle.clone() else {
            self.error = Some("This account has no handle to own threads.".into());
            return cx.notify();
        };
        if operation == "threads" {
            self.inbox_busy = true;
        } else {
            self.busy = true;
        }
        if operation != "threads" || self.route_id.is_none() {
            self.error = None;
        }
        let session = self.session.clone();
        let threads = self.threads.clone();
        let navigation_revision = self.navigation.read(cx).luft.revision;
        let authorized = self.sync.read(cx).authorized.clone();
        let cache = self.sync.read(cx).cache.clone();
        // Reserve in request order, before spawning: canceled UI tasks can leave
        // their blocking HTTP work running, but cannot replace a newer inbox.
        let inbox_read = if operation == "threads" {
            cache.lock().ok().and_then(|mut cache| {
                if cache.is_none() {
                    *cache = Store::open(":memory:").ok().map(|(store, _)| store);
                }
                cache.as_mut().map(Store::begin_inbox_read)
            })
        } else {
            None
        };
        let cached_handle = handle.clone();
        let cached_args = args.clone();
        let cached_store = cache.clone();
        let cached = cx.background_executor().spawn(async move {
            if !matches!(operation, "threads" | "thread") {
                return None;
            }
            let mut cache = cached_store.lock().ok()?;
            if cache.is_none() {
                *cache = Store::open(":memory:").ok().map(|(store, _)| store);
            }
            let store = cache.as_mut()?;
            let data = if operation == "threads" {
                store.inbox(&cached_handle)
            } else {
                store.conversation(cached_args["id"].as_str()?)
            }
            .ok()?;
            (data["freshness"]["state"] != "never_loaded").then_some(data)
        });
        let work = cx.background_executor().spawn(async move {
            // GETs carry no retry identity and must not queue behind each other.
            let mut reader = Threads::new();
            let mut writer;
            let threads = if matches!(operation, "threads" | "thread") {
                &mut reader
            } else {
                writer = threads.lock().map_err(|_| "Threads are unavailable")?;
                &mut *writer
            };
            let result = threads.call(
                session.server(),
                &handle,
                operation,
                &args,
                &mut Guarded {
                    session: &session,
                    authorized: &authorized,
                },
            );
            if !authorized.load(Ordering::SeqCst) {
                return Err("The account changed. Load again.");
            }
            let mut cache = cache.lock().map_err(|_| "Local cache is unavailable")?;
            if cache.is_none() {
                *cache = Store::open(":memory:").ok().map(|(store, _)| store);
            }
            if let Some(store) = cache.as_mut() {
                let now = SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .unwrap_or_default()
                    .as_secs() as i64;
                if let Ok(data) = store::record(
                    store,
                    operation,
                    &handle,
                    &args,
                    result.clone(),
                    now,
                    inbox_read,
                ) {
                    return Ok(data);
                }
            }
            result
        });
        let task = cx.spawn(async move |this, cx| {
            if let Some(data) = cached.await {
                let _ = this.update(cx, |this, cx| {
                    if this.navigation.read(cx).luft.revision == navigation_revision {
                        this.finish(operation, Ok(data), navigation_revision, cx);
                        cx.notify();
                    }
                });
            }
            let result = work.await;
            let _ = this.update(cx, |this, cx| {
                if operation == "threads" {
                    this.inbox_busy = false;
                } else {
                    this.busy = false;
                }
                this.finish(operation, result, navigation_revision, cx);
                cx.notify();
            });
        });
        if operation == "threads" {
            self.inbox_request = Some(task);
        } else {
            self.task = Some(task);
        }
        cx.notify();
    }

    fn finish(
        &mut self,
        operation: &'static str,
        result: Result<Value, &'static str>,
        navigation_revision: u64,
        cx: &mut Context<Self>,
    ) {
        let data = match result {
            Ok(data) => data,
            Err(error) => {
                if operation != "threads" || self.route_id.is_none() {
                    self.error = Some(error.into());
                }
                return;
            }
        };
        match operation {
            "threads" => {
                self.loaded = true;
                self.available = data["available"] != false;
                self.sign_in_required = data["reason"] == "sign_in_required";
                self.list = data["threads"]
                    .as_array()
                    .map(|threads| {
                        threads
                            .iter()
                            .filter(|t| t["section"] != "archived")
                            .cloned()
                            .collect()
                    })
                    .unwrap_or_default();
                self.sync_inbox(cx);
                if data["freshness"]["state"] != "cached" {
                    self.sync.update(cx, |sync, cx| sync.refresh(cx));
                }
            }
            _ => {
                if matches!(operation, "start_thread" | "send_message") {
                    self.pending = None;
                }
                let working = data["working"] == true;
                let id = data["id"].as_str().map(str::to_owned);
                if operation == "start_thread" {
                    // Creating a conversation is not permission to replace a
                    // destination selected while the request was in flight.
                    if navigation_revision != self.navigation.read(cx).luft.revision {
                        return;
                    }
                    if let Some(id) = &id {
                        self.route_id = Some(id.clone());
                        self.navigate(Destination::Conversation("threads", id.clone()), cx);
                    }
                }
                // Follow the latest only for a reader already there, so reading
                // history is never yanked down; a new thread and one's own reply
                // always show their end.
                let opened = self
                    .open
                    .as_ref()
                    .is_none_or(|open| open["id"] != data["id"]);
                let changed = self.open.as_ref().is_none_or(|open| {
                    open["messages"] != data["messages"] || open["working"] != data["working"]
                });
                self.open = Some(data);
                if opened || operation == "send_message" || self.at_bottom() {
                    self.scroll_to_bottom();
                } else if changed {
                    self.new_activity = true;
                }
                if let (true, Some(id)) = (working, id) {
                    self.follow(id, cx);
                }
            }
        }
    }

    /// The same inbox supplies navigation even while another section is open.
    pub(super) fn sidebar(
        &self,
        scroll: &ScrollHandle,
        theme: Theme,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Div {
        let navigation = self.navigation.read(cx);
        let active =
            navigation.tab == tuist_navigation::Tab::Threads && navigation.preview.is_none();
        let selected = navigation.luft.thread_id.clone();
        let mut rows = Vec::new();
        for thread in &self.list {
            let Some(id) = thread["id"].as_str().map(str::to_owned) else {
                continue;
            };
            let title = thread["title"]
                .as_str()
                .filter(|title| !title.trim().is_empty())
                .or_else(|| thread["goal"].as_str())
                .unwrap_or("New conversation")
                .to_owned();
            let current = active && selected.as_deref() == Some(id.as_str());
            let selector = format!("sidebar-thread-{id}");
            rows.push(
                Button::new(SharedString::from(selector.clone()), "", Variant::Ghost)
                    .render(Some(scroll), window, cx, move |this, _, cx| {
                        this.navigate(Destination::Conversation("threads", id.clone()), cx)
                    })
                    .debug_selector(move || selector.clone())
                    .aria_label(title.clone())
                    .text_size(crate::theme::SIDEBAR_FONT_SIZE)
                    .text_color(theme.text)
                    .when(current, |row| {
                        row.bg(theme.accent.opacity(0.08))
                            .font_weight(FontWeight::MEDIUM)
                            .aria_description("Current conversation")
                    })
                    .h_7()
                    .px_1p5()
                    .gap_0()
                    .cursor_default()
                    .min_w_0()
                    .child(div().min_w_0().flex_1().truncate().child(title)),
            );
        }
        div().flex().flex_col().flex_none().children(rows)
    }

    /// Whether the end of the list shows, within a few pixels. The offset grows
    /// negative as the list scrolls down, to at most `max_offset`.
    fn at_bottom(&self) -> bool {
        self.jumping || self.scroll.max_offset().y + self.scroll.offset().y <= px(4.)
    }

    fn scroll_to_bottom(&mut self) {
        self.scroll.scroll_to_bottom();
        self.jumping = true;
        self.new_activity = false;
    }

    /// The jump button disappears once the end shows, so focus moves on to the reply.
    fn jump_to_latest(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.scroll_to_bottom();
        window.focus(&self.reply.focus_handle(cx), cx);
        cx.notify();
    }

    /// Rereads an open conversation while the server is answering.
    fn follow(&mut self, id: String, cx: &mut Context<Self>) {
        self.follow = Some(cx.spawn(async move |this, cx| {
            cx.background_executor().timer(Duration::from_secs(2)).await;
            let _ = this.update(cx, |this, cx| {
                if this.open.as_ref().and_then(|t| t["id"].as_str()) != Some(id.as_str()) {
                    return;
                }
                if this.busy {
                    this.follow(id, cx);
                } else {
                    this.request("thread", json!({ "id": id }), cx);
                }
            });
        }));
    }

    fn start(&mut self, cx: &mut Context<Self>) {
        let content = self.prompt.read(cx).value().trim().to_owned();
        if !self.busy && self.pending.is_none() && !content.is_empty() {
            self.submit("start_thread", json!({ "content": content }), cx);
            self.prompt
                .update(cx, |input, cx| input.set_value(String::new(), cx));
        }
    }

    fn submit(&mut self, operation: &'static str, args: Value, cx: &mut Context<Self>) {
        let mut pending = tuist_app_core::compose::compose(&json!({"submission":args}));
        pending["operation"] = json!(operation);
        let args = pending["args"].clone();
        self.pending = Some(pending);
        self.scroll_to_bottom();
        self.request(operation, args, cx);
    }

    fn send(&mut self, cx: &mut Context<Self>) {
        let content = self.reply.read(cx).value().trim().to_owned();
        let Some(id) = self.open.as_ref().and_then(|t| t["id"].as_str()) else {
            return;
        };
        if !self.busy
            && self.pending.is_none()
            && !content.is_empty()
            && self.open.as_ref().unwrap()["working"] != true
            && self.open.as_ref().unwrap()["reauthorization_required"] != true
        {
            let args = json!({ "id": id, "content": content });
            self.submit("send_message", args, cx);
            self.reply
                .update(cx, |input, cx| input.set_value(String::new(), cx));
        }
    }

    fn compose(
        &mut self,
        theme: Theme,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> gpui::Stateful<Div> {
        div()
            .id("new-conversation-page")
            .debug_selector(|| "new-conversation-page".into())
            .size_full()
            .overflow_y_scroll()
            .track_scroll(&self.scroll)
            .child(
                div()
                    .w_full()
                    .max_w(px(640.))
                    .mx_auto()
                    .p_6()
                    .flex()
                    .flex_col()
                    .gap_4()
                    .child(
                        Button::new("cancel-conversation", "Cancel", Variant::Ghost)
                            .render(Some(&self.scroll), window, cx, |this, _, cx| {
                                this.navigation.update(cx, |navigation, cx| {
                                    navigation.select(tuist_navigation::Tab::Home);
                                    cx.notify();
                                });
                            })
                            .debug_selector(|| "cancel-conversation".into())
                            .self_start(),
                    )
                    .child(
                        div()
                            .text_xl()
                            .font_weight(FontWeight::SEMIBOLD)
                            .child(gpui::text!("New conversation")),
                    )
                    .child(
                        div()
                            .text_color(theme.text_muted)
                            .whitespace_normal()
                            .child(gpui::text!(
                                "Ask a question or describe what you'd like to work on."
                            )),
                    )
                    .child(self.prompt.clone())
                    .when(!self.available, |column| {
                        column.child(div().text_color(theme.text_muted).child(gpui::text!(
                            if self.sign_in_required {
                                "Sign out from the account menu and sign in again to use threads."
                            } else {
                                "Threads aren't enabled for this account or server."
                            }
                        )))
                    })
                    .when(self.can_pick(), |column| {
                        column
                            .child(
                                Button::new("pick-prompt", "Choose prompt", Variant::Ghost)
                                    .render(Some(&self.scroll), window, cx, |this, _, cx| {
                                        if this.picker.is_some() {
                                            this.picker = None;
                                        } else {
                                            this.show_picker(cx);
                                        }
                                        cx.notify();
                                    })
                                    .self_start(),
                            )
                            .children(self.picker.clone())
                    })
                    .when_some(self.error.clone(), |column, error| {
                        column.child(
                            div()
                                .text_color(theme.error)
                                .whitespace_normal()
                                .child(gpui::text!(error.to_string())),
                        )
                    })
                    .child(
                        Button::new("start-conversation", "Start conversation", Variant::Primary)
                            .enabled(
                                !self.busy
                                    && self.available
                                    && !self.prompt.read(cx).value().trim().is_empty(),
                            )
                            .render(Some(&self.scroll), window, cx, |this, _, cx| this.start(cx))
                            .self_end(),
                    ),
            )
    }

    fn conversation(&self, thread: &Value, theme: Theme) -> Div {
        let working = thread["working"] == true;
        let mut messages = thread["messages"].as_array().cloned().unwrap_or_default();
        if let Some(pending) = &self.pending {
            let id = &pending["args"]["request_id"];
            if !messages.iter().any(|message| message["request_id"] == *id) {
                messages.push(pending["message"].clone());
            }
        }
        div()
            .flex()
            .flex_col()
            .gap_5()
            .children(messages.into_iter().enumerate().map(|(index, item)| {
                div().id(("thread-message", index)).child(message(
                    item["role"].as_str().unwrap_or_default(),
                    item["content"].as_str().unwrap_or_default().to_owned(),
                    theme,
                    &self.scroll,
                ))
            }))
            .when(self.pending.is_some(), |column| {
                column.child(div().text_color(theme.text_muted).child(gpui::text!(
                    if self.error.is_some() { "Not sent. Retry to send this message." } else { "Sending…" }
                )))
            })
            .when(working, |column| {
                column.child(
                    div()
                        .text_color(theme.text_muted)
                        .child(gpui::text!("Thinking…")),
                )
            })
            .when(thread["reauthorization_required"] == true, |column| {
                column.child(gpui::text!("The owner must authorize future messages with their current sign-in. This does not resume previous work."))
            })
    }

    /// Identifies the open conversation; the sidebar owns navigation.
    fn conversation_header(&self, thread: &Value, theme: Theme) -> Div {
        let title = thread["title"]
            .as_str()
            .or(thread["goal"].as_str())
            .unwrap_or_default()
            .to_owned();
        div()
            .flex_none()
            .flex()
            .items_center()
            .gap_3()
            .h(px(40.))
            .px_3()
            .border_b_1()
            .border_color(theme.border)
            .child(
                div()
                    .min_w_0()
                    .truncate()
                    .font_weight(FontWeight::MEDIUM)
                    .child(gpui::text!(title)),
            )
    }
}

impl Render for ThreadsPanel {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = Theme::for_appearance(window.appearance(), cx);
        let open = self.open.clone().or_else(|| {
            self.pending.as_ref().map(|pending| {
                json!({
                    "id":pending["args"]["request_id"], "title":pending["args"]["content"],
                    "working":false, "messages":[],
                })
            })
        });
        if self.focus_composer {
            self.focus_composer = false;
            window.focus(
                &if open.is_some() {
                    self.reply.focus_handle(cx)
                } else {
                    self.prompt.focus_handle(cx)
                },
                cx,
            );
        }
        if open.is_none() && self.route_id.is_none() {
            return self.compose(theme, window, cx);
        }
        let working = open.as_ref().is_some_and(|t| t["working"] == true);
        // Scrolling notifies this view, so each frame sees the reader's position.
        let at_bottom = self.at_bottom();
        self.jumping = false;
        if at_bottom {
            self.new_activity = false;
        }
        let jump = (open.is_some() && !at_bottom).then(|| {
            let weak = cx.weak_entity();
            let label = if self.new_activity {
                "Jump to latest, new activity"
            } else {
                "Jump to latest"
            };
            div()
                .absolute()
                .bottom_3()
                .left_0()
                .right_0()
                .flex()
                .justify_center()
                .child(
                    div()
                        .id("jump-to-latest")
                        .debug_selector(|| "jump-to-latest".into())
                        .flex()
                        .items_center()
                        .justify_center()
                        .size(px(32.))
                        .rounded_full()
                        .bg(theme.background)
                        .border_1()
                        .border_color(theme.border)
                        .shadow_md()
                        .cursor_pointer()
                        .hover(move |button| button.bg(theme.row_hover))
                        .keyboard_control(label, theme, None, window, cx)
                        .on_a11y_action(gpui::AccessibleAction::Click, move |_, window, cx| {
                            let _ = weak.update(cx, |this, cx| this.jump_to_latest(window, cx));
                        })
                        .on_click(
                            cx.listener(|this, _, window, cx| this.jump_to_latest(window, cx)),
                        )
                        .child(
                            svg()
                                .path("icons/arrow-down.svg")
                                .size(px(16.))
                                .text_color(theme.text),
                        )
                        .when(self.new_activity, |button| {
                            button.child(
                                div()
                                    .absolute()
                                    .top_0()
                                    .right_0()
                                    .size(px(8.))
                                    .rounded_full()
                                    .bg(theme.accent),
                            )
                        }),
                )
        });
        let (body, header, input, send) = match &open {
            Some(thread) => (
                self.conversation(thread, theme),
                Some(self.conversation_header(thread, theme)),
                self.reply.clone(),
                if thread["reauthorization_required"] == true {
                    Button::new(
                        "reauthorize-thread",
                        "Authorize future messages",
                        Variant::Primary,
                    )
                    .enabled(!self.busy && thread["can_reauthorize"] == true)
                    .render(None, window, cx, |this, _, cx| {
                        if let Some(id) = this.open.as_ref().and_then(|t| t["id"].as_str()) {
                            this.request("reauthorize_thread", json!({"id":id,"consent":true}), cx);
                        }
                    })
                    .debug_selector(|| "reauthorize-thread".into())
                } else {
                    Button::new("send-reply", "Send", Variant::Primary)
                        .enabled(
                            !self.busy
                                && !working
                                && self.pending.is_none()
                                && !self.reply.read(cx).value().trim().is_empty(),
                        )
                        .render(None, window, cx, |this, _, cx| this.send(cx))
                        .debug_selector(|| "send-reply".into())
                },
            ),
            None => (
                div().child(gpui::text!("Loading conversation…")),
                None,
                self.prompt.clone(),
                Button::new("start-conversation", "Start conversation", Variant::Primary)
                    .enabled(!self.busy && self.available)
                    .render(None, window, cx, |this, _, cx| this.start(cx)),
            ),
        };
        let suggestions = open
            .as_ref()
            .and_then(|thread| thread["suggestions"].as_array())
            .filter(|_| {
                !self.busy
                    && !working
                    && self.pending.is_none()
                    && self.picker.is_none()
                    && open.as_ref().unwrap()["reauthorization_required"] != true
                    && self.reply.read(cx).value().is_empty()
            })
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
            .enumerate()
            .map(|(index, suggestion)| {
                let icon = match open.as_ref().unwrap()["suggestion_icons"][suggestion].as_str() {
                    Some("investigate") => Some("icons/search.svg"),
                    Some("test") => Some("icons/circle-check.svg"),
                    Some("explain") => Some("icons/message-square.svg"),
                    Some("retry") => Some("icons/rotate-cw.svg"),
                    _ => None,
                };
                let suggestion = suggestion.to_owned();
                Button::new(
                    SharedString::from(format!("suggestion-{index}")),
                    suggestion.clone(),
                    Variant::Secondary,
                )
                .render(
                    Some(&self.suggestions_scroll),
                    window,
                    cx,
                    move |this, window, cx| {
                        this.reply
                            .update(cx, |input, cx| input.set_value(suggestion.clone(), cx));
                        window.focus(&this.reply.focus_handle(cx), cx);
                    },
                )
                .debug_selector(move || format!("suggestion-{index}"))
                .aria_description(
                    "Suggested next step. Adds an editable draft to your reply; does not send it.",
                )
                .cursor_default()
                .text_xs()
                .font_weight(FontWeight::NORMAL)
                .min_h_6()
                .rounded_full()
                .when_some(icon, |button, icon| {
                    button.child(
                        svg()
                            .path(icon)
                            .size_3()
                            .flex_none()
                            .text_color(theme.text_muted),
                    )
                })
            })
            .collect::<Vec<_>>();
        div()
            .id("threads")
            .flex()
            .flex_col()
            .size_full()
            .children(header)
            .child(
                div()
                    .relative()
                    .flex_1()
                    .min_h_0()
                    .child(
                        div()
                            .id("threads-scroll")
                            .size_full()
                            .overflow_y_scroll()
                            .track_scroll(&self.scroll)
                            .child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .gap_3()
                                    .w_full()
                                    .max_w(px(760.))
                                    .mx_auto()
                                    .px_6()
                                    .py_6()
                                    .when_some(self.error.clone(), |column, error| {
                                        column
                                            .child(
                                                div()
                                                    .text_color(theme.error)
                                                    .whitespace_normal()
                                                    .child(gpui::text!(error.to_string())),
                                            )
                                            .child(
                                                Button::new(
                                                    "retry-threads",
                                                    "Retry",
                                                    Variant::Secondary,
                                                )
                                                .enabled(!self.busy)
                                                .render(
                                                    Some(&self.scroll),
                                                    window,
                                                    cx,
                                                    |this, _, cx| {
                                                        if let Some(pending) = this.pending.clone()
                                                        {
                                                            let operation = if pending["operation"]
                                                                == "start_thread"
                                                            {
                                                                "start_thread"
                                                            } else {
                                                                "send_message"
                                                            };
                                                            this.request(
                                                                operation,
                                                                pending["args"].clone(),
                                                                cx,
                                                            );
                                                        } else if let Some(id) =
                                                            this.route_id.clone()
                                                        {
                                                            this.request(
                                                                "thread",
                                                                json!({"id":id}),
                                                                cx,
                                                            );
                                                        } else {
                                                            this.request("threads", json!({}), cx);
                                                        }
                                                    },
                                                ),
                                            )
                                    })
                                    .child(body),
                            ),
                    )
                    .children(jump),
            )
            .when(!suggestions.is_empty(), |column| {
                column.child(
                    div()
                        .id("thread-suggestions")
                        .debug_selector(|| "thread-suggestions".into())
                        .role(gpui::Role::Group)
                        .aria_label("Suggested next steps")
                        .flex()
                        .flex_none()
                        .w_full()
                        .max_w(px(760.))
                        .mx_auto()
                        .min_w_0()
                        .overflow_x_scroll()
                        .track_scroll(&self.suggestions_scroll)
                        .gap_2()
                        .px_4()
                        .pt_2()
                        .pb_1()
                        .children(suggestions),
                )
            })
            .when(open.is_some(), |column| {
                let controls = self.can_pick().then(|| {
                    Button::new(
                        "pick-prompt",
                        if self.picker.is_some() {
                            "Close prompts"
                        } else {
                            "Prompts"
                        },
                        Variant::Ghost,
                    )
                    .render(None, window, cx, |this, window, cx| {
                        if this.picker.is_some() {
                            this.picker = None;
                            window.focus(&this.reply.focus_handle(cx), cx);
                        } else {
                            this.show_picker(cx);
                        }
                        cx.notify();
                    })
                    .debug_selector(|| "pick-prompt".into())
                    .text_xs()
                    .text_color(theme.text_muted)
                });
                column.child(
                    div()
                        .relative()
                        .flex_none()
                        .child(
                            composer(&input, controls, send, theme, window, cx)
                                .debug_selector(|| "reply-composer".into()),
                        )
                        .children(self.picker.clone().map(|picker| {
                            div()
                                .absolute()
                                .bottom_full()
                                .left_4()
                                .right_4()
                                .max_w(px(760.))
                                .mx_auto()
                                .rounded_lg()
                                .border_1()
                                .border_color(theme.border)
                                .bg(theme.background)
                                .shadow_md()
                                .p_2()
                                .occlude()
                                .child(picker)
                        })),
                )
            })
    }
}

#[cfg(all(test, debug_assertions))]
mod tests {
    use super::*;
    use gpui::{KeyUpEvent, Keystroke, TestAppContext, VisualTestContext, size};
    use tuist_credentials::Directories;
    use tuist_session::Accounts;

    fn draw(cx: &mut VisualTestContext) {
        cx.run_until_parked();
        for _ in 0..2 {
            cx.update(|window, cx| window.draw(cx).clear(cx));
        }
    }

    #[gpui::test]
    fn sidebar_opens_threads_from_home_and_reveals_keyboard_focus(cx: &mut TestAppContext) {
        cx.update(crate::keyboard::init);
        let directory = tempfile::tempdir().unwrap();
        let accounts = Accounts::new(Directories {
            config: directory.path().join("config"),
            state: directory.path().join("state"),
            data: directory.path().join("data"),
        });
        let session = Arc::new(
            accounts
                .current_session(Url::parse("https://example.test").unwrap())
                .unwrap(),
        );
        let navigation = cx.new(|_| Navigation::default());
        let (workspace, cx) = cx.add_window_view(|window, cx| {
            super::super::Workspace::new(
                tuist_session::Account {
                    id: "person".into(),
                    handle: None,
                    email: None,
                },
                "https://example.test".into(),
                session,
                navigation.clone(),
                window,
                cx,
            )
        });
        cx.update(|window, _| window.activate_window());
        cx.simulate_resize(size(px(640.), px(400.)));
        draw(cx);
        // Resize by dragging the actual divider, including both limits. A compact
        // window must retain room for the conversation, not only the sidebar.
        for (target, expected) in [(280., 280.), (600., 320.), (80., 160.)] {
            let handle = cx.debug_bounds("sidebar-resize-handle").unwrap().center();
            cx.simulate_mouse_down(handle, gpui::MouseButton::Left, gpui::Modifiers::none());
            cx.simulate_mouse_move(
                gpui::point(handle.x + px(8.), handle.y),
                gpui::MouseButton::Left,
                gpui::Modifiers::none(),
            );
            draw(cx);
            let end = gpui::point(px(target), handle.y);
            cx.simulate_mouse_move(end, gpui::MouseButton::Left, gpui::Modifiers::none());
            draw(cx);
            cx.simulate_mouse_up(end, gpui::MouseButton::Left, gpui::Modifiers::none());
            draw(cx);
            assert_eq!(
                cx.debug_bounds("primary-navigation").unwrap().size.width,
                px(expected)
            );
        }
        // Keyboard users can resize the same divider; double-click resets it.
        let handle = cx.debug_bounds("sidebar-resize-handle").unwrap().center();
        cx.simulate_click(handle, gpui::Modifiers::none());
        cx.simulate_keystrokes("right");
        draw(cx);
        assert_eq!(
            cx.debug_bounds("primary-navigation").unwrap().size.width,
            px(176.)
        );
        let handle = cx.debug_bounds("sidebar-resize-handle").unwrap().center();
        cx.simulate_mouse_move(handle, None, gpui::Modifiers::none());
        cx.simulate_mouse_down(handle, gpui::MouseButton::Left, gpui::Modifiers::none());
        cx.simulate_event(gpui::MouseUpEvent {
            position: handle,
            button: gpui::MouseButton::Left,
            modifiers: gpui::Modifiers::none(),
            click_count: 2,
        });
        draw(cx);
        assert_eq!(
            cx.debug_bounds("primary-navigation").unwrap().size.width,
            px(200.)
        );
        workspace.update(cx, |workspace, cx| {
            workspace.threads.update(cx, |panel, cx| {
                let mut rows: Vec<_> = (0..18).map(|i| json!({
                    "id": format!("thread-{i}"), "title": format!("Conversation {i}: {}", "Long title ".repeat(10)),
                    "section": "active"
                })).collect();
                rows.push(json!({"id":"archived", "title":"Archived conversation", "section":"archived"}));
                panel.finish("threads", Ok(json!({"available":true, "threads":rows})), 0, cx);
                cx.notify();
            });
        });
        draw(cx);
        let first = cx.debug_bounds("sidebar-thread-thread-0").unwrap();
        assert!(first.left() >= px(0.) && first.right() <= px(200.));
        assert!(cx.debug_bounds("sidebar-thread-archived").is_none());
        let switcher = cx.debug_bounds("workspace-switcher").unwrap();
        let focus = workspace.read_with(cx, |workspace, _| {
            workspace.destination_focus[tuist_navigation::Tab::Threads as usize].clone()
        });
        cx.update(|window, cx| window.focus(&focus, cx));
        draw(cx);
        for _ in 0..18 {
            cx.update(|window, cx| window.focus_next(cx));
            draw(cx);
        }
        let last = cx.debug_bounds("sidebar-thread-thread-17").unwrap();
        let viewport = cx.debug_bounds("sidebar-conversations").unwrap();
        assert!(
            last.top() >= viewport.top() && last.bottom() <= viewport.bottom(),
            "last: {last:?}, viewport: {viewport:?}, offset: {:?}",
            workspace.read_with(cx, |workspace, _| workspace.sidebar_scroll.offset())
        );
        assert_eq!(cx.debug_bounds("workspace-switcher").unwrap(), switcher);
        cx.simulate_keystrokes("enter");
        cx.simulate_event(KeyUpEvent {
            keystroke: Keystroke::parse("enter").unwrap(),
        });
        draw(cx);
        navigation.read_with(cx, |navigation, _| {
            assert_eq!(navigation.tab, tuist_navigation::Tab::Threads);
            assert_eq!(navigation.luft.thread_id.as_deref(), Some("thread-17"));
        });
        // The first row can be opened directly after returning to Home, too.
        navigation.update(cx, |navigation, cx| {
            navigation.select(tuist_navigation::Tab::Home);
            cx.notify();
        });
        cx.update(|window, cx| window.focus(&focus, cx));
        cx.update(|window, cx| window.focus_next(cx));
        draw(cx);
        let first = cx.debug_bounds("sidebar-thread-thread-0").unwrap();
        cx.simulate_click(first.center(), gpui::Modifiers::none());
        draw(cx);
        navigation.read_with(cx, |navigation, _| {
            assert_eq!(navigation.luft.thread_id.as_deref(), Some("thread-0"))
        });
        workspace.update(cx, |workspace, cx| {
            workspace
                .threads
                .update(cx, |panel, cx| panel.choose_account(None, cx));
        });
        draw(cx);
        assert!(cx.debug_bounds("sidebar-thread-thread-0").is_none());
    }

    #[gpui::test]
    fn registered_feature_prefetches_on_navigation_when_threads_are_disabled(
        cx: &mut TestAppContext,
    ) {
        struct Catalog(Arc<Mutex<Vec<Value>>>);
        impl tuist_app_core::sync::Feature for Catalog {
            fn operations(&self) -> &'static [&'static str] {
                &["catalog"]
            }
            fn load(
                &self,
                _: &Url,
                account: &str,
                _: &tuist_app_core::sync::Request,
                _: i64,
                _: &mut dyn Transport,
            ) -> Result<Value, &'static str> {
                Ok(json!({"account":account,"entries":["design", "engineering"]}))
            }
            fn record(
                &self,
                _: &mut Store,
                _: &str,
                _: &tuist_app_core::sync::Request,
                result: Result<Value, &'static str>,
                _: i64,
                _: Option<u64>,
            ) -> Result<Value, &'static str> {
                let data = result?;
                self.0.lock().unwrap().push(data.clone());
                Ok(data)
            }
            fn candidates(
                &self,
                context: &mut tuist_app_core::sync::Context<'_>,
            ) -> Result<Vec<tuist_app_core::sync::Candidate>, &'static str> {
                Ok(if context.navigation.tab == "home" {
                    vec![tuist_app_core::sync::Candidate {
                        request: tuist_app_core::sync::Request {
                            operation: "catalog".into(),
                            args: json!({}),
                        },
                        cached_at: None,
                        max_age_seconds: 60,
                    }]
                } else {
                    vec![]
                })
            }
        }
        let directory = tempfile::tempdir().unwrap();
        let accounts = Accounts::new(Directories {
            config: directory.path().join("config"),
            state: directory.path().join("state"),
            data: directory.path().join("data"),
        });
        let session = Arc::new(
            accounts
                .current_session(Url::parse("https://example.test").unwrap())
                .unwrap(),
        );
        let navigation = cx.new(|_| {
            let mut navigation = Navigation::default();
            navigation.select(tuist_app_core::Tab::Threads);
            navigation
        });
        let selected = navigation.clone();
        let recorded = Arc::new(Mutex::new(Vec::new()));
        let output = recorded.clone();
        let (panel, cx) = cx.add_window_view(|window, cx| {
            let sync = cx.new(|cx| {
                ReadSync::new(
                    session.clone(),
                    Some("ana".into()),
                    navigation.clone(),
                    window,
                    cx,
                )
            });
            sync.update(cx, |sync, _| {
                sync.engine
                    .lock()
                    .unwrap()
                    .register(Arc::new(Catalog(output)))
                    .unwrap()
            });
            let mut panel =
                ThreadsPanel::new(session, Some("ana".into()), navigation, sync, window, cx);
            panel.task = None;
            panel.available = false;
            panel.sign_in_required = true;
            panel
        });
        cx.update(|window, _| window.activate_window());
        cx.run_until_parked();
        assert!(recorded.lock().unwrap().is_empty());
        selected.update(cx, |navigation, cx| {
            navigation.select(tuist_app_core::Tab::Home);
            cx.notify();
        });
        cx.run_until_parked();
        assert_eq!(
            *recorded.lock().unwrap(),
            [json!({"account":"ana","entries":["design", "engineering"]})]
        );
        selected.read_with(cx, |navigation, _| {
            assert_eq!(navigation.tab, tuist_app_core::Tab::Home)
        });
        let sync = panel.read_with(cx, |panel, _| panel.sync.clone());
        sync.update(cx, |sync, cx| {
            sync.set_account(Some("discarded".into()), cx);
            sync.set_account(Some("ben".into()), cx);
        });
        cx.run_until_parked();
        assert_eq!(
            *recorded.lock().unwrap(),
            [
                json!({"account":"ana","entries":["design", "engineering"]}),
                json!({"account":"ben","entries":["design", "engineering"]}),
            ]
        );
    }

    #[gpui::test]
    fn new_thread_keeps_the_draft_when_cancelled(cx: &mut TestAppContext) {
        cx.update(|cx| {
            crate::keyboard::init(cx);
            crate::input::init(cx);
        });
        let directory = tempfile::tempdir().unwrap();
        let accounts = Accounts::new(Directories {
            config: directory.path().join("config"),
            state: directory.path().join("state"),
            data: directory.path().join("data"),
        });
        let session = Arc::new(
            accounts
                .current_session(Url::parse("https://example.test").unwrap())
                .unwrap(),
        );
        let navigation = cx.new(|_| Navigation::default());
        let selected = navigation.clone();
        let (panel, cx) = cx.add_window_view(|window, cx| {
            let sync =
                cx.new(|cx| ReadSync::new(session.clone(), None, navigation.clone(), window, cx));
            let mut panel = ThreadsPanel::new(session, None, navigation, sync, window, cx);
            panel.task = None;
            panel.busy = false;
            panel.loaded = true;
            panel.focus_composer = true;
            panel
        });
        cx.update(|window, _| window.activate_window());
        draw(cx);
        assert!(cx.debug_bounds("reply-composer").is_none());
        assert!(cx.debug_bounds("new-conversation-page").is_some());
        cx.simulate_input("Keep this draft");
        cx.update(|window, cx| window.focus_prev(cx));
        cx.simulate_keystrokes("enter");
        cx.simulate_event(KeyUpEvent {
            keystroke: Keystroke::parse("enter").unwrap(),
        });
        draw(cx);
        selected.read_with(cx, |navigation, _| {
            assert_eq!(navigation.tab, tuist_navigation::Tab::Home);
            assert!(navigation.luft.thread_id.is_none());
        });
        panel.read_with(cx, |panel, cx| {
            assert_eq!(panel.prompt.read(cx).value(), "Keep this draft");
        });
    }

    #[gpui::test]
    fn dormant_history_renders_owner_consent_without_sending_the_draft(cx: &mut TestAppContext) {
        cx.update(|cx| {
            crate::keyboard::init(cx);
            crate::input::init(cx);
        });
        let directory = tempfile::tempdir().unwrap();
        let accounts = Accounts::new(Directories {
            config: directory.path().join("config"),
            state: directory.path().join("state"),
            data: directory.path().join("data"),
        });
        let session = Arc::new(
            accounts
                .current_session(Url::parse("https://example.test").unwrap())
                .unwrap(),
        );
        let navigation = cx.new(|_| Navigation::default());
        let (panel, cx) = cx.add_window_view(|window, cx| {
            let sync =
                cx.new(|cx| ReadSync::new(session.clone(), None, navigation.clone(), window, cx));
            let mut panel = ThreadsPanel::new(session, None, navigation, sync, window, cx);
            panel.task = None;
            panel.open = Some(json!({"id":"example", "working":false, "messages":[],
                "reauthorization_required":true,"can_reauthorize":true}));
            panel.reply.update(cx, |input, cx| {
                input.set_value("Keep this draft".into(), cx)
            });
            panel
        });
        draw(cx);
        assert!(cx.debug_bounds("reauthorize-thread").is_some());
        assert!(cx.debug_bounds("send-reply").is_none());
        panel.update(cx, |panel, cx| {
            panel.finish(
                "reauthorize_thread",
                Ok(json!({"id":"example", "working":false,
                "messages":[], "reauthorization_required":false,"can_reauthorize":false})),
                0,
                cx,
            );
            cx.notify();
        });
        draw(cx);
        assert!(cx.debug_bounds("reauthorize-thread").is_none());
        assert!(cx.debug_bounds("send-reply").is_some());
        panel.read_with(cx, |panel, cx| {
            assert_eq!(panel.reply.read(cx).value(), "Keep this draft")
        });
    }

    fn conversation(count: usize, working: bool) -> Value {
        let messages = (0..count)
            .map(|index| json!({"role":"user","content":format!("Message {index}")}))
            .collect::<Vec<_>>();
        json!({"id":"example", "working":working, "messages":messages})
    }

    fn scrolled_up_conversation(
        cx: &mut TestAppContext,
    ) -> (Entity<ThreadsPanel>, &mut VisualTestContext) {
        cx.update(|cx| {
            crate::keyboard::init(cx);
            crate::input::init(cx);
        });
        let directory = tempfile::tempdir().unwrap();
        let accounts = Accounts::new(Directories {
            config: directory.path().join("config"),
            state: directory.path().join("state"),
            data: directory.path().join("data"),
        });
        let session = Arc::new(
            accounts
                .current_session(Url::parse("https://example.test").unwrap())
                .unwrap(),
        );
        let navigation = cx.new(|_| Navigation::default());
        let (panel, cx) = cx.add_window_view(|window, cx| {
            let sync =
                cx.new(|cx| ReadSync::new(session.clone(), None, navigation.clone(), window, cx));
            let mut panel = ThreadsPanel::new(session, None, navigation, sync, window, cx);
            panel.task = None;
            panel
        });
        cx.update(|window, _| window.activate_window());
        cx.simulate_resize(size(px(440.), px(300.)));
        panel.update(cx, |panel, cx| {
            panel.finish("thread", Ok(conversation(30, false)), 0, cx);
            cx.notify();
        });
        draw(cx);
        panel.read_with(cx, |panel, _| {
            assert!(panel.scroll.max_offset().y > px(0.));
            assert_eq!(panel.scroll.offset().y, -panel.scroll.max_offset().y);
        });
        assert!(cx.debug_bounds("jump-to-latest").is_none());
        panel.update(cx, |panel, cx| {
            panel.scroll.set_offset(gpui::point(px(0.), px(0.)));
            cx.notify();
        });
        draw(cx);
        (panel, cx)
    }

    #[gpui::test]
    fn updates_while_reading_history_keep_the_position_and_flag_the_jump(cx: &mut TestAppContext) {
        let (panel, cx) = scrolled_up_conversation(cx);
        assert!(cx.debug_bounds("jump-to-latest").is_some());
        panel.read_with(cx, |panel, _| assert!(!panel.new_activity));
        panel.update(cx, |panel, cx| {
            panel.finish("thread", Ok(conversation(31, true)), 0, cx);
            cx.notify();
        });
        draw(cx);
        panel.read_with(cx, |panel, _| {
            assert_eq!(panel.scroll.offset().y, px(0.));
            assert!(panel.new_activity);
        });
        let jump = cx.debug_bounds("jump-to-latest").unwrap();
        cx.simulate_click(jump.center(), gpui::Modifiers::none());
        draw(cx);
        panel.read_with(cx, |panel, _| {
            assert_eq!(panel.scroll.offset().y, -panel.scroll.max_offset().y);
            assert!(!panel.new_activity);
        });
        assert!(cx.debug_bounds("jump-to-latest").is_none());
    }

    #[gpui::test]
    fn sending_a_reply_scrolls_to_it_from_history(cx: &mut TestAppContext) {
        let (panel, cx) = scrolled_up_conversation(cx);
        panel.update(cx, |panel, cx| {
            panel
                .reply
                .update(cx, |input, cx| input.set_value("First message".into(), cx));
            panel.send(cx);
            assert_eq!(panel.reply.read(cx).value(), "");
            assert_eq!(
                panel.pending.as_ref().unwrap()["message"]["content"],
                "First message"
            );
            // This window has no authenticated handle: a refused send keeps
            // the receipt for Retry rather than losing the person's message.
            assert!(panel.error.is_some());
            panel
                .reply
                .update(cx, |input, cx| input.set_value("Next draft".into(), cx));
        });
        draw(cx);
        panel.update(cx, |panel, cx| {
            panel.finish("send_message", Ok(conversation(31, true)), 0, cx);
            assert_eq!(panel.reply.read(cx).value(), "Next draft");
            assert!(panel.pending.is_none());
            cx.notify();
        });
        draw(cx);
        panel.read_with(cx, |panel, _| {
            assert!(panel.scroll.offset().y < px(0.));
            assert_eq!(panel.scroll.offset().y, -panel.scroll.max_offset().y);
            assert!(!panel.new_activity);
        });
        assert!(cx.debug_bounds("jump-to-latest").is_none());
    }

    #[gpui::test]
    fn long_suggestions_scroll_to_keyboard_focus_and_fill_the_composer(cx: &mut TestAppContext) {
        cx.update(|cx| {
            crate::keyboard::init(cx);
            crate::input::init(cx);
        });
        let directory = tempfile::tempdir().unwrap();
        let accounts = Accounts::new(Directories {
            config: directory.path().join("config"),
            state: directory.path().join("state"),
            data: directory.path().join("data"),
        });
        let session = Arc::new(
            accounts
                .current_session(Url::parse("https://example.test").unwrap())
                .unwrap(),
        );
        let navigation = cx.new(|_| Navigation::default());
        let (panel, cx) = cx.add_window_view(|window, cx| {
            let sync = cx.new(|cx| ReadSync::new(session.clone(), None, navigation.clone(), window, cx));
            let mut panel = ThreadsPanel::new(session, None, navigation, sync, window, cx);
            panel.task = None;
            panel.open = Some(json!({"id":"example", "working":false, "messages":[],
                "suggestions":["Explain how temporary network failures affect queued messages without duplicating requests", "x".repeat(120), "Run tests"]}));
            panel
        });
        // The 640px minimum window leaves 440px beside the desktop sidebar.
        cx.update(|window, _| window.activate_window());
        cx.simulate_resize(size(px(440.), px(300.)));
        draw(cx);
        let viewport = cx.debug_bounds("thread-suggestions").unwrap();
        assert!(viewport.size.height <= px(40.));
        assert!(cx.debug_bounds("close-prompts").is_none());
        assert!(cx.debug_bounds("suggestion-2").unwrap().right() > viewport.right());
        // Retry, then the suggestions. Include Jump to latest only
        // when the transcript actually overflows this viewport.
        let stops = 4 + usize::from(cx.debug_bounds("jump-to-latest").is_some());
        for _ in 0..stops {
            cx.update(|window, cx| window.focus_next(cx));
            draw(cx);
        }
        let focused = cx.debug_bounds("suggestion-2").unwrap();
        assert!(
            focused.left() >= viewport.left() && focused.right() <= viewport.right(),
            "focused: {focused:?}, viewport: {viewport:?}"
        );
        let composer = cx.debug_bounds("reply-composer").unwrap();
        assert!(composer.top() >= viewport.bottom() && composer.bottom() <= px(300.));
        cx.simulate_keystrokes("enter");
        cx.simulate_event(KeyUpEvent {
            keystroke: Keystroke::parse("enter").unwrap(),
        });
        draw(cx);
        panel.read_with(cx, |panel, cx| {
            assert_eq!(panel.reply.read(cx).value(), "Run tests");
            assert!(panel.pending.is_none());
        });
        assert!(cx.debug_bounds("thread-suggestions").is_none());
        // A completed turn replaces the chips automatically, without touching
        // the person's existing draft or submitting a suggested action.
        panel.update(cx, |panel, cx| {
            panel.finish(
                "thread",
                Ok(json!({"id":"example", "working":false, "messages":[],
                "suggestions":["Review the test results"]})),
                0,
                cx,
            );
            assert_eq!(panel.reply.read(cx).value(), "Run tests");
            panel
                .reply
                .update(cx, |input, cx| input.set_value(String::new(), cx));
            cx.notify();
        });
        draw(cx);
        assert!(cx.debug_bounds("suggestion-0").is_some());
        assert!(cx.debug_bounds("suggestion-1").is_none());
        for state in ["working", "busy", "pending", "reauthorization"] {
            panel.update(cx, |panel, cx| {
                match state {
                    "working" => panel.open.as_mut().unwrap()["working"] = json!(true),
                    "busy" => panel.busy = true,
                    "pending" => panel.pending = Some(json!({})),
                    _ => panel.open.as_mut().unwrap()["reauthorization_required"] = json!(true),
                }
                cx.notify();
            });
            draw(cx);
            assert!(cx.debug_bounds("thread-suggestions").is_none(), "{state}");
            panel.update(cx, |panel, cx| {
                panel.busy = false;
                panel.pending = None;
                panel.open.as_mut().unwrap()["working"] = json!(false);
                panel.open.as_mut().unwrap()["reauthorization_required"] = json!(false);
                cx.notify();
            });
        }
        draw(cx);
        assert!(cx.debug_bounds("thread-suggestions").is_some());
    }

    #[gpui::test]
    fn saved_prompts_open_explicitly_without_reflowing_the_composer(cx: &mut TestAppContext) {
        cx.update(|cx| {
            crate::keyboard::init(cx);
            crate::input::init(cx);
            super::super::init(cx);
        });
        let directory = tempfile::tempdir().unwrap();
        let session = Arc::new(
            Accounts::new(Directories {
                config: directory.path().join("config"),
                state: directory.path().join("state"),
                data: directory.path().join("data"),
            })
            .current_session(Url::parse("https://example.test").unwrap())
            .unwrap(),
        );
        let navigation = cx.new(|_| Navigation::default());
        let (panel, cx) = cx.add_window_view(|window, cx| {
            let sync =
                cx.new(|cx| ReadSync::new(session.clone(), None, navigation.clone(), window, cx));
            let mut panel = ThreadsPanel::new(session, None, navigation, sync, window, cx);
            panel.task = None;
            panel.handle = Some("team".into());
            panel.open = Some(json!({"id":"example", "working":false, "messages":[]}));
            panel
        });
        cx.update(|window, _| window.activate_window());
        cx.simulate_resize(size(px(440.), px(300.)));
        draw(cx);
        let composer = cx.debug_bounds("reply-composer").unwrap();
        assert!(cx.debug_bounds("close-prompts").is_none());
        let button = cx.debug_bounds("pick-prompt").unwrap();
        cx.simulate_click(button.center(), gpui::Modifiers::none());
        draw(cx);
        assert!(cx.debug_bounds("close-prompts").is_some());
        assert_eq!(cx.debug_bounds("reply-composer").unwrap(), composer);
        // The isolated test session has no credentials. Failure offers Retry,
        // not a permanent Refresh button, and Escape still dismisses it.
        assert!(cx.debug_bounds("retry-prompts").is_some());
        cx.simulate_keystrokes("escape");
        draw(cx);
        assert!(cx.debug_bounds("close-prompts").is_none());
        assert_eq!(cx.debug_bounds("reply-composer").unwrap(), composer);
        panel.read_with(cx, |panel, cx| {
            assert!(panel.picker.is_none());
            assert!(panel.reply.read(cx).value().is_empty());
        });
    }
}
