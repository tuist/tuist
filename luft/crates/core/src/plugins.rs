//! Organization plugins, for now a name and an icon that edges list beside the
//! workspace's sections. The last list per account is kept for offline use.
use crate::{
    Transport,
    request::{Result, segment},
};
use serde_json::{Value, json};
use tuist_oauth::endpoint;
use url::Url;

/// Every edge draws each of these. `LuftServer.Plugins` accepts the same names.
pub const ICONS: [&str; 16] = [
    "puzzle",
    "chart",
    "calendar",
    "chat",
    "check",
    "document",
    "folder",
    "globe",
    "heart",
    "lightbulb",
    "money",
    "people",
    "star",
    "support",
    "tag",
    "wrench",
];

const REFRESH_SECONDS: u64 = 15;

pub(crate) struct Sync;

impl crate::sync::Feature for Sync {
    fn operations(&self) -> &'static [&'static str] {
        &["plugins"]
    }

    fn cached(
        &self,
        store: &mut crate::store::Store,
        account: &str,
        _request: &crate::sync::Request,
        _now: i64,
    ) -> Result<Value> {
        Ok(store.plugins(account)?.unwrap_or(Value::Null))
    }

    fn present(&self, result: Result<Value>) -> Result<Value> {
        refused(result)
    }

    /// A failed read shows the last list. A store that can't save mustn't hide the answer.
    fn record(
        &self,
        store: &mut crate::store::Store,
        account: &str,
        _request: &crate::sync::Request,
        result: Result<Value>,
        _now: i64,
        _version: Option<u64>,
    ) -> Result<Value> {
        match result {
            Ok(list) => {
                let _ = store.save_plugins(account, &list);
                Ok(list)
            }
            Err(error) => store.plugins(account).ok().flatten().ok_or(error),
        }
    }

    fn load(
        &self,
        server: &Url,
        account: &str,
        _request: &crate::sync::Request,
        _now: i64,
        transport: &mut dyn Transport,
    ) -> Result<Value> {
        call(server, account, transport)
    }
}

/// The account's plugins as `{plugins:[{id,name,icon}],refresh_after_seconds}`.
/// Someone who lost access has none, and neither does a server without plugins.
pub fn call(server: &Url, handle: &str, transport: &mut dyn Transport) -> Result<Value> {
    if !segment(handle) {
        return Err("Invalid account");
    }
    let url = endpoint(server, &format!("api/accounts/{handle}/plugins"));
    refused(
        transport
            .send("GET", url, None)
            .and_then(|(status, data)| match status {
                200..=299 => present(&data),
                401 | 403 | 404 => Ok(none()),
                _ => Err("Could not load plugins"),
            }),
    )
}

fn refused(result: Result<Value>) -> Result<Value> {
    match result {
        Err(
            "Credentials rejected"
            | "Sign in required"
            | "Access denied"
            | "Sign in again to continue",
        ) => Ok(none()),
        other => other,
    }
}

fn none() -> Value {
    json!({"plugins":[],"refresh_after_seconds":REFRESH_SECONDS})
}

/// A newer server may name icons this build doesn't have; those show the first one.
fn present(data: &Value) -> Result<Value> {
    let plugins: Vec<_> = data["plugins"]
        .as_array()
        .ok_or("Invalid plugins response")?
        .iter()
        .filter_map(|plugin| {
            let id = plugin["id"].as_str().filter(|id| !id.is_empty())?;
            let name = plugin["name"].as_str().filter(|name| !name.is_empty())?;
            let icon = plugin["icon"]
                .as_str()
                .filter(|icon| ICONS.contains(icon))
                .unwrap_or(ICONS[0]);
            Some(json!({"id":id,"name":name,"icon":icon}))
        })
        .collect();
    Ok(json!({"plugins":plugins,"refresh_after_seconds":REFRESH_SECONDS}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        store::Store,
        sync::{Feature, Request},
    };

    struct Answer(Result<(u64, Value)>);
    impl Transport for Answer {
        fn send(&mut self, method: &str, url: Url, body: Option<Value>) -> Result<(u64, Value)> {
            assert_eq!((method, body), ("GET", None));
            assert_eq!(
                url.as_str(),
                "https://luft.example/base/api/accounts/team/plugins"
            );
            self.0.clone()
        }
    }

    fn read(store: &mut Store, account: &str, answer: Result<(u64, Value)>) -> Result<Value> {
        let server = Url::parse("https://luft.example/base/").unwrap();
        let request = Request {
            operation: "plugins".into(),
            args: json!({}),
        };
        let result = Sync.load(&server, "team", &request, 0, &mut Answer(answer));
        let result = Sync.present(result);
        Sync.record(store, account, &request, result, 0, None)
    }

    #[test]
    fn keeps_the_last_list_through_failures_but_not_lost_access() {
        let (mut store, _) = Store::open(":memory:").unwrap();
        let request = Request {
            operation: "plugins".into(),
            args: json!({}),
        };
        assert!(read(&mut store, "team", Err("Network unavailable")).is_err());

        let answer = json!({"plugins":[
            {"id":"sales","name":"Sales","icon":"chart"},
            {"id":"new","name":"New","icon":"hologram","screen":"home"},
            {"id":"broken","icon":"chart"}
        ]});
        let shown = read(&mut store, "team", Ok((200, answer))).unwrap();
        assert_eq!(
            shown["plugins"],
            json!([
                {"id":"sales","name":"Sales","icon":"chart"},
                {"id":"new","name":"New","icon":"puzzle"}
            ])
        );

        for failure in [Err("Network unavailable"), Ok((503, Value::Null))] {
            assert_eq!(read(&mut store, "team", failure).unwrap(), shown);
        }
        assert_eq!(Sync.cached(&mut store, "team", &request, 0), Ok(shown));
        assert_eq!(
            Sync.cached(&mut store, "other", &request, 0),
            Ok(Value::Null)
        );

        for refusal in [Err("Access denied"), Ok((404, Value::Null))] {
            let answer = json!({"plugins":[{"id":"a","name":"A","icon":"tag"}]});
            read(&mut store, "team", Ok((200, answer))).unwrap();
            read(&mut store, "team", refusal).unwrap();
            let kept = Sync.cached(&mut store, "team", &request, 0).unwrap();
            assert_eq!(kept["plugins"], json!([]));
        }
    }
}
