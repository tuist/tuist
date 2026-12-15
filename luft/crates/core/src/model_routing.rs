//! The person's model routing at `/api/me/model-routing`, which the Luft
//! server keeps: for each route, the ChatGPT subscription, model and
//! reasoning effort it runs on, or Auto for Luft's default. Routes are
//! `threads`, which a new thread keeps for its whole life, and `home`, the
//! Home briefing. A run never moves to another subscription: when the one a
//! route pins is disconnected, its runs fail until the person picks another.
//! Screens follow the `ai_subscriptions` live socket, on which the server
//! announces routing changes too.
use serde_json::{Value, json};
use tuist_oauth::endpoint;
use url::Url;

use crate::request::{Result, Transport, is_uuid, successful};

pub(crate) const UNAVAILABLE: &str = "Model routing is not available for this account.";
pub(crate) const REFUSED: &str = "That subscription can't run this model or effort.";
const ROUTES: [&str; 2] = ["threads", "home"];
const DISCONNECTED: &str =
    "The subscription this uses was disconnected. It won't run until you choose another.";

/// Runs `model_routing` or `set_model_route` (see the crate README) on
/// `server`. Both answer with every route as Account settings shows it.
///
/// `set_model_route` takes the `route` and only what changed: `subscription_id`,
/// `model` or `effort`, null for Auto. Another subscription may not offer the
/// model or effort, so changing the subscription sets both back to Auto unless
/// they are given too; a model that can't run at the effort sets it back to
/// Auto.
pub fn call(
    server: &Url,
    operation: &str,
    args: &Value,
    transport: &mut dyn Transport,
) -> Result<Value> {
    let url = |path: &str| endpoint(server, &format!("api/me/model-routing{path}"));
    let get = |transport: &mut dyn Transport| refused(transport.send("GET", url(""), None)?);
    match operation {
        "model_routing" => get(transport).map(|data| shaped(&data)),
        "set_model_route" => {
            let route = args["route"]
                .as_str()
                .filter(|route| ROUTES.contains(route))
                .ok_or("Unknown route")?;
            let given = |key: &str| match args.get(key) {
                None => Ok(None),
                Some(Value::Null) => Ok(Some(Value::Null)),
                Some(Value::String(value)) if (1..=100).contains(&value.len()) => {
                    Ok(Some(json!(value)))
                }
                Some(_) => Err("Invalid argument"),
            };
            let (subscription, model, effort) =
                (given("subscription_id")?, given("model")?, given("effort")?);
            if let Some(Value::String(id)) = &subscription
                && !is_uuid(id)
            {
                return Err("Unknown subscription");
            }
            let current = get(transport)?;
            let saved = routes(&current)
                .find(|item| item["route"] == route)
                .cloned()
                .unwrap_or(Value::Null);
            let moved = subscription
                .as_ref()
                .is_some_and(|id| *id != saved["subscription_id"]);
            let keep = |change: Option<Value>, key: &str| {
                change.unwrap_or_else(|| {
                    if moved {
                        Value::Null
                    } else {
                        saved[key].clone()
                    }
                })
            };
            let model = keep(model, "model");
            let mut effort = keep(effort, "effort");
            if !effort.is_null() && !moved {
                let runs = model_efforts(&current, &saved, model.as_str());
                if runs.is_some_and(|runs| !runs.contains(&effort)) {
                    effort = Value::Null;
                }
            }
            let body = json!({
                "subscription_id": keep(subscription, "subscription_id"),
                "model": model,
                "effort": effort,
            });
            refused(transport.send("PUT", url(&format!("/{route}")), Some(body))?)
                .map(|data| shaped(&data))
        }
        _ => Err("Unknown operation"),
    }
}

fn refused((status, data): (u64, Value)) -> Result<Value> {
    match status {
        404 => Err(UNAVAILABLE),
        422 => Err(REFUSED),
        _ => successful((status, data)),
    }
}

fn routes(data: &Value) -> impl Iterator<Item = &Value> {
    data["routes"].as_array().into_iter().flatten()
}

/// The efforts `model` (the default when None) runs at in the route's
/// catalog, or None when the catalog doesn't list it.
fn model_efforts<'a>(
    data: &'a Value,
    route: &'a Value,
    model: Option<&str>,
) -> Option<&'a Vec<Value>> {
    let model = model.or(data["default_model"].as_str())?;
    route["models"]
        .as_array()?
        .iter()
        .find(|item| item["id"] == model)?["efforts"]
        .as_array()
}

/// What Account settings shows: each route with its title, a one-line
/// summary of what it runs on, a warning when its subscription was
/// disconnected, and the choices for its subscription, model and effort, each
/// starting with Auto (id null), labeled with what Auto runs on now.
/// `available` is false until a ChatGPT subscription is connected.
fn shaped(data: &Value) -> Value {
    let subscriptions: Vec<&Value> = data["subscriptions"]
        .as_array()
        .into_iter()
        .flatten()
        .collect();
    let subscription_label = |item: &Value| {
        [&item["name"], &item["account"]]
            .into_iter()
            .find_map(|value| value.as_str().filter(|text| !text.is_empty()))
            .unwrap_or("ChatGPT")
            .to_owned()
    };
    let default_model = data["default_model"].as_str().unwrap_or_default();
    let default_effort = data["default_effort"].as_str().unwrap_or("low");
    let shaped: Vec<Value> = routes(data)
        .map(|route| {
            let pinned = route["subscription_id"].as_str();
            let available = route["subscription_available"] != false;
            let catalog: Vec<&Value> = route["models"].as_array().into_iter().flatten().collect();
            let model_label = |id: &str| {
                catalog
                    .iter()
                    .find(|item| item["id"] == id)
                    .and_then(|item| item["name"].as_str())
                    .unwrap_or(id)
                    .to_owned()
            };

            // Menus are narrow, so a subscription's account goes on a
            // second line under its name rather than standing in for it.
            let first = subscriptions.first();
            let mut subscription_choices = vec![detailed(
                Value::Null,
                &auto(first.map(|item| named(item))),
                first.map_or(&Value::Null, |item| &item["account"]),
            )];
            subscription_choices.extend(
                subscriptions
                    .iter()
                    .map(|item| detailed(item["id"].clone(), &named(item), &item["account"])),
            );
            if let (Some(id), false) = (pinned, available) {
                subscription_choices.push(choice(json!(id), "Disconnected subscription"));
            }
            let subscription = match pinned {
                Some(id) => subscriptions
                    .iter()
                    .find(|item| item["id"] == id)
                    .map_or("Disconnected subscription".to_owned(), |item| {
                        subscription_label(item)
                    }),
                None => subscriptions
                    .first()
                    .map_or("ChatGPT".to_owned(), |item| subscription_label(item)),
            };

            let model = route["model"].as_str();
            let mut model_choices =
                vec![choice(Value::Null, &auto(Some(model_label(default_model))))];
            model_choices.extend(catalog.iter().map(|item| {
                choice(
                    item["id"].clone(),
                    &model_label(item["id"].as_str().unwrap_or_default()),
                )
            }));
            if let Some(id) = model
                && !catalog.iter().any(|item| item["id"] == id)
            {
                model_choices.push(choice(json!(id), id));
            }

            // The route's efforts, narrowed to the ones its model runs at.
            let runs = model_efforts(data, route, model);
            let effort = route["effort"].as_str();
            let mut effort_choices = vec![choice(
                Value::Null,
                &auto(Some(effort_label(default_effort))),
            )];
            effort_choices.extend(
                route["efforts"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter(|id| runs.is_none_or(|runs| runs.contains(id)) || effort == id.as_str())
                    .map(|id| choice(id.clone(), &effort_label(id.as_str().unwrap_or_default()))),
            );

            let summary = [
                subscription,
                model_label(model.unwrap_or(default_model)),
                effort_label(effort.unwrap_or(default_effort)),
            ]
            .join(" · ");
            let (title, detail) = match route["route"].as_str() {
                Some("home") => ("Home Briefing", "Writes the summary at the top of Home."),
                _ => ("New Threads", "Threads keep what they started on."),
            };
            json!({
                "route": route["route"],
                "title": title,
                "detail": detail,
                "summary": summary,
                "warning": if available { Value::Null } else { json!(DISCONNECTED) },
                "subscription_id": route["subscription_id"],
                "model": route["model"],
                "effort": route["effort"],
                "subscriptions": subscription_choices,
                "models": model_choices,
                "efforts": effort_choices,
            })
        })
        .collect();
    json!({"available": !subscriptions.is_empty(), "routes": shaped})
}

fn choice(id: Value, label: &str) -> Value {
    json!({"id": id, "label": label})
}

/// A subscription choice: `label` is the name the person gave it, or
/// ChatGPT, and `detail` the account it signed in as (null when unknown).
fn detailed(id: Value, label: &str, account: &Value) -> Value {
    let detail = account.as_str().filter(|text| !text.is_empty());
    json!({"id": id, "label": label, "detail": detail})
}

fn named(item: &Value) -> String {
    item["name"]
        .as_str()
        .filter(|name| !name.is_empty())
        .unwrap_or("ChatGPT")
        .to_owned()
}

fn auto(now: Option<String>) -> String {
    now.map_or("Auto".to_owned(), |now| format!("Auto ({now})"))
}

fn effort_label(effort: &str) -> String {
    match effort {
        "xhigh" => "Extra High".to_owned(),
        other => {
            let mut chars = other.chars();
            chars
                .next()
                .map(|first| first.to_uppercase().chain(chars).collect())
                .unwrap_or_default()
        }
    }
}
