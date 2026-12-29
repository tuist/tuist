//! A published plugin in use. `plugin`, `plugin_query` and `plugin_act` serve a
//! plugin's own NSH screens. `plugin_page` serves every edge that can't run
//! those: it turns the plugin's contract and records into rows, values and
//! forms that an edge only has to draw, so a plugin works on all of them.
use crate::{
    Transport,
    request::{Result, is_uuid, new_request_id, segment, text},
};
use serde_json::{Map, Value, json};
use std::sync::Mutex;
use tuist_oauth::endpoint;
use url::Url;

const PAGE: u64 = 50;
/// The most the server lists at once, for the choices of a reference field.
const CHOICES: u64 = 200;

pub(crate) const OPERATIONS: [&str; 5] = [
    "plugin",
    "plugin_page",
    "plugin_query",
    "plugin_act",
    "plugin_form",
];

/// Actions whose outcome nobody knows, with the request ID they were sent under.
/// When the person tries exactly the same again, the server can then tell that it
/// already ran instead of running it twice.
static UNANSWERED: Mutex<Vec<(String, String)>> = Mutex::new(Vec::new());
const MAX_UNANSWERED: usize = 50;

pub fn call(
    server: &Url,
    handle: &str,
    operation: &str,
    args: &Value,
    transport: &mut dyn Transport,
) -> Result<Value> {
    let id = text(args, "id")?;
    if !segment(handle) || !segment(id) {
        return Err("Invalid plugin");
    }
    let mut plugin = Plugin {
        base: endpoint(server, &format!("api/accounts/{handle}/plugins/{id}")),
        transport,
    };
    match operation {
        "plugin" => plugin.open(),
        "plugin_query" => plugin.query(text(args, "collection")?, &args["options"]),
        "plugin_act" => plugin.act(args),
        "plugin_page" => plugin.page(args),
        // Submits one of a page's actions with what its form's controls hold.
        "plugin_form" => {
            let input = form_input(&args["action"], &args["values"], args["record"].as_str())?;
            plugin.act(&json!({"action": args["action"]["id"], "input": input, "version": args["action"]["version"]}))
        }
        _ => Err("Unknown operation"),
    }
}

struct Plugin<'a> {
    base: Url,
    transport: &'a mut dyn Transport,
}

impl Plugin<'_> {
    fn url(&self, path: &str) -> Url {
        let mut url = self.base.clone();
        url.set_path(&format!("{}{path}", self.base.path()));
        url
    }

    /// The contract, or `{"empty":true}` while the plugin is only a name.
    fn open(&mut self) -> Result<Value> {
        let url = self.base.clone();
        match self.transport.send("GET", url, None)? {
            (404, _) => Ok(json!({"empty": true})),
            answer => answered(answer),
        }
    }

    fn query(&mut self, collection: &str, options: &Value) -> Result<Value> {
        let mut body = options.as_object().cloned().unwrap_or_default();
        body.insert("collection".into(), json!(collection));
        let url = self.url("/query");
        answered(
            self.transport
                .send("POST", url, Some(Value::Object(body)))?,
        )
    }

    /// Runs an action. An answer can get lost after the server ran it, so the
    /// repeat here, and the person's own later, carry the same request ID, which
    /// the server runs only once. `version` is the contract the person saw.
    fn act(&mut self, args: &Value) -> Result<Value> {
        let action = text(args, "action")?;
        if !segment(action) {
            return Err("Invalid plugin");
        }
        let url = self.url(&format!("/actions/{action}"));
        let call = format!("{url} {}", args["input"]);
        let mut unanswered = UNANSWERED.lock().unwrap_or_else(|e| e.into_inner());
        let earlier = unanswered.iter().position(|(key, _)| *key == call);
        let request_id = earlier.map_or_else(new_request_id, |i| unanswered.remove(i).1);
        drop(unanswered);

        let mut body = json!({"request_id": request_id, "input": args["input"]});
        if args["version"].is_u64() {
            body["version"] = args["version"].clone();
        }
        let unknown = |answer: &Result<(u64, Value)>| match answer {
            Ok((status, _)) => *status >= 500,
            Err(error) => !matches!(*error, "Sign in required" | "Credentials rejected"),
        };
        let mut answer = self.transport.send("POST", url.clone(), Some(body.clone()));
        let lost = unknown(&answer);
        if lost {
            answer = self.transport.send("POST", url, Some(body));
        }
        // Only these say what became of the request itself.
        let settled = matches!(answer, Ok((200..=299 | 422, _)));
        if !settled && (lost || earlier.is_some()) {
            let mut unanswered = UNANSWERED.lock().unwrap_or_else(|e| e.into_inner());
            if unanswered.len() == MAX_UNANSWERED {
                unanswered.remove(0);
            }
            unanswered.push((call, request_id));
        }
        let mut result = answered(answer?)?;
        if !result.is_object() {
            return Err("Invalid plugin response");
        }
        if result.get("error").is_none() {
            result["ok"] = json!(true);
        }
        Ok(result)
    }

    fn page(&mut self, args: &Value) -> Result<Value> {
        let contract = self.open()?;
        if contract["empty"] == true {
            return Ok(contract);
        }
        let collections = contract["collections"]
            .as_object()
            .ok_or("Invalid plugin response")?
            .clone();
        let listed: Vec<Value> = ordered(&contract["collections"])
            .into_iter()
            .map(|(id, c)| json!({"id": id, "title": c["title"]}))
            .collect();
        let chosen = args["collection"]
            .as_str()
            .filter(|id| collections.contains_key(*id))
            .map(str::to_owned)
            .or_else(|| Some(listed.first()?["id"].as_str()?.to_owned()));
        let mut choices = Choices::new();
        let mut page = json!({
            "version": contract["version"],
            "collections": listed,
            "collection": chosen,
            "rows": [], "total": 0, "record": null,
        });
        if let Some(collection) = &chosen {
            let fields = &collections[collection]["fields"];
            if let Some(id) = args["record"].as_str() {
                if !is_uuid(id) {
                    return Err("Invalid record");
                }
                let found = self.query(collection, &json!({"where": {"id": id}, "limit": 1}))?;
                // Someone deleted it meanwhile: the page shows the list again.
                if let Some(record) = found["items"].get(0) {
                    self.hold(&collections, fields, record, &mut choices)?;
                    let values = self.values(&collections, fields, record, &mut choices)?;
                    let actions = self.actions(
                        &contract,
                        &collections,
                        Some(collection),
                        record,
                        &mut choices,
                    )?;
                    page["record"] = json!({
                        "id": id,
                        "title": label(fields, record),
                        "values": values,
                        "actions": actions,
                    });
                }
            }
            let mut options = json!({"limit": PAGE});
            if let Some(search) = args["search"]
                .as_str()
                .map(str::trim)
                .filter(|s| !s.is_empty())
            {
                options["search"] = json!(search);
            }
            let found = self.query(collection, &options)?;
            if found.get("error").is_some() {
                return Ok(found);
            }
            let mut rows = vec![];
            for record in found["items"].as_array().into_iter().flatten() {
                let values = self.values(&collections, fields, record, &mut choices)?;
                let title = label(fields, record);
                let detail: Vec<&str> = values
                    .iter()
                    .filter_map(|v| v["text"].as_str())
                    .filter(|text| *text != title && !text.contains('\n'))
                    .take(3)
                    .collect();
                rows.push(
                    json!({"id": record["id"], "title": title, "detail": detail.join(" · ")}),
                );
            }
            page["rows"] = json!(rows);
            page["total"] = found["total"].clone();
        }
        page["actions"] =
            json!(self.actions(&contract, &collections, None, &Value::Null, &mut choices)?);
        Ok(page)
    }

    /// A record's filled fields as `{title, text}`, in the contract's order.
    fn values(
        &mut self,
        collections: &Map<String, Value>,
        fields: &Value,
        record: &Value,
        choices: &mut Choices,
    ) -> Result<Vec<Value>> {
        let mut values = vec![];
        for (name, field) in ordered(fields) {
            let value = &record[name];
            let text = match (field["type"].as_str(), value) {
                (_, Value::Null) => continue,
                (Some("reference"), _) => self
                    .choices(collections, field, choices)?
                    .iter()
                    .find(|choice| choice["id"] == *value)
                    .map_or(json!("…"), |choice| choice["title"].clone()),
                // Edges own the words for yes and no.
                (_, Value::Bool(_)) => {
                    values.push(json!({"title": field["title"], "flag": value}));
                    continue;
                }
                (_, Value::Number(number)) => json!(number.to_string()),
                (_, value) => value.clone(),
            };
            values.push(json!({"title": field["title"], "text": text}));
        }
        Ok(values)
    }

    /// The actions of one record, or of none, each with its form. People who
    /// can't act get none.
    fn actions(
        &mut self,
        contract: &Value,
        collections: &Map<String, Value>,
        on: Option<&String>,
        record: &Value,
        choices: &mut Choices,
    ) -> Result<Vec<Value>> {
        let mut actions = vec![];
        if contract["can_act"] != true {
            return Ok(actions);
        }
        for (id, action) in ordered(&contract["actions"]) {
            if action["record"].as_str() != on.map(String::as_str) {
                continue;
            }
            let mut fields = vec![];
            for (name, field) in ordered(&action["input"]) {
                let options = match field["type"].as_str() {
                    Some("reference") => json!(self.choices(collections, field, choices)?),
                    Some("enum") => field["values"]
                        .as_array()
                        .into_iter()
                        .flatten()
                        .map(|value| json!({"id": value, "title": value}))
                        .collect(),
                    _ => json!([]),
                };
                // A field the record has but leaves empty was emptied: its
                // default would fill it again.
                let held = on.is_some_and(|on| !collections[on]["fields"][name].is_null());
                let value = match (&record[name], held) {
                    (Value::Null, false) => &field["default"],
                    (value, _) => value,
                };
                let value = match value {
                    Value::Number(number) => json!(number.to_string()),
                    value => value.clone(),
                };
                fields.push(json!({
                    "name": name, "title": field["title"], "type": field["type"],
                    "required": field["required"] == true, "value": value, "options": options,
                }));
            }
            actions.push(json!({
                "id": id, "title": action["title"], "version": contract["version"],
                "destructive": action["destructive"] == true, "fields": fields,
            }));
        }
        Ok(actions)
    }

    fn choices(
        &mut self,
        collections: &Map<String, Value>,
        field: &Value,
        read: &mut Choices,
    ) -> Result<Vec<Value>> {
        let target = field["collection"].as_str().unwrap_or_default();
        if let Some((_, found)) = read.iter().find(|(name, _)| name == target) {
            return Ok(found.clone());
        }
        let Some(schema) = collections.get(target) else {
            return Ok(vec![]);
        };
        let found = self.query(target, &json!({"limit": CHOICES}))?;
        let found = choices_in(&found, &schema["fields"]);
        read.push((target.to_owned(), found.clone()));
        Ok(found)
    }

    /// Makes what the record refers to a choice even when it isn't among the
    /// first ones, so that a form can't lose it.
    fn hold(
        &mut self,
        collections: &Map<String, Value>,
        fields: &Value,
        record: &Value,
        read: &mut Choices,
    ) -> Result<()> {
        for (name, field) in ordered(fields) {
            let target = field["collection"].as_str().unwrap_or_default();
            let (Some("reference"), Some(id), Some(schema)) = (
                field["type"].as_str(),
                record[name].as_str(),
                collections.get(target),
            ) else {
                continue;
            };
            let known = self.choices(collections, field, read)?;
            if known.iter().any(|choice| choice["id"] == id) {
                continue;
            }
            let found = self.query(target, &json!({"where": {"id": id}, "limit": 1}))?;
            let held = choices_in(&found, &schema["fields"]);
            if let Some((_, choices)) = read.iter_mut().find(|(name, _)| name == target) {
                choices.extend(held);
            }
        }
        Ok(())
    }
}

type Choices = Vec<(String, Vec<Value>)>;

fn choices_in(page: &Value, fields: &Value) -> Vec<Value> {
    page["items"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|item| json!({"id": item["id"], "title": label(fields, item)}))
        .collect()
}

/// Many keyboards write 12,5. With a comma before exactly three digits nobody
/// can tell a decimal from thousands, so those are refused.
fn number(text: &str) -> Option<f64> {
    let text = text.trim();
    if text
        .rsplit_once(',')
        .is_some_and(|(_, digits)| digits.len() == 3)
    {
        return None;
    }
    text.replace(',', ".")
        .parse::<f64>()
        .ok()
        .filter(|n| n.is_finite())
}

/// The contract keys everything by name; `position` is the order people see.
fn ordered(named: &Value) -> Vec<(&String, &Value)> {
    let mut entries: Vec<_> = named.as_object().into_iter().flatten().collect();
    entries.sort_by_key(|(_, value)| value["position"].as_u64());
    entries
}

/// Turns what a form's controls hold into an action's input: numbers from their
/// text, and nothing for what was left empty.
fn form_input(action: &Value, values: &Value, record: Option<&str>) -> Result<Value> {
    let mut input = Map::new();
    for field in action["fields"].as_array().into_iter().flatten() {
        let name = text(field, "name")?;
        let value = match (&values[name], field["type"].as_str()) {
            (Value::Null, _) => continue,
            (Value::String(value), _) if value.trim().is_empty() => continue,
            (Value::String(value), Some("integer")) => value
                .trim()
                .parse::<i64>()
                .map(|n| json!(n))
                .map_err(|_| "Enter whole numbers without other characters.")?,
            (Value::String(value), Some("number")) => number(value)
                .map(|n| json!(n))
                .ok_or("Enter numbers such as 12.5.")?,
            (value, _) => value.clone(),
        };
        input.insert(name.to_owned(), value);
    }
    if let Some(id) = record {
        input.insert("id".into(), json!(id));
    }
    Ok(Value::Object(input))
}

/// What people recognize a record by: its name or title, else its first text.
fn label(fields: &Value, record: &Value) -> String {
    let texts = ordered(fields)
        .into_iter()
        .filter(|(_, field)| field["type"] == "string")
        .map(|(name, _)| name.as_str());
    ["name", "title"]
        .into_iter()
        .filter(|name| fields.get(*name).is_some())
        .chain(texts)
        .find_map(|name| record[name].as_str().filter(|text| !text.is_empty()))
        .unwrap_or("Untitled")
        .to_owned()
}

/// A refusal carries a sentence for the person, so it is an answer, not a failure.
fn answered((status, data): (u64, Value)) -> Result<Value> {
    match status {
        200..=299 => Ok(data),
        422 => Ok(json!({"error": data["message"].as_str().unwrap_or("The plugin refused this.")})),
        403 => Err("You can't change this organization's plugins."),
        401 => Err("Access denied"),
        404 => Err("This plugin has changed since you opened it. Open it again."),
        409 | 429 => Err("Many people are using this plugin right now. Try again."),
        _ => Err("The plugin didn't answer. Try again."),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::VecDeque;

    type Calls = Vec<(String, String, Option<Value>)>;
    struct Server {
        answers: VecDeque<Result<(u64, Value)>>,
        calls: Calls,
    }
    impl Transport for Server {
        fn send(&mut self, method: &str, url: Url, body: Option<Value>) -> Result<(u64, Value)> {
            self.calls.push((method.into(), url.to_string(), body));
            self.answers.pop_front().expect("unexpected request")
        }
    }

    fn run(
        operation: &str,
        args: Value,
        answers: Vec<Result<(u64, Value)>>,
    ) -> (Result<Value>, Calls) {
        let mut server = Server {
            answers: answers.into(),
            calls: vec![],
        };
        let base = Url::parse("https://luft.example/base/").unwrap();
        let result = call(&base, "team", operation, &args, &mut server);
        assert!(server.answers.is_empty(), "requests left out");
        (result, server.calls)
    }

    const ADA: &str = "11111111-1111-4111-8111-111111111111";
    const LOGIN: &str = "22222222-2222-4222-8222-222222222222";

    fn contract(can_act: bool) -> Value {
        json!({"id":"support","version":3,"can_act":can_act,"screen":null,"collections":{
            "customers":{"position":1,"title":"Customers","fields":{"name":{"position":0,"title":"Name","type":"string"}}},
            "tickets":{"position":0,"title":"Tickets","fields":{
                "title":{"position":0,"title":"Title","type":"string"},
                "status":{"position":1,"title":"Status","type":"enum","values":["open","closed"]},
                "customer":{"position":2,"title":"Customer","type":"reference","collection":"customers"},
                "urgent":{"position":3,"title":"Urgent","type":"boolean"},
                "votes":{"position":4,"title":"Votes","type":"integer"}}}},
          "actions":{
            "create":{"position":0,"title":"Create ticket","input":{
                "title":{"position":0,"title":"Title","type":"string","required":true},
                "customer":{"position":1,"title":"Customer","type":"reference","collection":"customers"}}},
            "remove":{"position":2,"title":"Delete","record":"tickets","destructive":true,"input":{}},
            "edit":{"position":1,"title":"Edit","record":"tickets","input":{"votes":{"position":0,"title":"Votes","type":"integer","default":0}}}}})
    }

    fn found(items: Value) -> Result<(u64, Value)> {
        let total = items.as_array().unwrap().len();
        Ok((200, json!({"items":items,"total":total,"offset":0})))
    }

    fn ticket() -> Value {
        json!({"id":LOGIN,"title":"Login broken","status":"open","customer":ADA,"urgent":true,"votes":4})
    }

    #[test]
    fn a_page_is_ready_to_draw_without_the_plugins_own_screen() {
        let customers = found(json!([{"id":ADA,"name":"Ada"}]));
        let (page, calls) = run(
            "plugin_page",
            json!({"id":"support","collection":"tickets","record":LOGIN,"search":" log "}),
            vec![
                Ok((200, contract(true))),
                found(json!([ticket()])),
                customers,
                found(json!([ticket()])),
            ],
        );
        let page = page.unwrap();
        assert_eq!(
            calls[0].1,
            "https://luft.example/base/api/accounts/team/plugins/support"
        );
        assert_eq!(calls[3].2.as_ref().unwrap()["search"], "log");
        assert_eq!(
            page["rows"],
            json!([{"id":LOGIN,"title":"Login broken","detail":"open · Ada · 4"}])
        );
        assert_eq!(page["record"]["title"], "Login broken");
        assert_eq!(
            page["record"]["values"][2],
            json!({"title":"Customer","text":"Ada"})
        );
        assert_eq!(
            page["record"]["values"][3],
            json!({"title":"Urgent","flag":true})
        );
        // Record actions start from the record; the others stay on the collection.
        assert_eq!(page["record"]["actions"][0]["fields"][0]["value"], "4");
        assert_eq!(page["record"]["actions"][1]["destructive"], true);
        // Submitting it says which version the person agreed to.
        assert_eq!(page["record"]["actions"][1]["version"], 3);
        assert_eq!(page["actions"].as_array().unwrap().len(), 1);
        assert_eq!(
            page["actions"][0]["fields"][1]["options"],
            json!([{"id":ADA,"title":"Ada"}])
        );
    }

    #[test]
    fn readers_get_no_actions_and_a_name_only_plugin_is_empty() {
        let (page, _) = run(
            "plugin_page",
            json!({"id":"support"}),
            vec![Ok((200, contract(false))), found(json!([]))],
        );
        let page = page.unwrap();
        assert_eq!(page["collection"], "tickets");
        assert_eq!(page["actions"], json!([]));

        let (page, _) = run(
            "plugin_page",
            json!({"id":"support"}),
            vec![Ok((404, json!({"code":"not_found"})))],
        );
        assert_eq!(page.unwrap(), json!({"empty":true}));
    }

    #[test]
    fn a_lost_answer_is_repeated_with_the_same_request() {
        for lost in [Err("Network unavailable"), Ok((503, Value::Null))] {
            let (result, calls) = run(
                "plugin_act",
                json!({"id":"support","action":"edit","input":{"id":LOGIN}}),
                vec![lost, Ok((200, json!({"result":{"votes":5}})))],
            );
            assert_eq!(result.unwrap(), json!({"ok":true,"result":{"votes":5}}));
            assert!(calls[0].1.ends_with("/plugins/support/actions/edit"));
            assert_eq!(calls[0].2, calls[1].2);
        }
        let (result, _) = run(
            "plugin_act",
            json!({"id":"support","action":"edit","input":{}}),
            vec![Ok((422, json!({"message":"The ticket is closed."})))],
        );
        assert_eq!(result.unwrap(), json!({"error":"The ticket is closed."}));
    }

    /// The person taps the button again after "The plugin didn't answer".
    #[test]
    fn trying_the_same_again_after_no_answer_is_the_same_request() {
        let act = |votes: u64, answers| {
            let (result, calls) = run(
                "plugin_act",
                json!({"id":"retried","action":"edit","version":3,"input":{"votes":votes}}),
                answers,
            );
            let body = calls.last().unwrap().2.clone().unwrap();
            assert_eq!(body["version"], 3);
            (result, body["request_id"].clone())
        };
        let lost = || Err("Network unavailable");
        let ran = || Ok((200, json!({"result":null})));
        let (result, first) = act(1, vec![lost(), lost()]);
        assert!(result.is_err());
        // Being refused a turn says nothing about the earlier try either.
        assert_eq!(act(1, vec![Ok((429, Value::Null))]).1, first);
        assert_ne!(act(2, vec![ran()]).1, first);
        assert_eq!(act(1, vec![ran()]).1, first);
        // It went through, so the next one is meant as another.
        assert_ne!(act(1, vec![ran()]).1, first);
    }

    #[test]
    fn a_form_keeps_a_reference_beyond_the_first_choices() {
        let mut contract = contract(true);
        contract["actions"]["edit"]["input"]["customer"] = json!(
            {"position":1,"title":"Customer","type":"reference","collection":"customers"});
        let other = json!([{"id":LOGIN,"name":"Bob"}]);
        let mut ticket = ticket();
        ticket["votes"] = Value::Null;
        let (page, _) = run(
            "plugin_page",
            json!({"id":"support","record":LOGIN}),
            vec![
                Ok((200, contract)),
                found(json!([ticket])),
                found(other),
                found(json!([{"id":ADA,"name":"Ada"}])),
                found(json!([])),
            ],
        );
        let fields = page.unwrap()["record"]["actions"][0]["fields"].clone();
        let field = &fields[1];
        assert_eq!(field["value"], ADA);
        // Votes was emptied, so the form doesn't offer its default.
        assert_eq!(fields[0]["value"], Value::Null);
        assert_eq!(field["options"][1], json!({"id":ADA,"title":"Ada"}));
    }

    #[test]
    fn forms_send_typed_values_and_leave_out_empty_ones() {
        let action = json!({"fields":[
            {"name":"votes","type":"integer"},{"name":"score","type":"number"},
            {"name":"title","type":"string"},{"name":"note","type":"text"},{"name":"urgent","type":"boolean"}]});
        assert_eq!(
            form_input(
                &action,
                &json!({"votes":" 7 ","score":"1,5","title":"007","note":"  ","urgent":false}),
                Some(LOGIN)
            )
            .unwrap(),
            json!({"votes":7,"score":1.5,"title":"007","urgent":false,"id":LOGIN})
        );
        assert!(form_input(&action, &json!({"votes":"7.5"}), None).is_err());
        for unclear in ["NaN", "1,234", "1.234,5", "12 kg"] {
            assert!(form_input(&action, &json!({"score":unclear}), None).is_err());
        }
    }
}
