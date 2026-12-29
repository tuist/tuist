//! The person's AI subscriptions (Claude, ChatGPT) at
//! `/api/me/ai-subscriptions`, which the Luft server keeps:
//! threads run on a connected ChatGPT subscription. Every screen that shows
//! them follows the `ai_subscriptions` live socket (`crate::live`), so a
//! subscription connected anywhere shows at once.
use serde_json::{Value, json};
use tuist_oauth::endpoint;
use url::Url;

use crate::request::{Result, Transport, successful, text};

pub(crate) const UNAVAILABLE: &str = "AI subscriptions are not available for this account.";
pub(crate) const NAME_REFUSED: &str = "Use a name of at most 60 characters on one line.";
const NAME_MAX: usize = 60;
pub(crate) const CLAUDE_TOKEN_REFUSED: &str =
    "That is not a Claude subscription token. Paste the token `claude setup-token` prints.";

/// Runs `ai_subscriptions`, `connect_claude`, `start_chatgpt_login`,
/// `poll_chatgpt_login`, `cancel_chatgpt_login`, `rename_ai_subscription` or
/// `disconnect_ai_subscription`
/// (see the crate README) on `server`. Changes answer with the whole list, as
/// `ai_subscriptions` does, except the ChatGPT sign-in steps, which answer
/// with the sign-in and its status (`pending`, `connected`, or `failed` once
/// it can't connect anymore).
pub fn call(
    server: &Url,
    operation: &str,
    args: &Value,
    transport: &mut dyn Transport,
) -> Result<Value> {
    let url = |path: &str| endpoint(server, &format!("api/me/ai-subscriptions{path}"));
    let login_id = || {
        text(args, "login_id").and_then(|id| {
            if id.is_empty() || id.len() > 200 {
                Err("Invalid sign-in")
            } else {
                Ok(id)
            }
        })
    };
    let (status, data) = match operation {
        "ai_subscriptions" => transport.send("GET", url(""), None)?,
        "connect_claude" => {
            let token = text(args, "token")?.trim();
            if token.is_empty() {
                return Err(CLAUDE_TOKEN_REFUSED);
            }
            transport.send("PUT", url("/claude"), Some(json!({"token": token})))?
        }
        "start_chatgpt_login" => transport.send("POST", url("/chatgpt/login"), None)?,
        "poll_chatgpt_login" => {
            let body = json!({"login_id": login_id()?});
            transport.send("POST", url("/chatgpt/login/poll"), Some(body))?
        }
        "cancel_chatgpt_login" => {
            let mut cancel = url("/chatgpt/login");
            cancel
                .query_pairs_mut()
                .append_pair("login_id", login_id()?);
            transport.send("DELETE", cancel, None)?
        }
        "rename_ai_subscription" => {
            let id = subscription_id(args)?;
            let name = args["name"]
                .as_str()
                .ok_or("Missing required argument")?
                .trim();
            if name.chars().count() > NAME_MAX || name.chars().any(char::is_control) {
                return Err(NAME_REFUSED);
            }
            transport.send("PATCH", url(&format!("/{id}")), Some(json!({"name": name})))?
        }
        "disconnect_ai_subscription" => {
            let id = subscription_id(args)?;
            transport.send("DELETE", url(&format!("/{id}")), None)?
        }
        _ => return Err("Unknown operation"),
    };
    let result = match (operation, status) {
        ("connect_claude", 422) => Err(CLAUDE_TOKEN_REFUSED),
        ("rename_ai_subscription", 422) => Err(NAME_REFUSED),
        ("start_chatgpt_login", 429) => {
            Err("Too many ChatGPT sign-in attempts. Try again in a few minutes.")
        }
        ("start_chatgpt_login", 503) => Err("ChatGPT sign-in is not available on this server."),
        ("start_chatgpt_login", 502) => Err("OpenAI could not start the sign-in. Try again."),
        // Expired or refused at OpenAI: polling again can't help.
        ("poll_chatgpt_login", 410 | 502) => Ok(json!({"status": "failed"})),
        ("cancel_chatgpt_login", 404) => Ok(Value::Null),
        (_, 404) => Err(UNAVAILABLE),
        _ => successful((status, data)),
    };
    match operation {
        "ai_subscriptions"
        | "connect_claude"
        | "rename_ai_subscription"
        | "disconnect_ai_subscription" => result.map(listed),
        _ => result,
    }
}

/// A subscription's ID, a UUID, so it can only name one path segment.
fn subscription_id(args: &Value) -> Result<&str> {
    let id = text(args, "id")?;
    let uuid = id.len() == 36
        && id.char_indices().all(|(i, c)| match i {
            8 | 13 | 18 | 23 => c == '-',
            _ => c.is_ascii_hexdigit(),
        });
    if uuid {
        Ok(id)
    } else {
        Err("Unknown subscription")
    }
}

/// What Account settings shows from the server's answer: every subscription
/// in the order it was added, each with its ID, provider, the name the person
/// gave it (null for none), the account it signed in as (null when unknown, as
/// for every Claude token) and whether threads run on it; then the providers a
/// subscription can be added for. A person may add several of a provider.
fn listed(data: Value) -> Value {
    let Some(connections) = data["connections"].as_array() else {
        return data;
    };
    let text = |value: &Value| {
        value
            .as_str()
            .filter(|text| !text.is_empty())
            .map(str::to_owned)
    };
    let subscriptions: Vec<Value> = connections
        .iter()
        .filter(|item| item["connected"] == true)
        .map(|item| {
            json!({
                "id": item["id"],
                "provider": item["provider"],
                "name": text(&item["name"]),
                "account": text(&item["account"]),
                "runs_threads": item["runs_threads"] == true,
            })
        })
        .collect();
    let available: Vec<Value> = data["providers"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(|item| item["login_available"] != false)
        .map(|item| json!({"provider": item["provider"]}))
        .collect();
    json!({"subscriptions": subscriptions, "available": available})
}
