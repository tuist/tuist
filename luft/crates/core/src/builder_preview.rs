//! Scripted, in-memory space-building rehearsal. No model, identity or network.
use serde_json::{Value, json};

#[derive(Default)]
pub(crate) struct BuilderPreview {
    drafted: bool,
    priority: bool,
    live: bool,
    sample_closed: bool,
    sample_urgent: bool,
    tickets: Vec<Value>,
    messages: Vec<Value>,
    lounge_messages: Vec<Value>,
}

impl BuilderPreview {
    pub fn call(&mut self, args: &Value) -> Value {
        if args["action"] == "thread_call" {
            let result = self.thread_call(args);
            return match result {
                Ok(data) => json!({"data": data}),
                Err(error) => json!({"error": error}),
            };
        }
        let result = self.apply(args);
        json!({"view": {
            "drafted": self.drafted, "priority": self.priority, "live": self.live,
            "sample_closed": self.sample_closed,
            "sample_urgent": self.sample_urgent,
            "tickets": self.tickets, "messages": self.messages,
            "lounge_messages": self.lounge_messages
        }, "error": result.err()})
    }

    /// The normal native thread reads and sends through its usual contract, but
    /// this rehearsal never falls through to sessions, storage or a network host.
    fn thread_call(&mut self, request: &Value) -> Result<Value, &'static str> {
        let args = &request["args"];
        match request["operation"].as_str().unwrap_or("") {
            "thread" | "cached_thread" | "send_message" => {
                if args["id"] != "support-builder" {
                    return Err("Thread not found in this demo.");
                }
                if request["operation"] == "send_message" {
                    if args["attachments"]
                        .as_array()
                        .is_some_and(|a| !a.is_empty())
                    {
                        return Err("Attachments are not supported in this scripted demo.");
                    }
                    let prompt = args["content"].as_str().unwrap_or("").trim();
                    if self.live {
                        if prompt.is_empty() {
                            return Err("Describe your change first.");
                        }
                        self.messages.push(json!({"role":"user", "content":prompt}));
                        self.messages.push(json!({"role":"assistant", "content":"Support is already live in this demo. Further changes would start a new draft in this thread; that step is not simulated yet. Your live space is unchanged."}));
                    } else {
                        self.apply(&json!({
                            "action": if self.drafted { "refine" } else { "create" },
                            "prompt": prompt
                        }))?;
                    }
                }
                Ok(self.thread())
            }
            "lounge_people" => Ok(json!({"people": []})),
            "snooze_options" => Ok(json!({"options": []})),
            "live_wait" => Ok(json!({"delay_ms": 60000})),
            "live_close" => Ok(json!({})),
            _ => Err("That thread action is not available in this scripted demo."),
        }
    }

    fn thread(&self) -> Value {
        let messages: Vec<Value> = self
            .messages
            .iter()
            .enumerate()
            .map(|(index, message)| {
                let mut message = message.clone();
                message["id"] = json!(format!("builder-{index}"));
                if message["role"] == "assistant" {
                    message["builder_preview"] = json!(true);
                }
                message
            })
            .collect();
        json!({
            "id": "support-builder", "title": if self.drafted { "Build Support" } else { "New thread" },
            "working": false, "messages": messages
        })
    }

    fn apply(&mut self, args: &Value) -> Result<(), &'static str> {
        match args["action"].as_str().unwrap_or("snapshot") {
            "snapshot" => (),
            "create" if !self.drafted => {
                let prompt = args["prompt"].as_str().unwrap_or("").trim();
                if prompt.is_empty() {
                    return Err("Describe the space first.");
                }
                self.drafted = true;
                self.messages.push(json!({"role":"user", "content":prompt}));
                self.messages.push(json!({"role":"assistant", "content":"Your Support space is ready to try: an inbox, customer links and a team lounge. Sample tickets have Open / Resolved states. This is a scripted draft, not AI generation. You can ask me to add Normal and Urgent priorities before making it live."}));
            }
            "refine" if self.drafted && !self.live => {
                let prompt = args["prompt"].as_str().unwrap_or("").trim();
                if prompt.is_empty() {
                    return Err("Describe your change first.");
                }
                self.messages.push(json!({"role":"user", "content":prompt}));
                let supported = matches!(
                    prompt.to_lowercase().trim_end_matches('.'),
                    "add normal and urgent priorities" | "add ticket priorities"
                );
                let reply = if !supported {
                    "This scripted demo can only add ticket priorities. Try “Add Normal and Urgent priorities.” Your draft is unchanged."
                } else if self.priority {
                    "Normal and Urgent priorities are already in this draft. No further change needed."
                } else {
                    self.priority = true;
                    "Added Normal and Urgent priorities to the draft. Open the preview and try an urgent sample ticket. Nothing has changed for your team yet."
                };
                self.messages
                    .push(json!({"role":"assistant", "content":reply}));
            }
            "sample_resolve" if self.drafted && !self.live => self.sample_closed = true,
            "sample_reopen" if self.drafted && !self.live => self.sample_closed = false,
            "sample_priority" if self.priority && !self.live => {
                self.sample_urgent = args["urgent"].as_bool().ok_or("Choose a priority.")?;
            }
            "publish" if self.drafted && !self.live => {
                self.live = true;
                self.lounge_messages.push(json!({"role":"assistant", "content":"Welcome to the Support lounge. Coordinate coverage here; keep investigation notes on each ticket. This teammate message is a demo fixture."}));
                self.messages.push(json!({"role":"assistant", "content":"Support is now available in this demo’s sidebar. Its inbox starts empty: sample tickets stayed in the preview. You can create your first local ticket."}));
            }
            "ticket_create" if self.live => {
                let title = args["title"].as_str().unwrap_or("").trim();
                if title.is_empty() || title.chars().count() > 200 {
                    return Err("Enter a ticket title of 1–200 characters.");
                }
                let priority = args["priority"].as_str().unwrap_or("Normal");
                if !matches!(priority, "Normal" | "Urgent")
                    || (!self.priority && priority != "Normal")
                {
                    return Err("This priority is not available.");
                }
                self.tickets.push(json!({
                    "id":self.tickets.len() + 1, "title":title,
                    "customer":"Northstar Labs", "status":"Open", "priority":priority
                }));
            }
            "lounge_send" if self.live => {
                let content = args["content"].as_str().unwrap_or("").trim();
                if content.is_empty() || content.chars().count() > 2000 {
                    return Err("Enter a lounge message of 1–2000 characters.");
                }
                self.lounge_messages
                    .push(json!({"role":"user", "content":content}));
            }
            "ticket_resolve" | "ticket_reopen" if self.live => {
                let ticket = self
                    .tickets
                    .iter_mut()
                    .find(|ticket| ticket["id"] == args["id"])
                    .ok_or("Ticket not found.")?;
                ticket["status"] = json!(if args["action"] == "ticket_resolve" {
                    "Resolved"
                } else {
                    "Open"
                });
            }
            _ => return Err("That action is not available in this demo state."),
        }
        Ok(())
    }
}
