use std::collections::BTreeSet;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use gpui::{
    Context, Div, Entity, Focusable, FontWeight, IntoElement, Render, ScrollHandle, SharedString,
    Subscription, Task, Window, div, prelude::*, px,
};
use serde_json::{Value, json};
use tuist_app_core::navigation::Destination;
use tuist_app_core::{Lounges, Presence, organizations};
use tuist_navigation::{Navigation, Route, Tab};
use tuist_session::Session;

use super::socket::WebSocket;
use super::threads::Http;
use crate::components::{Button, Markdown, Variant, chat_message, composer, presence_dot};
use crate::input::{Submitted, TextInput};
use crate::theme::Theme;

/// How often a visible lounge, or the visible list, rereads the server, a
/// failed organization lookup retries, and presence catches up.
const POLL: Duration = Duration::from_secs(3);

/// The application's personal or organization workspace, window activity,
/// and presence. Every conversation panel follows this one selection.
pub struct Scope {
    session: Arc<Session>,
    handle: Option<String>,
    organizations: Vec<String>,
    selected: Option<String>,
    loaded: bool,
    error: Option<SharedString>,
    preference_write: Option<Task<()>>,
    /// The lookup in flight, or the pause before retrying a failed one.
    task: Option<Task<()>>,
    /// The window is active: only then do panels poll and mark messages
    /// read, and the person shows online.
    active: bool,
    /// The online user IDs while presence is joined; otherwise `None`, and
    /// the server's `online` in each response stands.
    online: Option<BTreeSet<u64>>,
    presence: Arc<Live>,
    watching: Option<Task<()>>,
    _activation: Subscription,
}

/// The core's presence and the socket it drives. `wanted` turns false as
/// soon as the window deactivates, so a poll that was already queued leaves
/// presence instead of rejoining.
#[derive(Default)]
struct Live {
    wanted: AtomicBool,
    state: Mutex<(Presence, WebSocket)>,
}

impl Live {
    fn disconnect(&self) {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        if !self.wanted.load(Ordering::SeqCst) {
            let (presence, socket) = &mut *state;
            presence.disconnect(socket);
        }
    }
}

impl Scope {
    pub fn new(
        session: Arc<Session>,
        handle: Option<String>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let mut scope = Self {
            session,
            handle,
            organizations: Vec::new(),
            selected: None,
            loaded: false,
            error: None,
            preference_write: None,
            task: None,
            active: window.is_window_active(),
            online: None,
            presence: Arc::default(),
            watching: None,
            _activation: cx.observe_window_activation(window, |this, window, cx| {
                this.active = window.is_window_active();
                this.activity(cx);
            }),
        };
        scope.activity(cx);
        scope
    }

    /// Joins presence while the window is active, and leaves it otherwise.
    fn activity(&mut self, cx: &mut Context<Self>) {
        if self.active {
            self.load(cx);
            self.watch(cx);
        } else {
            self.watching = None;
            self.online = None;
            self.presence.wanted.store(false, Ordering::SeqCst);
            let presence = self.presence.clone();
            cx.background_executor()
                .spawn(async move { presence.disconnect() })
                .detach();
        }
        cx.notify();
    }

    /// Looks the organizations up, unless they are known or a lookup is
    /// pending. A failed lookup retries after a pause while the window is
    /// active, or right away from an error's Retry action.
    fn load(&mut self, cx: &mut Context<Self>) {
        if self.loaded || self.task.is_some() {
            return;
        }
        let session = self.session.clone();
        let work = cx.background_executor().spawn(async move {
            let names = organizations(session.server(), &mut Http { session: &session })?;
            let saved = session
                .selected_organization()
                .map_err(|_| "Could not restore the last workspace")?;
            Ok::<_, &'static str>((names, saved))
        });
        self.task = Some(cx.spawn(async move |this, cx| {
            let result = work.await;
            let failed = this
                .update(cx, |this, cx| {
                    let failed = match result {
                        Ok((names, saved)) => {
                            this.loaded = true;
                            this.error = None;
                            this.selected = saved.filter(|name| names.contains(name));
                            this.organizations = names;
                            this.watch(cx);
                            false
                        }
                        Err(error) => {
                            this.error = Some(error.into());
                            true
                        }
                    };
                    cx.notify();
                    failed
                })
                .unwrap_or(false);
            if failed {
                cx.background_executor().timer(POLL).await;
                let _ = this.update(cx, |this, cx| {
                    this.task = None;
                    if this.active {
                        this.load(cx);
                    }
                });
            }
        }));
    }

    /// Retries a failed lookup now.
    fn retry(&mut self, cx: &mut Context<Self>) {
        self.task = None;
        self.error = None;
        self.load(cx);
        cx.notify();
    }

    /// Keeps presence joined in the selected organization, every `POLL`,
    /// while the window is active. It follows organization changes.
    fn watch(&mut self, cx: &mut Context<Self>) {
        if !self.active || !self.loaded || self.watching.is_some() {
            return;
        }
        let session = self.session.clone();
        let live = self.presence.clone();
        live.wanted.store(true, Ordering::SeqCst);
        self.watching = Some(cx.spawn(async move |this, cx| {
            loop {
                let Ok(Some(handle)) = this.update(cx, |this, _| this.selected.clone()) else {
                    return;
                };
                let (session, live) = (session.clone(), live.clone());
                let state = cx.background_executor().spawn(async move {
                    let mut state = live.state.lock().unwrap_or_else(PoisonError::into_inner);
                    if !live.wanted.load(Ordering::SeqCst) {
                        return None;
                    }
                    let (presence, socket) = &mut *state;
                    let now = SystemTime::now()
                        .duration_since(UNIX_EPOCH)
                        .map_or(0, |d| d.as_secs() as i64);
                    presence
                        .poll(
                            session.server(),
                            &handle,
                            &mut || {
                                session
                                    .access_token()
                                    .map_err(|_| "Sign in again to continue")
                            },
                            socket,
                            now,
                        )
                        .ok()
                });
                let state = state.await;
                let online = state.filter(|s| s["connected"] == true).map(|s| {
                    s["online"]
                        .as_array()
                        .into_iter()
                        .flatten()
                        .filter_map(|p| p["id"].as_u64())
                        .collect()
                });
                let updated = this.update(cx, |this, cx| {
                    if this.online != online {
                        this.online = online;
                        cx.notify();
                    }
                });
                if updated.is_err() {
                    return;
                }
                cx.background_executor().timer(POLL).await;
            }
        }));
    }

    /// The selected organization's handle, if one is selected.
    pub fn organization(&self) -> Option<String> {
        self.selected.clone()
    }

    pub fn organizations(&self) -> &[String] {
        &self.organizations
    }

    pub fn select_organization(&mut self, organization: Option<String>, cx: &mut Context<Self>) {
        if organization == self.selected
            || organization
                .as_ref()
                .is_some_and(|name| !self.organizations.contains(name))
        {
            return;
        }
        self.watching = None;
        self.online = None;
        self.presence.wanted.store(false, Ordering::SeqCst);
        let presence = self.presence.clone();
        self.selected = organization;
        let session = self.session.clone();
        let selected = self.selected.clone();
        let previous = self.preference_write.take();
        self.preference_write = Some(cx.background_executor().spawn(async move {
            if let Some(previous) = previous {
                previous.await;
            }
            if let Err(error) = session.select_organization(selected.as_deref()) {
                eprintln!("Could not save the selected workspace: {error}");
            }
        }));
        // Leave the old organization's presence before joining another.
        self.watching = Some(cx.spawn(async move |this, cx| {
            cx.background_executor()
                .spawn(async move { presence.disconnect() })
                .await;
            let _ = this.update(cx, |this, cx| {
                this.watching = None;
                this.watch(cx);
            });
        }));
        cx.notify();
    }

    pub fn handle(&self) -> Option<String> {
        self.selected.clone().or_else(|| self.handle.clone())
    }

    /// The account the core's lounge operations run in, and whether it is an
    /// organization. Without one, the core explains that lounges need one.
    fn account(&self) -> Option<(String, bool)> {
        match &self.selected {
            Some(organization) => Some((organization.clone(), true)),
            None => self.handle.clone().map(|handle| (handle, false)),
        }
    }

    /// Whether `person` has Luft open: the live presence while it is
    /// joined, otherwise what the server answered.
    fn online(&self, person: &Value) -> bool {
        match (&self.online, person["id"].as_u64()) {
            (Some(online), Some(id)) => online.contains(&id),
            _ => person["online"] == true,
        }
    }
}

impl Drop for Scope {
    /// Signing out or switching accounts replaces the workspace: leave
    /// presence so the person shows offline.
    fn drop(&mut self) {
        self.presence.wanted.store(false, Ordering::SeqCst);
        let presence = self.presence.clone();
        let _ = std::thread::Builder::new()
            .name("presence-disconnect".into())
            .spawn(move || presence.disconnect());
    }
}

/// A message time: the time alone for today, otherwise the date too. The
/// server sends UTC and the desktop has no time zone database, so it says so.
fn time(value: &str) -> String {
    let (date, rest) = value.split_once('T').unwrap_or((value, ""));
    let clock = rest.get(..5).unwrap_or(rest);
    let days = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() / 86_400)
        .unwrap_or_default();
    // Howard Hinnant's civil_from_days.
    let z = days as i64 + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + i64::from(month <= 2);
    if date == format!("{year:04}-{month:02}-{day:02}") {
        format!("{clock} UTC")
    } else {
        format!("{date} {clock} UTC")
    }
}

/// A presence dot at the start of a list row, which leaves room for it.
fn dot(id: String) -> gpui::Stateful<Div> {
    presence_dot(SharedString::from(id))
        .absolute()
        .left(px(10.))
        .top(px(12.))
}

/// An organization's lounges (`Tab::Lounges`) or the person's direct
/// conversations (`Tab::Dms`): conversations between people, with no agent.
pub struct LoungesPanel {
    tab: Tab,
    session: Arc<Session>,
    scope: Entity<Scope>,
    navigation: Entity<Navigation>,
    /// The account the shown list and conversation belong to.
    account: Option<String>,
    route_id: Option<String>,
    /// Shown in the active window: only then does it poll and mark read.
    visible: bool,
    /// Writes only: it keeps their idempotency key across retries. Reads
    /// each use their own, so they never wait behind a send.
    lounges: Arc<Mutex<Lounges>>,
    list: Vec<Value>,
    /// Why the core reports lounges unavailable, if it does.
    reason: Option<String>,
    loaded: bool,
    open: Option<Value>,
    pending: Option<Value>,
    /// The highest position this panel has marked read.
    read: u64,
    error: Option<SharedString>,
    busy: bool,
    people: Option<Vec<Value>>,
    chosen: Vec<u64>,
    /// The form that created a conversation is gone; focus its composer
    /// once it shows.
    focus_reply: bool,
    name: Entity<TextInput>,
    topic: Entity<TextInput>,
    reply: Entity<TextInput>,
    scroll: ScrollHandle,
    task: Option<Task<()>>,
    refresh: Option<Task<()>>,
    list_refresh: Option<Task<()>>,
    poll: Option<Task<()>>,
    _subscriptions: Vec<Subscription>,
}

impl LoungesPanel {
    pub fn new(
        tab: Tab,
        session: Arc<Session>,
        scope: Entity<Scope>,
        navigation: Entity<Navigation>,
        cx: &mut Context<Self>,
    ) -> Self {
        let name = cx.new(|cx| TextInput::new("Name, for example releases", cx));
        let topic = cx.new(|cx| TextInput::new("Topic (optional)", cx));
        let reply = cx.new(|cx| TextInput::named("Message", "Write a message…", cx).embedded());
        let subscriptions = vec![
            cx.observe(&navigation, |this, _, cx| this.sync(cx)),
            cx.observe(&scope, |this, _, cx| {
                this.sync(cx);
                cx.notify();
            }),
            cx.subscribe(&name, |this, _, _: &Submitted, cx| this.create(cx)),
            cx.subscribe(&topic, |this, _, _: &Submitted, cx| this.create(cx)),
            cx.subscribe(&reply, |this, _, _: &Submitted, cx| this.send(cx)),
            cx.observe(&reply, |_, _, cx| cx.notify()),
        ];
        let mut panel = Self {
            tab,
            session,
            scope,
            navigation,
            account: None,
            route_id: None,
            visible: false,
            lounges: Arc::new(Mutex::new(Lounges::new())),
            list: Vec::new(),
            reason: None,
            loaded: false,
            open: None,
            pending: None,
            read: 0,
            error: None,
            busy: false,
            people: None,
            chosen: Vec::new(),
            focus_reply: false,
            name,
            topic,
            reply,
            scroll: ScrollHandle::new(),
            task: None,
            refresh: None,
            list_refresh: None,
            poll: None,
            _subscriptions: subscriptions,
        };
        panel.sync(cx);
        panel
    }

    fn route(&self, cx: &Context<Self>) -> Option<String> {
        let luft = &self.navigation.read(cx).luft;
        if self.tab == Tab::Lounges {
            luft.lounge_id.clone()
        } else {
            luft.dm_id.clone()
        }
    }

    /// Follows the visible conversation and the sidebar's lists. Hidden
    /// conversations are never polled or marked read.
    fn sync(&mut self, cx: &mut Context<Self>) {
        let navigation = self.navigation.read(cx);
        let scope = self.scope.read(cx);
        let visible = navigation.tab == self.tab && navigation.preview.is_none() && scope.active;
        if !scope.loaded {
            if visible {
                self.scope.update(cx, |scope, cx| scope.load(cx));
            }
            return;
        }
        let account = scope.account().map(|(handle, _)| handle);
        let active = scope.active;
        let id = self.route(cx);
        let appeared = visible && !self.visible;
        self.visible = visible;
        let switched = account != self.account;
        if switched {
            self.task = None;
            self.refresh = None;
            self.busy = false;
            self.list_refresh = None;
            self.poll = None;
            self.account = account;
            self.list.clear();
            self.loaded = false;
            self.open = None;
            self.pending = None;
            self.people = None;
        }
        if !visible {
            self.refresh = None;
            if !active {
                self.poll = None;
                self.list_refresh = None;
            } else if self.poll.is_none() && self.list_refresh.is_none() {
                self.request("lounges", json!({}), true, cx);
            }
            return;
        }
        if !appeared && !switched && id == self.route_id {
            return;
        }
        if self.open.as_ref().and_then(|h| h["id"].as_str()) != id.as_deref() {
            self.open = None;
            self.pending = None;
            self.read = 0;
            self.reply
                .update(cx, |input, cx| input.set_value(String::new(), cx));
        }
        self.route_id = id.clone();
        self.poll = None;
        if id.is_some() && self.list_refresh.is_none() {
            self.request("lounges", json!({}), true, cx);
        }
        match id {
            Some(id) => self.request("lounge", json!({ "id": id }), false, cx),
            None => self.request("lounges", json!({}), false, cx),
        }
    }

    fn navigate(&mut self, destination: Destination, cx: &mut Context<Self>) {
        self.navigation.update(cx, |nav, cx| {
            nav.navigate(Route::Luft(destination));
            cx.notify();
        });
    }

    /// Runs one core operation off the UI thread. A quiet request is a
    /// background refresh: it neither blocks controls nor reports errors.
    fn request(
        &mut self,
        operation: &'static str,
        args: Value,
        quiet: bool,
        cx: &mut Context<Self>,
    ) {
        let Some((handle, organization)) = self.scope.read(cx).account() else {
            self.error = Some("This account has no handle to own lounges.".into());
            return cx.notify();
        };
        if !quiet {
            self.busy = true;
            self.error = None;
        }
        let session = self.session.clone();
        let lounges = matches!(
            operation,
            "send_lounge_message" | "create_lounge" | "start_direct"
        )
        .then(|| self.lounges.clone());
        let revision = self.navigation.read(cx).luft.revision;
        let account = handle.clone();
        let work = cx.background_executor().spawn(async move {
            let mut fresh = Lounges::new();
            let mut shared = match &lounges {
                Some(lounges) => Some(lounges.lock().map_err(|_| "Lounges are unavailable")?),
                None => None,
            };
            shared.as_deref_mut().unwrap_or(&mut fresh).call(
                session.server(),
                &handle,
                organization,
                operation,
                &args,
                &mut Http { session: &session },
            )
        });
        let task = cx.spawn(async move |this, cx| {
            let result = work.await;
            let _ = this.update(cx, |this, cx| {
                if operation == "lounges" {
                    this.list_refresh = None;
                }
                if !quiet {
                    this.busy = false;
                }
                // A result for the previous organization doesn't belong here.
                if this.account.as_deref() == Some(account.as_str()) {
                    this.finish(operation, result, quiet, revision, cx);
                }
                cx.notify();
            });
        });
        if operation == "lounges" {
            self.list_refresh = Some(task);
        } else if quiet {
            self.refresh = Some(task);
        } else {
            self.task = Some(task);
        }
        cx.notify();
    }

    fn finish(
        &mut self,
        operation: &'static str,
        result: Result<Value, &'static str>,
        quiet: bool,
        revision: u64,
        cx: &mut Context<Self>,
    ) {
        let data = match result {
            Ok(data) => data,
            Err(error) => {
                if !quiet {
                    self.error = Some(error.into());
                }
                // Keep trying while visible, as when the connection drops.
                if quiet || matches!(operation, "lounge" | "lounges") {
                    self.schedule(cx);
                }
                return;
            }
        };
        match operation {
            "lounges" => {
                if !self.loaded {
                    self.error = None;
                }
                self.loaded = true;
                self.reason = (data["available"] == false)
                    .then(|| data["reason"].as_str().unwrap_or("disabled").to_owned());
                let key = if self.tab == Tab::Lounges {
                    "lounges"
                } else {
                    "directs"
                };
                self.list = data[key].as_array().cloned().unwrap_or_default();
                self.schedule(cx);
            }
            "lounge_people" => {
                self.people = Some(data["people"].as_array().cloned().unwrap_or_default());
            }
            "create_lounge" | "start_direct" => {
                for input in [&self.name, &self.topic] {
                    input.update(cx, |input, cx| input.set_value(String::new(), cx));
                }
                self.chosen.clear();
                // Creating a conversation is not permission to replace a
                // destination selected while the request was in flight.
                if revision != self.navigation.read(cx).luft.revision {
                    return;
                }
                if let Some(id) = data["id"].as_str().map(str::to_owned) {
                    self.focus_reply = true;
                    self.route_id = Some(id.clone());
                    self.navigate(Destination::Conversation(self.tab.id(), id), cx);
                    self.show(data, cx);
                }
            }
            "lounge" | "send_lounge_message" => {
                if data["id"].as_str() != self.route_id.as_deref() {
                    return;
                }
                if operation == "send_lounge_message" {
                    self.pending = None;
                }
                self.show(data, cx);
            }
            _ => {}
        }
    }

    /// Shows a conversation, marks what it shows read, and keeps it current.
    fn show(&mut self, lounge: Value, cx: &mut Context<Self>) {
        let grew = self.open.as_ref().is_none_or(|open| {
            open["id"] != lounge["id"] || open["messages"] != lounge["messages"]
        });
        let last = lounge["last_position"].as_u64().unwrap_or_default();
        let read = lounge["read_position"].as_u64().unwrap_or_default();
        let id = lounge["id"].as_str().map(str::to_owned);
        // A retry that finally opened the conversation supersedes the failure
        // it retried; a failed send stays visible.
        if self.open.is_none() {
            self.error = None;
        }
        self.open = Some(lounge);
        if grew {
            self.scroll.scroll_to_bottom();
        }
        if let Some(id) = id
            && self.visible
            && last > read.max(self.read)
        {
            self.read = last;
            self.request_read(id, last, cx);
        }
        self.schedule(cx);
    }

    /// Moves the read position forward; nothing waits for it.
    fn request_read(&mut self, id: String, position: u64, cx: &mut Context<Self>) {
        let Some((handle, organization)) = self.scope.read(cx).account() else {
            return;
        };
        let session = self.session.clone();
        cx.background_executor()
            .spawn(async move {
                let _ = Lounges::new().call(
                    session.server(),
                    &handle,
                    organization,
                    "read_lounge",
                    &json!({ "id": id, "position": position }),
                    &mut Http { session: &session },
                );
            })
            .detach();
    }

    /// Keeps sidebar lists fresh while active, plus only the open conversation.
    fn schedule(&mut self, cx: &mut Context<Self>) {
        if !self.scope.read(cx).active {
            return;
        }
        let route = self.route_id.clone();
        self.poll = Some(cx.spawn(async move |this, cx| {
            cx.background_executor().timer(POLL).await;
            let _ = this.update(cx, |this, cx| {
                if !this.scope.read(cx).active {
                    return;
                }
                if this.busy {
                    return this.schedule(cx);
                }
                if this.list_refresh.is_none() {
                    this.request("lounges", json!({}), true, cx);
                }
                if this.visible
                    && this.route_id == route
                    && let Some(id) = route
                {
                    this.request("lounge", json!({ "id": id }), true, cx);
                }
            });
        }));
    }

    pub(super) fn compose(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.open = None;
        self.route_id = None;
        self.error = None;
        if self.tab == Tab::Lounges {
            if self.loaded && self.reason.is_none() {
                window.focus(&self.name.focus_handle(cx), cx);
            }
        } else {
            self.chosen.clear();
            self.request("lounge_people", json!({}), false, cx);
        }
        cx.notify();
    }

    fn cancel(&mut self, cx: &mut Context<Self>) {
        self.chosen.clear();
        self.navigation.update(cx, |navigation, cx| {
            navigation.select(Tab::Home);
            cx.notify();
        });
        cx.notify();
    }

    fn create(&mut self, cx: &mut Context<Self>) {
        let name = self.name.read(cx).value().trim().to_owned();
        let topic = self.topic.read(cx).value().trim().to_owned();
        if !self.busy && self.route_id.is_none() && !name.is_empty() {
            let args = json!({ "name": name, "topic": topic });
            self.request("create_lounge", args, false, cx);
        }
    }

    fn start(&mut self, cx: &mut Context<Self>) {
        if !self.busy && (1..=7).contains(&self.chosen.len()) {
            let args = json!({ "user_ids": self.chosen });
            self.request("start_direct", args, false, cx);
        }
    }

    fn send(&mut self, cx: &mut Context<Self>) {
        let content = self.reply.read(cx).value().trim().to_owned();
        let Some(id) = self.open.as_ref().and_then(|h| h["id"].as_str()) else {
            return;
        };
        if !self.busy && self.pending.is_none() && !content.is_empty() {
            let pending = tuist_app_core::compose::compose(&json!({"submission":{
                "id":id, "content":content,
            }}));
            let args = pending["args"].clone();
            self.pending = Some(pending);
            self.reply
                .update(cx, |input, cx| input.set_value(String::new(), cx));
            self.scroll.scroll_to_bottom();
            self.request("send_lounge_message", args, false, cx);
        }
    }

    fn unavailable(&self, reason: &str) -> gpui::Text {
        match reason {
            "personal" => gpui::text!(if self.tab == Tab::Lounges {
                "Lounges belong to organizations. Join or create an organization on Tuist to talk with your team here."
            } else {
                "Direct messages are between members of an organization. Join or create an organization on Tuist to message your team."
            }),
            "sign_in_required" => gpui::text!(
                "Your session is from an earlier version of Luft. Sign out from the account menu and sign in again to use lounges."
            ),
            _ => gpui::text!("Lounges aren't enabled for this organization or server."),
        }
    }

    /// New lounge: a name and an optional topic.
    fn lounge_form(&self, theme: Theme, window: &mut Window, cx: &mut Context<Self>) -> Div {
        let create = Button::new("create-lounge", "Create lounge", Variant::Primary)
            .enabled(!self.busy && !self.name.read(cx).value().trim().is_empty())
            .render(Some(&self.scroll), window, cx, |this, _, cx| {
                this.create(cx)
            });
        let cancel = Button::new("cancel-lounge", "Cancel", Variant::Secondary).render(
            Some(&self.scroll),
            window,
            cx,
            |this, _, cx| this.cancel(cx),
        );
        div()
            .flex()
            .flex_col()
            .gap_2()
            .p_3()
            .rounded_md()
            .border_1()
            .border_color(theme.border)
            .child(
                div()
                    .font_weight(FontWeight::MEDIUM)
                    .child(gpui::text!("New lounge")),
            )
            .child(self.name.clone())
            .child(self.topic.clone())
            .child(div().flex().gap_2().child(create).child(cancel))
    }

    /// New message: pick one to seven of the organization's other members.
    fn people_form(&self, theme: Theme, window: &mut Window, cx: &mut Context<Self>) -> Div {
        let scope = self.scope.read(cx);
        let online: Vec<bool> = self
            .people
            .iter()
            .flatten()
            .map(|p| scope.online(p))
            .collect();
        let mut rows = Vec::new();
        for (person, online) in self.people.iter().flatten().zip(online) {
            let (Some(id), Some(handle)) = (person["id"].as_u64(), person["handle"].as_str())
            else {
                continue;
            };
            let chosen = self.chosen.contains(&id);
            rows.push(
                Button::new(
                    SharedString::from(format!("person-{id}")),
                    format!("@{handle}"),
                    Variant::Ghost,
                )
                .enabled(!self.busy && (chosen || self.chosen.len() < 7))
                .render(Some(&self.scroll), window, cx, move |this, _, cx| {
                    if let Some(index) = this.chosen.iter().position(|c| *c == id) {
                        this.chosen.remove(index);
                    } else if this.chosen.len() < 7 {
                        this.chosen.push(id);
                    }
                    cx.notify();
                })
                .role(gpui::Role::CheckBox)
                .aria_toggled(if chosen {
                    gpui::Toggled::True
                } else {
                    gpui::Toggled::False
                })
                .relative()
                .w_full()
                .pl_6()
                .justify_between()
                .when(chosen, |row| row.bg(theme.row_selected))
                .when(online, |row| row.child(dot(format!("person-{id}-online"))))
                .child(
                    div()
                        .text_color(theme.accent)
                        .child(if chosen { "✓" } else { "" }),
                ),
            );
        }
        let start = Button::new("start-direct", "Start conversation", Variant::Primary)
            .enabled(!self.busy && !self.chosen.is_empty())
            .render(Some(&self.scroll), window, cx, |this, _, cx| this.start(cx));
        let cancel = Button::new("cancel-direct", "Cancel", Variant::Secondary).render(
            Some(&self.scroll),
            window,
            cx,
            |this, _, cx| this.cancel(cx),
        );
        let empty = self.people.as_ref().is_some_and(Vec::is_empty);
        div()
            .flex()
            .flex_col()
            .gap_2()
            .p_3()
            .rounded_md()
            .border_1()
            .border_color(theme.border)
            .child(
                div()
                    .font_weight(FontWeight::MEDIUM)
                    .child(gpui::text!("New message")),
            )
            .child(
                div()
                    .text_color(theme.text_muted)
                    .child(gpui::text!(if empty {
                        "Nobody else is in this organization yet."
                    } else {
                        "Choose up to seven people."
                    })),
            )
            .child(div().flex().flex_col().children(rows))
            .child(div().flex().gap_2().child(start).child(cancel))
    }

    pub(super) fn sidebar(
        &self,
        scroll: &ScrollHandle,
        theme: Theme,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Div {
        let selected = self.route(cx);
        let navigation = self.navigation.read(cx);
        let active = navigation.tab == self.tab && navigation.preview.is_none();
        let mut rows = Vec::new();
        for lounge in &self.list {
            let Some(id) = lounge["id"].as_str().map(str::to_owned) else {
                continue;
            };
            let title = lounge["title"].as_str().unwrap_or_default().to_owned();
            let unread = lounge["unread"].as_u64().unwrap_or_default();
            let current = active && selected.as_deref() == Some(id.as_str());
            let selector = format!("sidebar-{}-{id}", self.tab.id());
            let tab = self.tab.id();
            rows.push(
                Button::new(SharedString::from(selector.clone()), "", Variant::Ghost)
                    .render(Some(scroll), window, cx, move |this, _, cx| {
                        this.navigate(Destination::Conversation(tab, id.clone()), cx)
                    })
                    .debug_selector(move || selector.clone())
                    .aria_label(if unread > 0 {
                        format!("{title}, {unread} unread messages")
                    } else {
                        title.clone()
                    })
                    .text_size(crate::theme::SIDEBAR_FONT_SIZE)
                    .text_color(theme.text)
                    .when(current, |row| {
                        row.bg(theme.accent.opacity(0.08))
                            .font_weight(FontWeight::MEDIUM)
                            .aria_description("Current conversation")
                    })
                    .when(unread > 0, |row| row.font_weight(FontWeight::SEMIBOLD))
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

    fn creation(&self, theme: Theme, window: &mut Window, cx: &mut Context<Self>) -> Div {
        let available = self.reason.is_none() && self.loaded;
        let scope = self.scope.read(cx);
        let scope_error = scope.error.clone();
        div()
            .flex()
            .flex_col()
            .gap_3()
            .when_some(scope_error.clone(), |column, error| {
                column.child(
                    div()
                        .text_color(theme.error)
                        .child(gpui::text!(error.to_string())),
                )
            })
            .when(self.error.is_some() || scope_error.is_some(), |column| {
                column.child(
                    Button::new(
                        SharedString::from(format!("retry-{}", self.tab.id())),
                        "Retry",
                        Variant::Secondary,
                    )
                    .enabled(!self.busy)
                    .render(Some(&self.scroll), window, cx, |this, _, cx| {
                        if this.scope.read(cx).loaded {
                            this.request("lounges", json!({}), false, cx);
                        } else {
                            this.scope.update(cx, |scope, cx| scope.retry(cx));
                        }
                    }),
                )
            })
            .when_some(self.reason.clone(), |column, reason| {
                column.child(self.unavailable(&reason))
            })
            .when(available && self.route_id.is_none(), |column| {
                column.child(if self.tab == Tab::Lounges {
                    self.lounge_form(theme, window, cx)
                } else {
                    self.people_form(theme, window, cx)
                })
            })
    }

    fn conversation(&self, lounge: &Value, theme: Theme, cx: &Context<Self>) -> Div {
        let scope = self.scope.read(cx);
        let messages = lounge["messages"].as_array().cloned().unwrap_or_default();
        let empty = messages.is_empty();
        div()
            .flex()
            .flex_col()
            .gap_4()
            .when(empty, |column| {
                column.child(
                    div()
                        .py_16()
                        .flex()
                        .justify_center()
                        .text_color(theme.text_muted)
                        .child(gpui::text!("No messages yet. Say hello.")),
                )
            })
            .children(messages.into_iter().map(|item| {
                let author = item["author"]["handle"]
                    .as_str()
                    .map_or("Someone".to_owned(), |handle| handle.to_owned());
                chat_message(
                    SharedString::from(format!(
                        "message-{}-online",
                        item["id"].as_str().unwrap_or_default()
                    )),
                    author,
                    scope.online(&item["author"]),
                    time(item["inserted_at"].as_str().unwrap_or_default()),
                    Markdown::new(item["body"].as_str().unwrap_or_default().to_owned(), theme)
                        .scroll(&self.scroll),
                    theme,
                )
            }))
    }

    /// The selected conversation's title and topic; navigation stays in the sidebar.
    fn conversation_header(&self, lounge: &Value, theme: Theme, cx: &Context<Self>) -> Div {
        let title = lounge["title"].as_str().unwrap_or_default().to_owned();
        let topic = lounge["topic"].as_str().unwrap_or_default().to_owned();
        // A direct conversation is titled by its other members, each with
        // whether they are online.
        let scope = self.scope.read(cx);
        let members: Vec<(u64, String, bool)> = lounge["members"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|p| {
                let (id, handle) = (p["id"].as_u64()?, p["handle"].as_str()?);
                Some((id, handle.to_owned(), scope.online(p)))
            })
            .collect();
        div()
            .flex_none()
            .flex()
            .items_center()
            .gap_3()
            .h(px(44.))
            .px_3()
            .border_b_1()
            .border_color(theme.border)
            .when(members.is_empty(), |bar| {
                bar.child(
                    div()
                        .flex_none()
                        .font_weight(FontWeight::MEDIUM)
                        .child(gpui::text!(title)),
                )
            })
            .children(members.into_iter().map(|(id, handle, online)| {
                div()
                    .flex_none()
                    .flex()
                    .items_center()
                    .gap_1p5()
                    .font_weight(FontWeight::MEDIUM)
                    .child(gpui::text!(handle))
                    .when(online, |member| {
                        member.child(presence_dot(SharedString::from(format!(
                            "member-{id}-online"
                        ))))
                    })
            }))
            .when(!topic.is_empty(), |bar| {
                bar.child(
                    div()
                        .min_w_0()
                        .truncate()
                        .text_color(theme.text_muted)
                        .child(gpui::text!(topic)),
                )
            })
    }
}

impl Render for LoungesPanel {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = Theme::for_appearance(window.appearance(), cx);
        let open = self.open.clone();
        if self.focus_reply && open.is_some() {
            self.focus_reply = false;
            window.focus(&self.reply.focus_handle(cx), cx);
        }
        let scope = self.scope.read(cx);
        let loading = (!scope.loaded && scope.error.is_none())
            || (self.busy && !self.loaded && open.is_none());
        let (body, header, composer) = match &open {
            Some(lounge) => {
                let send = Button::new(
                    SharedString::from(format!("send-{}", self.tab.id())),
                    "Send",
                    Variant::Primary,
                )
                .enabled(
                    !self.busy
                        && self.pending.is_none()
                        && !self.reply.read(cx).value().trim().is_empty(),
                )
                .render(None, window, cx, |this, _, cx| this.send(cx));
                (
                    self.conversation(lounge, theme, cx),
                    Some(self.conversation_header(lounge, theme, cx)),
                    Some(composer(&self.reply, None, send, theme, window, cx)),
                )
            }
            None => (self.creation(theme, window, cx), None, None),
        };
        div()
            .id(self.tab.id())
            .flex()
            .flex_col()
            .size_full()
            .children(header)
            .child(
                div()
                    .id(SharedString::from(format!("{}-scroll", self.tab.id())))
                    .flex_1()
                    .min_h_0()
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
                            .px_4()
                            .py_3()
                            .when_some(self.error.clone(), |column, error| {
                                column.child(
                                    div()
                                        .text_color(theme.error)
                                        .whitespace_normal()
                                        .child(gpui::text!(error.to_string())),
                                )
                            })
                            .child(body)
                            .when_some(self.pending.clone(), |column, pending| {
                                column
                                    .child(chat_message(
                                        "outgoing-message",
                                        self.scope
                                            .read(cx)
                                            .handle
                                            .clone()
                                            .unwrap_or_else(|| "You".into()),
                                        false,
                                        if self.error.is_some() {
                                            "Not sent"
                                        } else {
                                            "Sending…"
                                        }
                                        .into(),
                                        Markdown::new(
                                            pending["message"]["body"]
                                                .as_str()
                                                .unwrap_or_default()
                                                .to_owned(),
                                            theme,
                                        )
                                        .scroll(&self.scroll),
                                        theme,
                                    ))
                                    .when(self.error.is_some(), |column| {
                                        column.child(
                                            div().pl(px(44.)).child(
                                                Button::new(
                                                    "retry-lounge-message",
                                                    "Retry sending message",
                                                    Variant::Secondary,
                                                )
                                                .enabled(!self.busy)
                                                .render(
                                                    Some(&self.scroll),
                                                    window,
                                                    cx,
                                                    |this, _, cx| {
                                                        if let Some(pending) = &this.pending {
                                                            this.request(
                                                                "send_lounge_message",
                                                                pending["args"].clone(),
                                                                false,
                                                                cx,
                                                            );
                                                        }
                                                    },
                                                ),
                                            ),
                                        )
                                    })
                            })
                            .when(loading, |column| {
                                column.child(
                                    div()
                                        .text_color(theme.text_muted)
                                        .child(gpui::text!("Loading…")),
                                )
                            }),
                    ),
            )
            .children(composer)
    }
}

#[cfg(all(test, debug_assertions))]
mod tests {
    use super::*;
    use gpui::{TestAppContext, VisualTestContext, size};
    use tuist_credentials::Directories;
    use tuist_session::{Account, Accounts};

    fn draw(cx: &mut VisualTestContext) {
        cx.run_until_parked();
        for _ in 0..2 {
            cx.update(|window, cx| window.draw(cx).clear(cx));
        }
    }

    #[gpui::test]
    fn workspace_switch_applies_globally_and_clears_old_conversations(cx: &mut TestAppContext) {
        let directory = tempfile::tempdir().unwrap();
        let accounts = Accounts::new(Directories {
            config: directory.path().join("config"),
            state: directory.path().join("state"),
            data: directory.path().join("data"),
        });
        let session = Arc::new(
            accounts
                .current_session(url::Url::parse("https://example.test").unwrap())
                .unwrap(),
        );
        let navigation = cx.new(|_| Navigation::default());
        let (workspace, cx) = cx.add_window_view(|window, cx| {
            super::super::Workspace::new(
                Account {
                    id: "person".into(),
                    handle: Some("person".into()),
                    email: None,
                },
                "https://example.test".into(),
                session,
                navigation.clone(),
                window,
                cx,
            )
        });
        workspace.update(cx, |workspace, cx| {
            workspace.scope.update(cx, |scope, cx| {
                scope.loaded = true;
                scope.organizations = vec!["first-team".into(), "second-team".into()];
                scope.selected = Some("first-team".into());
                cx.notify();
            });
        });
        navigation.update(cx, |navigation, cx| {
            for (tab, id) in [
                ("threads", "old-thread"),
                ("lounges", "old-lounge"),
                ("dms", "old-dm"),
            ] {
                navigation.navigate(Route::Luft(Destination::Conversation(tab, id.into())));
            }
            cx.notify();
        });
        cx.simulate_resize(size(px(640.), px(400.)));
        draw(cx);
        workspace.update(cx, |workspace, cx| {
            for (panel, key, id) in [
                (&workspace.lounges, "lounges", "old-lounge"),
                (&workspace.dms, "directs", "old-dm"),
            ] {
                panel.update(cx, |panel, cx| {
                    panel.finish(
                        "lounges",
                        Ok(json!({"available": true,
                            key: [{"id": id, "title": "Team conversation", "unread": 2}]
                        })),
                        true,
                        0,
                        cx,
                    );
                    cx.notify();
                });
            }
        });
        navigation.update(cx, |navigation, cx| {
            navigation.select(Tab::Home);
            cx.notify();
        });
        draw(cx);
        for (tab, selector, id) in [
            (Tab::Lounges, "sidebar-lounges-old-lounge", "old-lounge"),
            (Tab::Dms, "sidebar-dms-old-dm", "old-dm"),
        ] {
            let row = cx.debug_bounds(selector).unwrap();
            cx.simulate_click(row.center(), gpui::Modifiers::none());
            draw(cx);
            navigation.read_with(cx, |navigation, _| {
                assert_eq!(navigation.tab, tab);
                assert_eq!(
                    if tab == Tab::Lounges {
                        navigation.luft.lounge_id.as_deref()
                    } else {
                        navigation.luft.dm_id.as_deref()
                    },
                    Some(id)
                );
            });
        }
        let switcher = cx.debug_bounds("workspace-switcher").unwrap();
        let header = cx.debug_bounds("workspace-switcher-header").unwrap();
        assert_eq!(header.left(), px(0.));
        let sidebar = cx.debug_bounds("primary-navigation").unwrap();
        assert_eq!(header.right(), sidebar.right() - px(1.));
        assert!(switcher.left() > header.left() && switcher.right() < header.right());
        let home = cx.debug_bounds("navigation-Home").unwrap();
        assert!(home.top() >= header.bottom());
        cx.simulate_click(switcher.center(), gpui::Modifiers::none());
        draw(cx);
        assert_eq!(cx.debug_bounds("navigation-Home").unwrap(), home);
        let menu = cx.debug_bounds("workspace-menu").unwrap();
        assert!(menu.top() >= switcher.bottom());
        assert!(menu.left() >= px(0.) && menu.right() <= px(640.));
        let choice = cx.debug_bounds("sidebar-organization-second-team").unwrap();
        assert!(choice.right() <= menu.right() && choice.bottom() <= px(400.));
        cx.simulate_keystrokes("end up enter");
        cx.simulate_event(gpui::KeyUpEvent {
            keystroke: gpui::Keystroke::parse("enter").unwrap(),
        });
        draw(cx);
        assert!(cx.debug_bounds("workspace-menu").is_none());
        assert!(cx.debug_bounds("sidebar-lounges-old-lounge").is_none());
        assert!(cx.debug_bounds("sidebar-dms-old-dm").is_none());
        navigation.read_with(cx, |navigation, _| {
            assert_eq!(navigation.tab, Tab::Dms);
            assert!(navigation.luft.thread_id.is_none());
            assert!(navigation.luft.lounge_id.is_none());
            assert!(navigation.luft.dm_id.is_none());
        });
        workspace.read_with(cx, |workspace, cx| {
            assert_eq!(
                workspace.scope.read(cx).organization().as_deref(),
                Some("second-team")
            );
            assert_eq!(
                workspace.threads.read(cx).account_handle().as_deref(),
                Some("second-team")
            );
            for panel in [&workspace.lounges, &workspace.dms] {
                assert_eq!(panel.read(cx).account.as_deref(), Some("second-team"));
                assert!(panel.read(cx).open.is_none());
            }
        });
        // Returning to the personal workspace also applies to Threads, and
        // the switcher is available outside the two organization inboxes.
        navigation.update(cx, |navigation, cx| {
            navigation.select(Tab::Home);
            cx.notify();
        });
        draw(cx);
        let switcher = cx.debug_bounds("workspace-switcher").unwrap();
        cx.simulate_click(switcher.center(), gpui::Modifiers::none());
        draw(cx);
        let personal = cx.debug_bounds("sidebar-organization-personal").unwrap();
        cx.simulate_click(personal.center(), gpui::Modifiers::none());
        draw(cx);
        workspace.read_with(cx, |workspace, cx| {
            assert_eq!(workspace.scope.read(cx).organization(), None);
            assert_eq!(
                workspace.threads.read(cx).account_handle().as_deref(),
                Some("person")
            );
            assert_eq!(workspace.navigation.read(cx).tab, Tab::Home);
        });
        // A long membership list stays inside a compact window and scrolls
        // keyboard selection into view, without moving navigation.
        workspace.update(cx, |workspace, cx| {
            workspace.scope.update(cx, |scope, cx| {
                scope.organizations.extend((0..20).map(|index| {
                    format!("platform-infrastructure-and-developer-experience-{index}")
                }));
                cx.notify();
            });
        });
        draw(cx);
        let home = cx.debug_bounds("navigation-Home").unwrap();
        cx.simulate_click(switcher.center(), gpui::Modifiers::none());
        draw(cx);
        cx.simulate_keystrokes("end up");
        draw(cx);
        let last = cx
            .debug_bounds(
                "sidebar-organization-platform-infrastructure-and-developer-experience-19",
            )
            .unwrap();
        let menu = cx.debug_bounds("workspace-menu").unwrap();
        assert!(last.top() >= menu.top() && last.bottom() <= menu.bottom());
        assert!(menu.bottom() <= px(400.));
        assert_eq!(cx.debug_bounds("navigation-Home").unwrap(), home);
        cx.simulate_keystrokes("escape");
        draw(cx);
        assert!(cx.debug_bounds("workspace-menu").is_none());
        let trigger_focus =
            workspace.read_with(cx, |workspace, _| workspace.switcher_focus.clone());
        cx.update(|window, _| assert!(trigger_focus.is_focused(window)));
        cx.simulate_keystrokes("down");
        draw(cx);
        cx.simulate_click(gpui::point(px(500.), px(100.)), gpui::Modifiers::none());
        draw(cx);
        assert!(cx.debug_bounds("workspace-menu").is_none());
        cx.simulate_click(switcher.center(), gpui::Modifiers::none());
        draw(cx);
        cx.simulate_click(switcher.center(), gpui::Modifiers::none());
        draw(cx);
        assert!(cx.debug_bounds("workspace-menu").is_none());
        cx.simulate_keystrokes("down");
        draw(cx);
        cx.simulate_keystrokes("tab");
        draw(cx);
        assert!(cx.debug_bounds("workspace-menu").is_none());
        let home_focus = workspace.read_with(cx, |workspace, _| {
            workspace.destination_focus[Tab::Home as usize].clone()
        });
        cx.update(|window, _| assert!(home_focus.is_focused(window)));
        // Organization settings are a browsing context, not a workspace switch.
        let (_, settings_cx) = cx.add_window_view(|window, cx| {
            super::super::settings::SettingsWindow::new(workspace.clone(), window, cx)
        });
        settings_cx.simulate_resize(size(px(640.), px(400.)));
        draw(settings_cx);
        settings_cx.simulate_keystrokes("right"); // App -> Account
        draw(settings_cx);
        assert!(settings_cx.debug_bounds("settings-section-2").is_some());
        settings_cx.simulate_keystrokes("right"); // Account -> Organizations
        draw(settings_cx);
        let selected_tab = workspace.read_with(settings_cx, |workspace, _| {
            workspace.settings_tab_focus[2].clone()
        });
        // A failed background prompt load must not steal focus from the tab.
        settings_cx.update(|window, _| assert!(selected_tab.is_focused(window)));
        // Tab leaves the tab list; Shift-Tab returns to the selected tab,
        // not whichever tab happened to be selected on the first render.
        settings_cx.update(|window, cx| window.focus_next(cx));
        draw(settings_cx);
        settings_cx.update(|window, cx| window.focus_prev(cx));
        draw(settings_cx);
        settings_cx.update(|window, _| assert!(selected_tab.is_focused(window)));
        let choice = settings_cx
            .debug_bounds("settings-org-second-team")
            .unwrap();
        settings_cx.simulate_click(choice.center(), gpui::Modifiers::none());
        draw(settings_cx);
        workspace.read_with(settings_cx, |workspace, cx| {
            assert_eq!(
                workspace.settings_organization.as_deref(),
                Some("second-team")
            );
            assert_eq!(workspace.scope.read(cx).organization(), None);
            assert_eq!(
                workspace.threads.read(cx).account_handle().as_deref(),
                Some("person")
            );
            assert_eq!(workspace.navigation.read(cx).tab, Tab::Home);
        });
    }
}
