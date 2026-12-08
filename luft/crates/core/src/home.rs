//! Private attention snapshots are network-only, never written to the thread store.
use crate::{
    Transport,
    request::{Result, segment},
    threads::parse_time,
};
use serde_json::{Value, json};
use tuist_oauth::endpoint;
use url::Url;

/// Attention data deliberately opts out of persistence and speculative loading.
pub(crate) struct Sync;

impl crate::sync::Feature for Sync {
    fn operations(&self) -> &'static [&'static str] {
        &["home"]
    }
    fn uses_store(&self) -> bool {
        false
    }

    fn present(&self, result: Result<Value>) -> Result<Value> {
        result.or_else(read_error)
    }

    fn load(
        &self,
        server: &Url,
        account: &str,
        _request: &crate::sync::Request,
        now: i64,
        transport: &mut dyn Transport,
    ) -> Result<Value> {
        call(server, account, false, now, transport)
    }
}

pub fn call(
    server: &Url,
    handle: &str,
    refresh: bool,
    now: i64,
    transport: &mut dyn Transport,
) -> Result<Value> {
    if !segment(handle) {
        return Err("Invalid account");
    }
    let response = transport.send(
        if refresh { "POST" } else { "GET" },
        endpoint(server, &format!("api/accounts/{handle}/home")),
        None,
    );
    let (status, data) = match response {
        Err(error) => return read_error(error),
        other => other?,
    };
    match status {
        200..=299 => present(&data, now),
        401 | 403 => Ok(sign_in_required()),
        404 | 503 => Ok(unavailable()),
        _ => Err("Could not load Home"),
    }
}

pub fn unavailable() -> Value {
    json!({"status":"unavailable", "snapshot":null,"refresh_after_seconds":60})
}

pub fn sign_in_required() -> Value {
    json!({"status":"unavailable", "reason":"sign_in_required", "snapshot":null,"refresh_after_seconds":60})
}

fn read_error(error: &'static str) -> Result<Value> {
    match error {
        "Credentials rejected"
        | "Sign in required"
        | "Access denied"
        | "Sign in again to continue" => Ok(sign_in_required()),
        _ => Err(error),
    }
}

fn timestamp(value: &str) -> Option<i64> {
    if value.ends_with('Z') {
        return parse_time(value);
    }
    let split = value.len().checked_sub(6)?;
    let offset = value.get(split..)?;
    let sign = match offset.as_bytes().first()? {
        b'+' => 1,
        b'-' => -1,
        _ => return None,
    };
    if offset.as_bytes().get(3) != Some(&b':') {
        return None;
    }
    let hours: i64 = offset.get(1..3)?.parse().ok()?;
    let minutes: i64 = offset.get(4..6)?.parse().ok()?;
    if hours > 23 || minutes > 59 {
        return None;
    }
    parse_time(&format!("{}Z", value.get(..split)?))?
        .checked_sub(sign * (hours * 3600 + minutes * 60))
}

/// Revalidate at display time too: delayed responses cannot extend a snapshot's life.
pub fn present(data: &Value, now: i64) -> Result<Value> {
    let status = data["status"]
        .as_str()
        .filter(|s| matches!(*s, "ready" | "refreshing" | "unavailable"))
        .ok_or("Invalid Home response")?;
    let retry = data["refresh_after_seconds"]
        .as_u64()
        .ok_or("Invalid Home response")?
        .clamp(1, 60);
    let mut result = json!({"status":status,"snapshot":null,"refresh_after_seconds":retry});
    if status == "unavailable" {
        if data["reason"] == "sign_in_required" {
            result["reason"] = json!("sign_in_required");
        }
        return Ok(result);
    }
    if !data["snapshot"].is_null() {
        let snapshot = &data["snapshot"];
        let generated = snapshot["generated_at"]
            .as_str()
            .and_then(timestamp)
            .ok_or("Invalid Home timestamp")?;
        let expires = snapshot["expires_at"]
            .as_str()
            .and_then(timestamp)
            .ok_or("Invalid Home timestamp")?
            .min(generated.saturating_add(1800));
        if generated > now || expires <= now || expires <= generated {
            result["status"] = json!("refreshing");
            return Ok(result);
        }
        let items = snapshot["items"].as_array().ok_or("Invalid Home items")?;
        let mut rows = Vec::new();
        for item in items {
            let id = item["thread_id"].as_str().ok_or("Invalid Home item")?;
            crate::navigation::Link::parse(&format!("/threads/{id}"))?;
            if !item["title"].is_string()
                || !item["summary"].is_string()
                || !matches!(
                    item["reason"].as_str(),
                    Some("mention" | "participation" | "carry_forward")
                )
                || !matches!(
                    item["priority"].as_str(),
                    Some("needs_you" | "worth_knowing")
                )
            {
                return Err("Invalid Home item");
            }
            rows.push(json!({"thread_id":id,"title":item["title"],"summary":item["summary"],"reason":item["reason"],"priority":item["priority"],"path":format!("/threads/{id}")}));
        }
        result["snapshot"] = json!({"generated_at":snapshot["generated_at"],"expires_at":snapshot["expires_at"],"briefing":briefing(&rows),"items":rows});
        if let Some(kind @ ("decision" | "blocker")) = items
            .iter()
            .find(|item| item["priority"] == "needs_you")
            .and_then(|item| item["lead_kind"].as_str())
        {
            result["snapshot"]["briefing"]["lead"]["lead_kind"] = json!(kind);
        }
        if !rows.is_empty()
            && let Some(opener) = snapshot["opener"].as_str().map(str::trim)
            && !opener.is_empty()
            && opener.chars().take(141).count() <= 140
            && !opener
                .chars()
                .any(|c| c.is_control() || matches!(c, '\u{2028}' | '\u{2029}'))
        {
            result["snapshot"]["briefing"]["opener"] = json!(opener);
        }
        result["expires_at_seconds"] = json!(expires);
    }
    Ok(result)
}

/// Shared editorial hierarchy; an informational update is never promoted into an ask.
pub fn briefing(rows: &[Value]) -> Value {
    let mut asks = rows.iter().filter(|row| row["priority"] == "needs_you");
    let lead = asks.next();
    let asks: Vec<_> = asks.collect();
    let updates: Vec<_> = rows
        .iter()
        .filter(|row| row["priority"] == "worth_knowing")
        .collect();
    json!({"lead":lead,"asks":asks,"updates":updates})
}

#[cfg(test)]
mod tests {
    use super::*;
    fn snapshot() -> Value {
        json!({"status":"refreshing","refresh_after_seconds":3,"snapshot":{"generated_at":"2026-11-28T10:00:00Z","expires_at":"2026-11-28T10:30:00Z","items":[{"thread_id":"00000000-0000-0000-0000-000000000001","title":"Review","summary":"Your input is requested","reason":"mention","priority":"needs_you"}]}})
    }
    struct Recording {
        status: u64,
        requests: Vec<(String, Url)>,
    }
    impl Transport for Recording {
        fn send(&mut self, method: &str, url: Url, body: Option<Value>) -> Result<(u64, Value)> {
            assert!(body.is_none());
            self.requests.push((method.into(), url));
            Ok((self.status, snapshot()))
        }
    }
    #[test]
    fn network_contract_and_error_states() {
        let server = Url::parse("https://luft.example/base/").unwrap();
        let now = timestamp("2026-11-28T10:05:00Z").unwrap();
        let mut transport = Recording {
            status: 200,
            requests: vec![],
        };
        assert_eq!(
            call(&server, "team", false, now, &mut transport).unwrap()["status"],
            "refreshing"
        );
        assert_eq!(
            transport.requests[0],
            (
                "GET".into(),
                Url::parse("https://luft.example/base/api/accounts/team/home").unwrap()
            )
        );
        call(&server, "team", true, now, &mut transport).unwrap();
        assert_eq!(transport.requests[1].0, "POST");
        for status in [401, 403, 404, 503] {
            transport.status = status;
            let data = call(&server, "team", false, now, &mut transport).unwrap();
            assert!(data["snapshot"].is_null());
            assert_eq!(data["status"], "unavailable");
            if status == 401 || status == 403 {
                assert_eq!(present(&data, now).unwrap()["reason"], "sign_in_required");
            }
        }
        transport.status = 500;
        assert!(call(&server, "team", false, now, &mut transport).is_err());
        let count = transport.requests.len();
        assert!(call(&server, "../other", false, now, &mut transport).is_err());
        assert_eq!(transport.requests.len(), count);
        assert_eq!(timestamp("2026-11-28T11:05:00+01:00"), Some(now));
        assert_eq!(timestamp("2026-11-28T09:05:00-01:00"), Some(now));
        assert_eq!(timestamp("2026-11-28T10:05:00+99:00"), None);
    }
    #[test]
    fn private_data_expires_even_when_server_claims_longer_lifetime() {
        let mut data = snapshot();
        let now = parse_time("2026-11-28T10:05:00Z").unwrap();
        assert_eq!(
            present(&data, now).unwrap()["snapshot"]["items"][0]["path"],
            "/threads/00000000-0000-0000-0000-000000000001"
        );
        data["snapshot"]["expires_at"] = json!("2026-11-28T12:00:00Z");
        assert!(present(&data, now + 1500).unwrap()["snapshot"].is_null());
        assert!(present(&data, now - 301).unwrap()["snapshot"].is_null());
        data["status"] = json!("unavailable");
        assert!(present(&data, now).unwrap()["snapshot"].is_null());
    }
    #[test]
    fn rejects_invalid_items_and_keeps_empty_distinct_from_unavailable() {
        let mut data = snapshot();
        let now = parse_time("2026-11-28T10:05:00Z").unwrap();
        data["snapshot"]["items"][0]["thread_id"] = json!("../profile");
        assert!(present(&data, now).is_err());
        data["snapshot"]["items"] = json!([]);
        assert!(
            present(&data, now).unwrap()["snapshot"]["items"]
                .as_array()
                .unwrap()
                .is_empty()
        );
    }

    #[test]
    fn briefing_preserves_priority_without_turning_updates_into_asks() {
        let mut data = snapshot();
        let now = parse_time("2026-11-28T10:05:00Z").unwrap();
        let ask = data["snapshot"]["items"][0].clone();
        let mut update = ask.clone();
        update["thread_id"] = json!("00000000-0000-0000-0000-000000000002");
        update["title"] = json!("An update, not an ask");
        update["priority"] = json!("worth_knowing");
        update["lead_kind"] = json!("decision");
        let mut second = ask.clone();
        second["thread_id"] = json!("00000000-0000-0000-0000-000000000003");
        second["title"] = json!("Second ask");
        second["lead_kind"] = json!("blocker");
        let mut ask = ask;
        ask["lead_kind"] = json!("decision");
        data["snapshot"]["opener"] = json!("The rollout needs your go-ahead.");
        data["snapshot"]["items"] = json!([update.clone(), ask, second]);
        let shown = present(&data, now).unwrap();
        let sections = &shown["snapshot"]["briefing"];
        assert_eq!(sections["lead"]["title"], "Review");
        assert_eq!(sections["lead"]["lead_kind"], "decision");
        assert_eq!(sections["opener"], "The rollout needs your go-ahead.");
        assert_eq!(sections["asks"][0]["title"], "Second ask");
        assert!(sections["asks"][0]["lead_kind"].is_null());
        assert_eq!(sections["updates"][0]["title"], "An update, not an ask");
        assert!(sections["updates"][0]["lead_kind"].is_null());
        data["snapshot"]["opener"] = json!("Bad\nformat");
        data["snapshot"]["items"][1]["lead_kind"] = json!("custom_html");
        let shown = present(&data, now).unwrap();
        let sections = &shown["snapshot"]["briefing"];
        assert_eq!(sections["lead"]["title"], "Review");
        assert!(sections["lead"]["lead_kind"].is_null());
        assert!(sections["opener"].is_null());
        data["snapshot"]["items"] = json!([update]);
        let shown = present(&data, now).unwrap();
        assert!(shown["snapshot"]["briefing"]["lead"].is_null());
        assert!(
            shown["snapshot"]["briefing"]["asks"]
                .as_array()
                .unwrap()
                .is_empty()
        );
    }
}
