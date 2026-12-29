//! One open plugin, drawn from the pages the core makes of its contract: its
//! records, one record, and the forms of its actions. NSH has no Linux or
//! Windows host in Luft, so a plugin's own screen never runs here.
use super::prompts::Guarded;
use crate::{
    components::{Button, Variant},
    input::TextInput,
    keyboard::KeyboardControl,
    theme::Theme,
};
use gpui::{
    Context, Entity, FocusHandle, Focusable, FontWeight, IntoElement, Render, ScrollHandle,
    SharedString, Task, Window, div, prelude::*, px,
};
use serde_json::{Map, Value, json};
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};
use tuist_app_core::plugin_pages;
use tuist_session::Session;

const REFRESH: Duration = Duration::from_secs(15);

pub(super) struct PluginPage {
    session: Arc<Session>,
    handle: String,
    id: String,
    name: SharedString,
    /// The core's last page; null until the first answer.
    page: Value,
    collection: Option<String>,
    record: Option<String>,
    search: Entity<TextInput>,
    searched: String,
    form: Option<Form>,
    /// A destructive action being asked about, with the record it was opened on.
    confirming: Option<(Value, Option<String>)>,
    /// The question `page` answers.
    shown: Option<Value>,
    error: Option<SharedString>,
    /// `error` is about reading the page, so the next good read clears it.
    unread: bool,
    running: bool,
    load: Option<Task<()>>,
    act: Option<Task<()>>,
    authorized: Arc<AtomicBool>,
    scroll: ScrollHandle,
    focus: FocusHandle,
    /// The way out of a destructive action's question, focused when it appears.
    keep: FocusHandle,
    refocus: bool,
}

/// An action being filled in. Text lives in its inputs, the rest in `picked`.
struct Form {
    action: Value,
    record: Option<String>,
    inputs: Vec<(String, Entity<TextInput>)>,
    picked: Map<String, Value>,
}

impl Drop for PluginPage {
    fn drop(&mut self) {
        self.authorized.store(false, Ordering::SeqCst);
    }
}

fn text(value: &Value) -> SharedString {
    value.as_str().unwrap_or_default().to_owned().into()
}

impl PluginPage {
    pub(super) fn new(
        session: Arc<Session>,
        handle: String,
        id: String,
        name: SharedString,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let search = cx.new(|cx| TextInput::named("Search records", "Search", cx));
        cx.observe(&search, |this, search, cx| {
            let value = search.read(cx).value().to_owned();
            if this.searched != value {
                this.searched = value;
                this.reload(Duration::from_millis(250), cx);
            }
        })
        .detach();
        let mut this = Self {
            session,
            handle,
            id,
            name,
            page: Value::Null,
            collection: None,
            record: None,
            search,
            searched: String::new(),
            form: None,
            confirming: None,
            shown: None,
            error: None,
            unread: false,
            running: false,
            load: None,
            act: None,
            authorized: Arc::new(AtomicBool::new(true)),
            scroll: ScrollHandle::new(),
            focus: cx.focus_handle().tab_stop(true),
            keep: cx.focus_handle().tab_stop(true),
            refocus: false,
        };
        window.focus(&this.focus, cx);
        this.reload(Duration::ZERO, cx);
        this
    }

    pub(super) fn id(&self) -> &str {
        &self.id
    }

    pub(super) fn rename(&mut self, name: SharedString, cx: &mut Context<Self>) {
        if self.name != name {
            self.name = name;
            cx.notify();
        }
    }

    fn call(
        &self,
        operation: &'static str,
        mut args: Value,
        cx: &mut Context<Self>,
    ) -> Task<Result<Value, &'static str>> {
        args["id"] = json!(self.id);
        let (session, handle, authorized) = (
            self.session.clone(),
            self.handle.clone(),
            self.authorized.clone(),
        );
        cx.background_executor().spawn(async move {
            plugin_pages::call(
                session.server(),
                &handle,
                operation,
                &args,
                &mut Guarded {
                    session: &session,
                    authorized: &authorized,
                },
            )
        })
    }

    /// Reads the page after `delay`, then keeps it current. Replaces the read
    /// before it, so an answer to an older question never shows.
    fn reload(&mut self, delay: Duration, cx: &mut Context<Self>) {
        self.load = Some(cx.spawn(async move |this, cx| {
            cx.background_executor().timer(delay).await;
            loop {
                let Ok((asked, work)) = this.update(cx, |this, cx| {
                    let args = json!({"collection": this.collection, "record": this.record, "search": this.searched});
                    (args.clone(), this.call("plugin_page", args, cx))
                }) else {
                    return;
                };
                let result = work.await;
                let updated = this.update(cx, |this, cx| {
                    match result {
                        Ok(page) if page["error"].is_string() => {
                            this.error = Some(text(&page["error"]));
                            this.unread = true;
                        }
                        Ok(page) => {
                            if std::mem::take(&mut this.unread) {
                                this.error = None;
                            }
                            // Someone deleted the open record: go back to the list.
                            if this.record.is_some() && page["record"].is_null() {
                                this.record = None;
                                this.form = None;
                                this.confirming = None;
                                this.refocus = true;
                            }
                            this.page = page;
                            this.shown = Some(asked);
                        }
                        // Keep showing what was read, unless it answers another question.
                        Err(error) if this.shown.as_ref() != Some(&asked) => {
                            if this.page.is_object() {
                                this.page["rows"] = json!([]);
                                this.page["total"] = json!(0);
                            }
                            this.error = Some(error.into());
                            this.unread = true;
                        }
                        Err(_) => {}
                    }
                    cx.notify();
                });
                if updated.is_err() {
                    return;
                }
                cx.background_executor().timer(REFRESH).await;
            }
        }));
    }

    fn show(&mut self, collection: Option<String>, record: Option<String>, cx: &mut Context<Self>) {
        self.collection = collection;
        self.record = record;
        self.form = None;
        self.confirming = None;
        self.error = None;
        self.refocus = true;
        self.scroll.set_offset(gpui::point(px(0.), px(0.)));
        self.reload(Duration::ZERO, cx);
        cx.notify();
    }

    /// Opens the action's form, asks about a destructive one, or runs it.
    fn start(
        &mut self,
        action: Value,
        record: Option<String>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.error = None;
        let fields = action["fields"].as_array().cloned().unwrap_or_default();
        if fields.is_empty() {
            if action["destructive"] == true {
                self.confirming = Some((action, record));
                window.focus(&self.keep, cx);
                cx.notify();
            } else {
                self.run(&action, json!({}), record, cx);
            }
            return;
        }
        let mut form = Form {
            action,
            record,
            inputs: vec![],
            picked: Map::new(),
        };
        for field in fields {
            let name = field["name"].as_str().unwrap_or_default().to_owned();
            match field["type"].as_str() {
                Some("boolean") => {
                    form.picked
                        .insert(name, json!(field["value"].as_bool().unwrap_or(false)));
                }
                Some("enum" | "reference") => {
                    form.picked.insert(name, field["value"].clone());
                }
                kind => {
                    let label = text(&field["title"]);
                    let value = field["value"].as_str().unwrap_or_default().to_owned();
                    let hint = if kind == Some("date") {
                        "2026-01-31"
                    } else {
                        ""
                    };
                    let input = cx.new(|cx| {
                        let mut input = if kind == Some("text") {
                            TextInput::multiline(label, cx)
                        } else {
                            TextInput::named(label, hint, cx)
                        };
                        input.set_value(value, cx);
                        input
                    });
                    if form.inputs.is_empty() {
                        window.focus(&input.focus_handle(cx), cx);
                    }
                    form.inputs.push((name, input));
                }
            }
        }
        self.form = Some(form);
        cx.notify();
    }

    fn submit(&mut self, cx: &mut Context<Self>) {
        let Some(form) = &self.form else { return };
        let mut values = form.picked.clone();
        for (name, input) in &form.inputs {
            values.insert(name.clone(), json!(input.read(cx).value()));
        }
        let missing = form.action["fields"].as_array().into_iter().flatten();
        let missing = missing
            .filter(|field| field["required"] == true)
            .find(|field| {
                let value = &values[field["name"].as_str().unwrap_or_default()];
                value.is_null() || value.as_str().is_some_and(|text| text.trim().is_empty())
            });
        if let Some(field) = missing {
            self.error = Some(format!("{} is required.", text(&field["title"])).into());
            self.scroll.set_offset(gpui::point(px(0.), px(0.)));
            cx.notify();
            return;
        }
        let (action, record) = (form.action.clone(), form.record.clone());
        self.run(&action, Value::Object(values), record, cx);
    }

    fn run(
        &mut self,
        action: &Value,
        values: Value,
        record: Option<String>,
        cx: &mut Context<Self>,
    ) {
        if self.running {
            return;
        }
        self.running = true;
        self.error = None;
        let work = self.call(
            "plugin_form",
            json!({"action": action, "values": values, "record": record}),
            cx,
        );
        self.act = Some(cx.spawn(async move |this, cx| {
            let result = work.await;
            let _ = this.update(cx, |this, cx| {
                this.running = false;
                this.confirming = None;
                match result {
                    Ok(answer) if answer["error"].is_string() => {
                        this.error = Some(text(&answer["error"]));
                        this.scroll.set_offset(gpui::point(px(0.), px(0.)));
                    }
                    Ok(_) => {
                        this.form = None;
                        this.refocus = true;
                        this.reload(Duration::ZERO, cx);
                    }
                    // Keep what the person typed.
                    Err(error) => {
                        this.error = Some(error.into());
                        this.scroll.set_offset(gpui::point(px(0.), px(0.)));
                    }
                }
                cx.notify();
            });
        }));
        cx.notify();
    }

    fn actions(
        &self,
        actions: &Value,
        record: Option<String>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement + use<> {
        let mut row = div().flex().flex_wrap().items_center().gap_2();
        if let Some((action, record)) = self.confirming.clone() {
            let title = text(&action["title"]);
            let question = if record.is_some() {
                // A long title must not push the way out off the window.
                let full = text(&self.page["record"]["title"]);
                let mut subject: String = full.chars().take(60).collect();
                if subject.len() < full.len() {
                    subject.push('…');
                }
                format!(
                    "{title}? “{subject}” in {}. You can't undo this.",
                    self.name
                )
            } else {
                format!("{title}? In {}. You can't undo this.", self.name)
            };
            return row
                .child(gpui::text!(question))
                .child(
                    Button::new("plugin-confirm", text(&action["title"]), Variant::Primary)
                        .enabled(!self.running)
                        .render(Some(&self.scroll), window, cx, move |this, _, cx| {
                            this.run(&action, json!({}), record.clone(), cx)
                        })
                        .debug_selector(|| "plugin-confirm".into()),
                )
                .child(
                    Button::new("plugin-keep", "Cancel", Variant::Secondary)
                        .focus(&self.keep)
                        .enabled(!self.running)
                        .render(Some(&self.scroll), window, cx, |this, _, cx| {
                            this.confirming = None;
                            this.refocus = true;
                            cx.notify();
                        }),
                );
        }
        for action in actions.as_array().into_iter().flatten().cloned() {
            let id = action["id"].as_str().unwrap_or_default().to_owned();
            let title = text(&action["title"]);
            let destructive = action["destructive"] == true;
            let theme = Theme::for_appearance(window.appearance(), cx);
            let record = record.clone();
            row = row.child(
                Button::new(
                    SharedString::from(format!("plugin-action-{id}")),
                    title,
                    Variant::Secondary,
                )
                .enabled(!self.running)
                .render(Some(&self.scroll), window, cx, move |this, window, cx| {
                    this.start(action.clone(), record.clone(), window, cx)
                })
                .when(destructive, |button| button.text_color(theme.error))
                .debug_selector(move || format!("plugin-action-{id}")),
            );
        }
        row
    }

    fn form(
        &self,
        theme: Theme,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Option<impl IntoElement + use<>> {
        let form = self.form.as_ref()?;
        let mut content = div()
            .id("plugin-form")
            .role(gpui::Role::Form)
            .aria_label(text(&form.action["title"]))
            .flex()
            .flex_col()
            .gap_3()
            .max_w(px(480.))
            .child(
                div()
                    .text_base()
                    .font_weight(FontWeight::MEDIUM)
                    .child(gpui::text!(text(&form.action["title"]))),
            );
        for field in form.action["fields"].as_array().into_iter().flatten() {
            let name = field["name"].as_str().unwrap_or_default().to_owned();
            let title = text(&field["title"]);
            if field["type"] == "boolean" {
                let on = form.picked[&name] == true;
                content = content.child(
                    Button::new(
                        SharedString::from(format!("plugin-field-{name}")),
                        format!("{} {title}", if on { "☑" } else { "☐" }),
                        Variant::Ghost,
                    )
                    .render(Some(&self.scroll), window, cx, move |this, _, cx| {
                        if let Some(form) = &mut this.form {
                            form.picked.insert(name.clone(), json!(!on));
                            cx.notify();
                        }
                    })
                    .role(gpui::Role::CheckBox)
                    .aria_label(title)
                    .aria_toggled(if on {
                        gpui::accesskit::Toggled::True
                    } else {
                        gpui::accesskit::Toggled::False
                    }),
                );
                continue;
            }
            let label = if field["required"] == true {
                title.clone()
            } else {
                format!("{title} (optional)").into()
            };
            let mut group = div()
                .flex()
                .flex_col()
                .gap_1()
                .child(div().text_color(theme.text_muted).child(gpui::text!(label)));
            if let Some((_, input)) = form.inputs.iter().find(|(key, _)| *key == name) {
                group = group.child(input.clone());
            } else {
                let mut options = div()
                    .id(SharedString::from(format!("plugin-options-{name}")))
                    .role(gpui::Role::Group)
                    .aria_label(title)
                    .flex()
                    .flex_wrap()
                    .gap_1();
                for (index, option) in field["options"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .cloned()
                    .enumerate()
                {
                    let selected = form.picked[&name] == option["id"];
                    let name = name.clone();
                    options = options.child(
                        Button::new(
                            SharedString::from(format!("plugin-option-{name}-{index}")),
                            text(&option["title"]),
                            Variant::Secondary,
                        )
                        .render(Some(&self.scroll), window, cx, move |this, _, cx| {
                            if let Some(form) = &mut this.form {
                                // Pressing the chosen one again clears it.
                                let next = if selected {
                                    Value::Null
                                } else {
                                    option["id"].clone()
                                };
                                form.picked.insert(name.clone(), next);
                                cx.notify();
                            }
                        })
                        .aria_selected(selected)
                        .when(selected, |button| {
                            button.bg(theme.accent).text_color(theme.accent_foreground)
                        }),
                    );
                }
                group = group.child(options);
            }
            content = content.child(group);
        }
        if form.action["destructive"] == true {
            content = content.child(
                div()
                    .text_color(theme.text_muted)
                    .child(gpui::text!("You can't undo this.")),
            );
        }
        Some(
            content.child(
                div()
                    .flex()
                    .gap_2()
                    .child(
                        Button::new(
                            "plugin-submit",
                            text(&form.action["title"]),
                            Variant::Primary,
                        )
                        .enabled(!self.running)
                        .render(Some(&self.scroll), window, cx, |this, _, cx| {
                            this.submit(cx)
                        })
                        .debug_selector(|| "plugin-submit".into()),
                    )
                    .child(
                        Button::new("plugin-cancel", "Cancel", Variant::Secondary)
                            .enabled(!self.running)
                            .render(Some(&self.scroll), window, cx, |this, _, cx| {
                                this.form = None;
                                this.error = None;
                                this.refocus = true;
                                cx.notify();
                            })
                            .debug_selector(|| "plugin-cancel".into()),
                    ),
            ),
        )
    }

    fn record(
        &self,
        record: &Value,
        theme: Theme,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement + use<> {
        let id = record["id"].as_str().map(str::to_owned);
        let mut content = div()
            .flex()
            .flex_col()
            .gap_3()
            .child(
                div().flex().child(
                    Button::new("plugin-back", "‹ Back", Variant::Ghost)
                        .focus(&self.focus)
                        .render(Some(&self.scroll), window, cx, |this, _, cx| {
                            let collection = this.collection.clone();
                            this.show(collection, None, cx);
                        })
                        .aria_label("Back to the list")
                        .debug_selector(|| "plugin-back".into()),
                ),
            )
            .child(
                div()
                    .text_lg()
                    .font_weight(FontWeight::MEDIUM)
                    .child(gpui::text!(text(&record["title"]))),
            );
        for value in record["values"].as_array().into_iter().flatten() {
            let shown = match value["flag"].as_bool() {
                Some(true) => "Yes".into(),
                Some(false) => "No".into(),
                None => text(&value["text"]),
            };
            content = content.child(
                div()
                    .flex()
                    .gap_3()
                    .child(
                        div()
                            .w(px(140.))
                            .flex_none()
                            .text_color(theme.text_muted)
                            .child(gpui::text!(text(&value["title"]))),
                    )
                    .child(
                        div()
                            .min_w_0()
                            .flex_1()
                            .whitespace_normal()
                            .child(gpui::text!(shown)),
                    ),
            );
        }
        content.child(self.actions(&record["actions"], id, window, cx))
    }

    fn list(
        &self,
        theme: Theme,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> impl IntoElement + use<> {
        let chosen = self.collection.as_deref();
        let chosen = chosen
            .or(self.page["collection"].as_str())
            .unwrap_or_default();
        let mut content = div().flex().flex_col().gap_3();
        let collections = self.page["collections"]
            .as_array()
            .cloned()
            .unwrap_or_default();
        if collections.len() > 1 {
            let mut tabs = div()
                .id("plugin-collections")
                .role(gpui::Role::TabList)
                .flex()
                .flex_wrap()
                .gap_1();
            for collection in collections {
                let id = collection["id"].as_str().unwrap_or_default().to_owned();
                let selected = id == chosen;
                tabs = tabs.child(
                    Button::new(
                        SharedString::from(format!("plugin-collection-{id}")),
                        text(&collection["title"]),
                        Variant::Ghost,
                    )
                    .render(Some(&self.scroll), window, cx, move |this, _, cx| {
                        this.show(Some(id.clone()), None, cx)
                    })
                    .role(gpui::Role::Tab)
                    .aria_selected(selected)
                    .when(selected, |tab| tab.bg(theme.row_selected)),
                );
            }
            content = content.child(tabs);
        }
        content = content
            .child(self.actions(&self.page["actions"], None, window, cx))
            .child(div().max_w(px(320.)).child(self.search.clone()));
        let rows = self.page["rows"].as_array().cloned().unwrap_or_default();
        if rows.is_empty() {
            // The error above says why there is nothing.
            if self.unread {
                return content;
            }
            let empty = if self.searched.trim().is_empty() {
                "Nothing here yet."
            } else {
                "No records match your search."
            };
            return content.child(div().text_color(theme.text_muted).child(gpui::text!(empty)));
        }
        let mut list = div()
            .id("plugin-records")
            .role(gpui::Role::List)
            .flex()
            .flex_col();
        for (index, row) in rows.iter().enumerate() {
            let id = row["id"].as_str().map(str::to_owned);
            let title = text(&row["title"]);
            let detail = text(&row["detail"]);
            list = list.child(
                div()
                    .id(("plugin-record", index))
                    .debug_selector(move || format!("plugin-record-{index}"))
                    .flex()
                    .flex_col()
                    .px_2()
                    .py_1p5()
                    .rounded_sm()
                    .cursor_default()
                    .hover(|row| row.bg(theme.row_hover))
                    .keyboard_control(
                        format!("{title}, {detail}"),
                        theme,
                        Some(&self.scroll),
                        window,
                        cx,
                    )
                    .child(div().truncate().child(title))
                    .when(!detail.is_empty(), |row| {
                        row.child(
                            div()
                                .text_xs()
                                .truncate()
                                .text_color(theme.text_muted)
                                .child(detail),
                        )
                    })
                    .on_click(cx.listener(move |this, _, _, cx| {
                        let collection = this.page["collection"].as_str().map(str::to_owned);
                        this.show(collection, id.clone(), cx)
                    })),
            );
        }
        let total = self.page["total"].as_u64().unwrap_or(0);
        content
            .child(list)
            .when(total > rows.len() as u64, |content| {
                content.child(
                    div()
                        .text_color(theme.text_muted)
                        .child(gpui::text!(format!(
                            "Showing the newest {} of {total}. Search to find others.",
                            rows.len()
                        ))),
                )
            })
    }
}

impl Render for PluginPage {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = Theme::for_appearance(window.appearance(), cx);
        if self.refocus && !self.running {
            self.refocus = false;
            window.focus(&self.focus, cx);
        }
        let record = self.page["record"].clone();
        let body = if self.page.is_null() {
            let retry = self.error.is_some().then(|| {
                Button::new("plugin-retry", "Retry", Variant::Secondary).render(
                    Some(&self.scroll),
                    window,
                    cx,
                    |this, _, cx| {
                        this.error = None;
                        this.reload(Duration::ZERO, cx);
                        cx.notify();
                    },
                )
            });
            div()
                .flex()
                .when(retry.is_none(), |body| body.child(gpui::text!("Loading…")))
                .children(retry)
                .into_any_element()
        } else if self.page["empty"] == true {
            div()
                .text_color(theme.text_muted)
                .child(gpui::text!(
                    "Nothing here yet. Ask in a thread what this plugin should do."
                ))
                .into_any_element()
        } else if let Some(form) = self.form(theme, window, cx) {
            form.into_any_element()
        } else if record.is_object() && self.record.is_some() {
            self.record(&record, theme, window, cx).into_any_element()
        } else {
            self.list(theme, window, cx).into_any_element()
        };
        div()
            .id("plugin-page")
            .debug_selector(|| "plugin-page".into())
            .size_full()
            .overflow_y_scroll()
            .track_scroll(&self.scroll)
            .on_key_down(cx.listener(|this, event: &gpui::KeyDownEvent, _, cx| {
                if event.keystroke.key != "escape" || this.running {
                    return;
                }
                if this.confirming.take().is_some() || this.form.take().is_some() {
                    this.error = None;
                    this.refocus = true;
                } else if this.record.is_some() {
                    let collection = this.collection.clone();
                    this.show(collection, None, cx);
                } else {
                    return;
                }
                cx.stop_propagation();
                cx.notify();
            }))
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_4()
                    .p_6()
                    .child(
                        div()
                            .id("plugin-title")
                            .role(gpui::Role::Heading)
                            .aria_level(1)
                            .text_xl()
                            .font_weight(FontWeight::SEMIBOLD)
                            // Where focus rests when the control that had it is gone.
                            .when(self.record.is_none(), |title| {
                                title.track_focus(&self.focus)
                            })
                            .child(gpui::text!(self.name.clone())),
                    )
                    .children(self.error.clone().map(|error| {
                        div()
                            .id("plugin-error")
                            .role(gpui::Role::Alert)
                            .text_color(theme.error)
                            .child(gpui::text!(error))
                    }))
                    .child(body),
            )
    }
}

#[cfg(all(test, debug_assertions))]
mod tests {
    use super::*;
    use gpui::{Modifiers, TestAppContext};
    use tuist_credentials::Directories;
    use tuist_session::Accounts;
    use url::Url;

    #[gpui::test]
    fn a_destructive_action_runs_only_after_the_person_confirms(cx: &mut TestAppContext) {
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
        let (page, cx) = cx.add_window_view(|window, cx| {
            let mut page = PluginPage::new(
                session,
                "team".into(),
                "support".into(),
                "Support".into(),
                window,
                cx,
            );
            page.load = None;
            page.record = Some("ticket".into());
            page.page = json!({"collections":[{"id":"tickets","title":"Tickets"}],"collection":"tickets",
                "rows":[],"total":0,"actions":[],"record":{"id":"ticket","title":"Login broken","values":[],
                "actions":[{"id":"remove","title":"Delete","destructive":true,"fields":[]}]}});
            page
        });
        let click = |cx: &mut gpui::VisualTestContext, name: &'static str| {
            cx.update(|window, cx| window.draw(cx).clear(cx));
            let button = cx.debug_bounds(name).expect(name);
            cx.simulate_click(button.center(), Modifiers::none());
            cx.update(|window, cx| window.draw(cx).clear(cx));
        };
        click(cx, "plugin-action-remove");
        page.read_with(cx, |page, _| assert!(page.act.is_none()));
        assert!(cx.debug_bounds("plugin-action-remove").is_none());
        cx.simulate_keystrokes("escape");
        cx.update(|window, cx| window.draw(cx).clear(cx));
        page.read_with(cx, |page, _| assert!(page.act.is_none()));

        click(cx, "plugin-action-remove");
        click(cx, "plugin-confirm");
        page.read_with(cx, |page, _| assert!(page.act.is_some()));
    }
}
