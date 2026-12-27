use super::*;
use crate::THREADS_UNAVAILABLE;
use crate::ai_subscriptions::{
    CLAUDE_TOKEN_REFUSED, NAME_REFUSED, UNAVAILABLE as AI_SUBSCRIPTIONS_UNAVAILABLE,
};
use crate::mcp_servers::{ADMINS_ONLY, CANCELLED as MCP_CANCELLED};
use crate::model_routing::{
    REFUSED as MODEL_ROUTE_REFUSED, UNAVAILABLE as MODEL_ROUTING_UNAVAILABLE,
};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use std::collections::VecDeque;

mod resources;

#[test]
fn slow_thread_read_does_not_block_cached_navigation_or_cross_account_boundaries() {
    use std::sync::{Arc, Mutex, mpsc};
    use std::time::Duration;

    struct Slow {
        entered: mpsc::Sender<()>,
        release: mpsc::Receiver<()>,
        response: Value,
    }
    impl Host for Slow {
        fn perform(&mut self, action: Value) -> std::result::Result<Value, String> {
            assert_eq!(action["type"], "http");
            self.entered.send(()).unwrap();
            self.release.recv().unwrap();
            Ok(json!({"status":200,"body":self.response.to_string()}))
        }
    }
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let first = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let second = login(&mut c, &mut h, "https://two.test", 2, i64::MAX);
    let switched = call(&mut c, &mut h, "switch_profile", json!({"id":first}));
    assert!(switched.get("error").is_none(), "{switched}");
    let id = "6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";
    h.responses.push_back((
        200,
        json!({"id":id,"revision":1,"status":"idle","messages":[{"content":"Cached answer"}]}),
    ));
    call(&mut c, &mut h, "thread", json!({"id":id}));
    let client = Arc::new(Mutex::new(c));
    let (entered, waiting) = mpsc::channel();
    let (release, released) = mpsc::channel();
    let reader = client.clone();
    let request = std::thread::spawn(move || {
        crate::bridge::dispatch(
            &reader,
            &json!({"operation":"thread","args":{"id":id}}).to_string(),
            &mut Slow {
                entered,
                release: released,
                response: json!({"id":id,"revision":2,"status":"idle","messages":[{"content":"Old account answer"}]}),
            },
        )
    });
    waiting.recv_timeout(Duration::from_secs(5)).unwrap();
    let (completed, completion) = mpsc::channel();
    let controls = client.clone();
    let control = std::thread::spawn(move || {
        let cached: Value = serde_json::from_str(&crate::bridge::dispatch(
            &controls,
            &json!({"operation":"cached_thread","args":{"id":id}}).to_string(),
            &mut h,
        ))
        .unwrap();
        let navigated: Value = serde_json::from_str(&crate::bridge::dispatch(
            &controls,
            &json!({"operation":"navigate","args":{"url":format!("/threads/{id}")}}).to_string(),
            &mut h,
        ))
        .unwrap();
        let switched: Value = serde_json::from_str(&crate::bridge::dispatch(
            &controls,
            &json!({"operation":"switch_profile","args":{"id":second}}).to_string(),
            &mut h,
        ))
        .unwrap();
        assert!(switched.get("error").is_none(), "{switched}");
        completed.send((cached, navigated)).unwrap();
        h
    });
    let result = completion.recv_timeout(Duration::from_secs(2));
    // Always release the HTTP thread, including on the serialized regression.
    release.send(()).unwrap();
    let response: Value = serde_json::from_str(&request.join().unwrap()).unwrap();
    let mut h = control.join().unwrap();
    let (cached, navigated) = result.expect("local cache and navigation waited for HTTP");
    assert_eq!(cached["data"]["messages"][0]["content"], "Cached answer");
    assert_eq!(navigated["view"]["navigation"]["thread_id"], id);
    assert!(response["error"].is_string(), "{response}");
    assert!(response["data"].is_null());
    let cached = call(
        &mut client.lock().unwrap(),
        &mut h,
        "cached_thread",
        json!({"id":id}),
    );
    assert_eq!(cached["data"]["freshness"]["state"], "never_loaded");
}

#[test]
fn inbox_response_from_before_boot_cannot_replace_the_reopened_store() {
    use std::sync::{Arc, Mutex, mpsc};
    use std::time::Duration;

    struct Slow {
        entered: mpsc::Sender<()>,
        release: mpsc::Receiver<()>,
    }
    impl Host for Slow {
        fn perform(&mut self, action: Value) -> std::result::Result<Value, String> {
            assert_eq!(action["type"], "http");
            self.entered.send(()).unwrap();
            self.release.recv().unwrap();
            Ok(json!({"status":200,"body":json!({"threads":[{
                "id":"6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53","title":"Old inbox","status":"idle"
            }],"next_cursor":null}).to_string()}))
        }
    }

    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let before = call(&mut c, &mut h, "boot", json!({}));
    assert!(before.get("error").is_none(), "{before}");
    let client = Arc::new(Mutex::new(c));
    let (entered, waiting) = mpsc::channel();
    let (release, released) = mpsc::channel();
    let reader = client.clone();
    let request = std::thread::spawn(move || {
        crate::bridge::dispatch(
            &reader,
            r#"{"operation":"threads","args":{}}"#,
            &mut Slow {
                entered,
                release: released,
            },
        )
    });
    waiting.recv_timeout(Duration::from_secs(5)).unwrap();

    let reopened = call(&mut client.lock().unwrap(), &mut h, "boot", json!({}));
    h.responses.push_back((
        200,
        json!({"threads":[{
        "id":"7f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53","title":"New inbox","status":"idle"
    }],"next_cursor":"new-cursor"}),
    ));
    let newer = call(&mut client.lock().unwrap(), &mut h, "threads", json!({}));
    let saved = call(
        &mut client.lock().unwrap(),
        &mut h,
        "cached_threads",
        json!({}),
    );
    release.send(()).unwrap();
    let late: Value = serde_json::from_str(&request.join().unwrap()).unwrap();
    assert!(reopened.get("error").is_none(), "{reopened}");
    assert_eq!(before["view"]["generation"], reopened["view"]["generation"]);
    assert_eq!(newer["data"]["threads"][0]["title"], "New inbox");
    assert_eq!(late["data"]["threads"], saved["data"]["threads"]);
    let cached = call(
        &mut client.lock().unwrap(),
        &mut h,
        "cached_threads",
        json!({}),
    );
    assert_eq!(cached["data"], saved["data"]);
    assert_eq!(cached["data"]["next_cursor"], "new-cursor");
}

#[test]
fn late_inbox_response_preserves_successful_thread_mutations() {
    use std::sync::{Arc, Mutex, mpsc};
    use std::time::Duration;

    struct Slow {
        entered: mpsc::Sender<()>,
        release: mpsc::Receiver<()>,
        body: Value,
    }
    impl Host for Slow {
        fn perform(&mut self, action: Value) -> std::result::Result<Value, String> {
            assert_eq!(action["type"], "http");
            self.entered.send(()).unwrap();
            self.release.recv().unwrap();
            Ok(json!({"status":200,"body":self.body.to_string()}))
        }
    }

    for operation in [
        "start_thread",
        "archive_thread",
        "snooze_thread",
        "flush_outbox",
    ] {
        let (mut c, mut h) = (MobileClient::new(), Fake::default());
        login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
        let old_id = "6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";
        let new_id = "7f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";
        let old = json!({"threads":[{"id":old_id,"title":"Existing","status":"idle"}],"next_cursor":null});
        h.responses.push_back((200, old.clone()));
        call(&mut c, &mut h, "threads", json!({}));
        if operation == "flush_outbox" {
            h.offline = true;
            call(
                &mut c,
                &mut h,
                "start_thread",
                json!({"content":"Created offline"}),
            );
            h.offline = false;
        }
        let client = Arc::new(Mutex::new(c));
        let (entered, waiting) = mpsc::channel();
        let (release, released) = mpsc::channel();
        let reader = client.clone();
        let request = std::thread::spawn(move || {
            crate::bridge::dispatch(
                &reader,
                r#"{"operation":"threads","args":{}}"#,
                &mut Slow {
                    entered,
                    release: released,
                    body: old,
                },
            )
        });
        waiting.recv_timeout(Duration::from_secs(5)).unwrap();
        let created = matches!(operation, "start_thread" | "flush_outbox");
        let thread = if created {
            json!({"id":new_id,"title":"Created","status":"idle","messages":[]})
        } else {
            json!({"id":old_id,"title":"Updated","status":"idle","archive_status":if operation == "archive_thread" { "archived" } else { "active" },
                "snoozed_until": if operation == "snooze_thread" { json!("2099-01-01T00:00:00Z") } else { Value::Null },"messages":[]})
        };
        if created {
            h.responses
                .push_back((200, json!({"models":[{"provider":"chatgpt","id":"gpt-a"}]})));
        }
        h.responses.push_back((200, thread));
        let args = match operation {
            "start_thread" => json!({"content":"Created"}),
            "snooze_thread" => json!({"id":old_id,"snooze":"2099-01-01T00:00:00Z"}),
            _ => json!({"id":old_id}),
        };
        let mutation = call(&mut client.lock().unwrap(), &mut h, operation, args);
        release.send(()).unwrap();
        let completed: Value = serde_json::from_str(&request.join().unwrap()).unwrap();
        assert!(mutation.get("error").is_none(), "{operation}: {mutation}");
        let cached = call(
            &mut client.lock().unwrap(),
            &mut h,
            "cached_threads",
            json!({}),
        );
        assert_eq!(completed["data"]["threads"], cached["data"]["threads"]);
        let rows = cached["data"]["threads"].as_array().unwrap();
        if created {
            assert_eq!(rows.len(), 2, "{operation}: {cached}");
            assert!(
                rows.iter().any(|row| row["id"] == new_id),
                "{operation}: {cached}"
            );
        } else {
            assert_eq!(rows[0]["title"], "Updated", "{operation}: {cached}");
            assert_eq!(
                rows[0]["section"],
                if operation == "archive_thread" {
                    "archived"
                } else {
                    "snoozed"
                }
            );
        }
    }
}

#[test]
fn inbox_recording_preserves_the_newer_response_when_http_finishes_out_of_order() {
    let (mut store, _) = Store::open(":memory:").unwrap();
    let old = store.begin_inbox_read();
    let newer = store.begin_inbox_read();
    let old_page =
        json!({"threads":[{"id":"old","title":"Old list","status":"idle"}],"next_cursor":null});
    let new_page = json!({"threads":[{"id":"new","title":"New list","status":"idle"}],"next_cursor":"new-cursor"});
    let fresh = store::record(
        &mut store,
        "threads",
        "ana",
        &json!({}),
        Ok(new_page),
        20,
        Some(newer),
    )
    .unwrap();
    assert_eq!(fresh["freshness"]["state"], "live");
    let late = store::record(
        &mut store,
        "threads",
        "ana",
        &json!({}),
        Ok(old_page),
        30,
        Some(old),
    )
    .unwrap();
    assert_eq!(late["threads"], fresh["threads"]);
    let cached = store.inbox("ana").unwrap();
    assert_eq!(cached["threads"][0]["id"], "new");
    assert_eq!(cached["next_cursor"], "new-cursor");
    assert_eq!(cached["freshness"]["as_of"], 20);

    // A subsequent current refresh must still be able to replace the cache.
    let latest = store.begin_inbox_read();
    // Conversation reads and rejected writes must not supersede an inbox GET.
    store::record(
        &mut store,
        "thread",
        "ana",
        &json!({"id":"new"}),
        Ok(json!({"id":"new","status":"idle","messages":[]})),
        35,
        None,
    )
    .unwrap();
    assert!(
        store::record(
            &mut store,
            "archive_thread",
            "ana",
            &json!({"id":"new"}),
            Err("Access denied"),
            36,
            None
        )
        .is_err()
    );
    let refreshed = store::record(
        &mut store,
        "threads",
        "ana",
        &json!({}),
        Ok(json!({"threads":[{"id":"latest","status":"idle"}],"next_cursor":null})),
        40,
        Some(latest),
    )
    .unwrap();
    assert_eq!(refreshed["threads"][0]["id"], "latest");
    assert_eq!(store.inbox("ana").unwrap()["freshness"]["as_of"], 40);
}

#[test]
fn prefetch_is_bounded_freshness_aware_and_reads_offline_without_navigating() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let ids = [
        "6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53",
        "7f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53",
        "8f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53",
        "9f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53",
    ];
    h.responses.push_back((
        200,
        json!({"threads":ids.map(|id| json!({"id":id,"status":"idle"})),"next_cursor":null}),
    ));
    call(&mut c, &mut h, "navigate", json!({"url":"/threads"}));
    let inbox = call(&mut c, &mut h, "threads", json!({}));
    let generation = inbox["view"]["generation"].clone();
    let navigation = inbox["view"]["navigation"].clone();
    let args = json!({"if_generation":generation});
    for id in &ids[..3] {
        h.responses.push_back((200, json!({"id":id,"revision":7,"status":"idle","messages":[{"content":format!("Warm {id}")}]})));
    }
    let warmed = call(&mut c, &mut h, "prefetch_threads", args.clone());
    assert_eq!(warmed["data"]["prefetched"], 3, "{warmed}");
    assert_eq!(warmed["view"]["navigation"], navigation);
    let requests = h.actions.len();
    assert_eq!(
        call(&mut c, &mut h, "prefetch_threads", args)["data"]["prefetched"],
        0
    );
    assert_eq!(h.actions.len(), requests);
    assert_eq!(
        call(&mut c, &mut h, "cached_thread", json!({"id":ids[3]}))["data"]["freshness"]["state"],
        "never_loaded"
    );
    h.offline = true;
    assert_eq!(
        call(&mut c, &mut h, "thread", json!({"id":ids[0]}))["data"]["messages"][0]["content"],
        format!("Warm {}", ids[0])
    );
    assert!(
        call(
            &mut c,
            &mut h,
            "prefetch_threads",
            json!({"if_generation":0})
        )["error"]
            .is_string()
    );
}

#[test]
fn registered_non_thread_feature_uses_the_bridge_cache_and_navigation_prefetch() {
    use crate::sync::{Candidate, Context, Feature, Request};
    use std::sync::{Arc, Mutex};

    // A different API shape and cache implementation: neither the engine nor
    // the bridge can assume a thread ID, messages, or a `freshness` field.
    #[derive(Default)]
    struct Catalog(Mutex<Option<Value>>);
    impl Feature for Catalog {
        fn operations(&self) -> &'static [&'static str] {
            &["catalog"]
        }
        fn load(
            &self,
            server: &Url,
            _: &str,
            request: &Request,
            _: i64,
            transport: &mut dyn Transport,
        ) -> Result<Value> {
            successful(transport.send(
                request.args["method"].as_str().unwrap_or("GET"),
                endpoint(server, "api/catalog"),
                None,
            )?)
        }
        fn cached(&self, _: &mut Store, _: &str, _: &Request, _: i64) -> Result<Value> {
            self.0.lock().unwrap().clone().ok_or("No catalog cached")
        }
        fn record(
            &self,
            _: &mut Store,
            _: &str,
            _: &Request,
            result: Result<Value>,
            _: i64,
            _: Option<u64>,
        ) -> Result<Value> {
            match result {
                Ok(data) => {
                    *self.0.lock().unwrap() = Some(data.clone());
                    Ok(data)
                }
                Err(OFFLINE) => self.0.lock().unwrap().clone().ok_or(OFFLINE),
                Err(error) => Err(error),
            }
        }
        fn candidates(&self, context: &mut Context<'_>) -> Result<Vec<Candidate>> {
            Ok(if context.navigation.tab == "home" {
                vec![Candidate {
                    request: Request {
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
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    c.register_sync_feature(Arc::new(Catalog::default()))
        .unwrap();
    let client = Mutex::new(c);
    let navigate: Value = serde_json::from_str(&crate::bridge::dispatch(
        &client,
        r#"{"operation":"navigate","args":{"url":"/home"}}"#,
        &mut h,
    ))
    .unwrap();
    let request = json!({"operation":"prefetch","args":{"if_generation":navigate["view"]["generation"],"if_revision":navigate["view"]["navigation"]["revision"]}}).to_string();
    h.responses
        .push_back((200, json!({"entries":["design", "engineering"]})));
    let warmed: Value =
        serde_json::from_str(&crate::bridge::dispatch(&client, &request, &mut h)).unwrap();
    assert_eq!(warmed["data"]["prefetched"], 1, "{warmed}");
    assert_eq!(warmed["view"]["navigation"], navigate["view"]["navigation"]);
    let actions = h.actions.len();
    let cached: Value = serde_json::from_str(&crate::bridge::dispatch(
        &client,
        r#"{"operation":"cached","args":{"operation":"catalog","args":{}}}"#,
        &mut h,
    ))
    .unwrap();
    assert_eq!(cached["data"]["entries"], json!(["design", "engineering"]));
    assert_eq!(h.actions.len(), actions, "cached read used the network");
    h.offline = true;
    let offline: Value = serde_json::from_str(&crate::bridge::dispatch(
        &client,
        r#"{"operation":"read","args":{"operation":"catalog","args":{}}}"#,
        &mut h,
    ))
    .unwrap();
    assert_eq!(offline["data"], cached["data"]);
    let unavailable: Value =
        serde_json::from_str(&crate::bridge::dispatch(&client, &request, &mut h)).unwrap();
    assert_eq!(
        unavailable["data"]["prefetched"], 0,
        "offline cache is not a successful prefetch"
    );
    let actions = h.actions.len();
    for operation in ["read", "cached"] {
        let stale: Value = serde_json::from_str(&crate::bridge::dispatch(&client, &json!({"operation":operation,"args":{"operation":"catalog","args":{},"if_generation":0}}).to_string(), &mut h)).unwrap();
        assert_eq!(stale["error"], "The account changed. Load again.");
    }
    let mutation: Value = serde_json::from_str(&crate::bridge::dispatch(
        &client,
        r#"{"operation":"read","args":{"operation":"catalog","args":{"method":"POST"}}}"#,
        &mut h,
    ))
    .unwrap();
    assert_eq!(mutation["error"], "Invalid background read");
    let unregistered: Value = serde_json::from_str(&crate::bridge::dispatch(&client, r#"{"operation":"read","args":{"operation":"start_thread","args":{"content":"Do not send"}}}"#, &mut h)).unwrap();
    assert!(unregistered["error"].is_string());
    assert_eq!(h.actions.len(), actions, "rejected reads performed HTTP");
}

#[test]
fn feature_read_reservations_are_independent_and_cannot_survive_store_replacement() {
    let (mut store, _) = Store::open(":memory:").unwrap();
    let notes = store.begin_read("notes/ana");
    let tasks = store.begin_read("tasks/ana");
    assert!(store.is_current_read("notes/ana", notes));
    assert!(store.is_current_read("tasks/ana", tasks));
    assert!(!store.is_current_read("tasks/ana", notes));
    let newer = store.begin_read("notes/ana");
    assert!(!store.is_current_read("notes/ana", notes));
    assert!(store.is_current_read("notes/ana", newer));
    assert!(store.is_current_read("tasks/ana", tasks));
    drop(store);
    let (mut reopened, _) = Store::open(":memory:").unwrap();
    assert!(!reopened.is_current_read("notes/ana", newer));
    let current = reopened.begin_read("notes/ana");
    assert!(!reopened.is_current_read("notes/ana", newer));
    assert!(reopened.is_current_read("notes/ana", current));
}

#[test]
fn prefetch_stops_on_cancellation_or_navigation_without_waiting_for_http() {
    use std::sync::{Arc, Mutex, mpsc};
    use std::time::Duration;
    struct Slow {
        entered: mpsc::Sender<()>,
        release: mpsc::Receiver<()>,
    }
    impl Host for Slow {
        fn perform(&mut self, action: Value) -> std::result::Result<Value, String> {
            assert_eq!(action["type"], "http");
            self.entered.send(()).unwrap();
            self.release.recv().unwrap();
            Ok(
                json!({"status":200,"body":json!({"id":"6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53","revision":1,"status":"idle","messages":[]}).to_string()}),
            )
        }
    }
    for operation in ["cancel_prefetch", "navigate"] {
        let (mut c, mut h) = (MobileClient::new(), Fake::default());
        login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
        let ids = [
            "6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53",
            "7f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53",
        ];
        h.responses.push_back((
            200,
            json!({"threads":ids.map(|id| json!({"id":id,"status":"idle"})),"next_cursor":null}),
        ));
        let view = call(&mut c, &mut h, "navigate", json!({"url":"/threads"}));
        call(&mut c, &mut h, "threads", json!({}));
        let args = json!({"if_generation":view["view"]["generation"]});
        let client = Arc::new(Mutex::new(c));
        let (entered, waiting) = mpsc::channel();
        let (release, released) = mpsc::channel();
        let reader = client.clone();
        let request = json!({"operation":"prefetch_threads","args":args}).to_string();
        let worker = std::thread::spawn(move || {
            crate::bridge::dispatch(
                &reader,
                &request,
                &mut Slow {
                    entered,
                    release: released,
                },
            )
        });
        waiting.recv_timeout(Duration::from_secs(5)).unwrap();
        let controls = client.clone();
        let (completed, completion) = mpsc::channel();
        let control = std::thread::spawn(move || {
            let duplicate: Value = serde_json::from_str(&crate::bridge::dispatch(
                &controls,
                &json!({"operation":"prefetch_threads","args":args}).to_string(),
                &mut h,
            ))
            .unwrap();
            assert_eq!(duplicate["error"], "Prefetch already running");
            let stop_args = if operation == "navigate" {
                json!({"url":"/threads/6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53"})
            } else {
                args
            };
            let stopped = crate::bridge::dispatch(
                &controls,
                &json!({"operation":operation,"args":stop_args}).to_string(),
                &mut h,
            );
            completed.send(stopped).unwrap();
        });
        let cancelled = completion.recv_timeout(Duration::from_secs(2));
        release.send(()).unwrap();
        drop(release);
        control.join().unwrap();
        assert!(
            serde_json::from_str::<Value>(&cancelled.expect("cancellation waited for HTTP"))
                .unwrap()
                .get("error")
                .is_none()
        );
        let result: Value = serde_json::from_str(&worker.join().unwrap()).unwrap();
        assert_eq!(result["data"]["prefetched"], 1);
        assert!(
            waiting.try_recv().is_err(),
            "cancelled burst fetched another thread"
        );
    }
}

#[test]
fn background_sync_warms_reads_without_navigating_and_rejects_stale_accounts() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let id = "6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";
    let selected = call(
        &mut c,
        &mut h,
        "navigate",
        json!({"url":format!("/threads/{id}")}),
    );
    let generation = selected["view"]["generation"].clone();
    let navigation = selected["view"]["navigation"].clone();
    h.responses.extend([
        (200, json!({"threads":[{"id":id,"title":"Fresh title","status":"idle","archive_status":"active"}],"next_cursor":null})),
        (200, json!({"id":id,"status":"idle","archive_status":"active","messages":[{"id":"reply","role":"assistant","content":"Finished while away"}]})),
    ]);
    let synced = call(&mut c, &mut h, "sync", json!({"if_generation":generation}));
    assert_eq!(synced["data"]["fresh"], true, "{synced}");
    assert_eq!(synced["view"]["navigation"], navigation);
    assert_eq!(
        call(&mut c, &mut h, "cached_threads", json!({}))["data"]["threads"][0]["title"],
        "Fresh title"
    );
    assert_eq!(
        call(&mut c, &mut h, "cached_thread", json!({"id":id}))["data"]["messages"][0]["content"],
        "Finished while away"
    );

    h.offline = true;
    let offline = call(&mut c, &mut h, "sync", json!({"if_generation":generation}));
    assert_eq!(offline["data"]["fresh"], false, "{offline}");
    assert_eq!(offline["view"]["navigation"], navigation);
    let before = h.actions.len();
    assert!(call(&mut c, &mut h, "sync", json!({"if_generation":0}))["error"].is_string());
    assert_eq!(h.actions.len(), before);
}

#[test]
fn home_uses_selected_scope_and_keeps_the_last_briefing_through_failures() {
    let (mut client, mut host) = (MobileClient::new(), Fake::default());
    login(&mut client, &mut host, "https://one.test", 1, i64::MAX);
    let generation =
        call(&mut client, &mut host, "snapshot", json!({}))["view"]["generation"].clone();
    let args = json!({"if_generation":generation,"account_handle":"another-account"});
    let before = host.actions.len();
    host.responses.push_back((
        200,
        json!({"status":"refreshing","snapshot":null,"refresh_after_seconds":3}),
    ));
    let result = call(&mut client, &mut host, "home", args.clone());
    assert_eq!(result["data"]["status"], "refreshing");
    assert_eq!(host.actions[before]["method"], "GET");
    assert!(
        host.actions[before]["url"]
            .as_str()
            .unwrap()
            .ends_with("/api/accounts/ana/home")
    );
    assert!(
        call(
            &mut client,
            &mut host,
            "cached",
            json!({"operation":"home","args":{},"if_generation":generation})
        )["data"]
            .is_null()
    );

    let snapshot = json!({"status":"ready","refresh_after_seconds":60,"snapshot":{"generated_at":"2026-11-28T10:00:00Z","expires_at":"2026-11-28T10:30:00Z","items":[{"thread_id":"00000000-0000-0000-0000-000000000001","title":"Review","summary":"Your input is requested","reason":"mention","priority":"needs_you"}]}});
    host.responses.push_back((200, snapshot));
    let result = call(&mut client, &mut host, "home", args.clone());
    assert_eq!(result["data"]["snapshot"]["items"][0]["title"], "Review");
    let cached = call(
        &mut client,
        &mut host,
        "cached",
        json!({"operation":"home","args":{},"if_generation":generation}),
    );
    assert_eq!(
        cached["data"]["snapshot"]["items"][0]["title"], "Review",
        "{cached} {result}"
    );
    host.offline = true;
    let offline = call(&mut client, &mut host, "home", args.clone());
    assert_eq!(
        offline["data"]["snapshot"]["items"][0]["title"], "Review",
        "{offline}"
    );
    assert_eq!(offline["data"]["stale"], true);
    host.offline = false;
    host.responses.push_back((503, json!({})));
    let unavailable = call(&mut client, &mut host, "home", args.clone());
    assert_eq!(unavailable["data"]["stale"], true, "{unavailable}");

    // The server has nothing the person may read any more: forget it, then fail plainly offline.
    host.responses.push_back((
        200,
        json!({"status":"unavailable","reason":"chatgpt_not_connected","snapshot":null,"refresh_after_seconds":60}),
    ));
    let result = call(&mut client, &mut host, "refresh_home", args.clone());
    assert_eq!(result["data"]["reason"], "chatgpt_not_connected");
    assert!(result["data"]["snapshot"].is_null());
    assert_eq!(host.actions.last().unwrap()["method"], "POST");
    assert!(
        call(
            &mut client,
            &mut host,
            "cached",
            json!({"operation":"home","args":{},"if_generation":generation})
        )["data"]
            .is_null()
    );
    host.offline = true;
    assert!(call(&mut client, &mut host, "home", args.clone())["error"].is_string());
    host.offline = false;
    let before = host.actions.len();
    assert!(call(&mut client, &mut host, "home", json!({"if_generation":0}))["error"].is_string());
    assert!(
        call(
            &mut client,
            &mut host,
            "cached",
            json!({"operation":"home","args":{},"if_generation":0})
        )["error"]
            .is_string()
    );
    assert_eq!(host.actions.len(), before);
}

#[test]
fn home_routes_to_login_on_the_first_refused_refresh() {
    for wrapped in [false, true] {
        for status in [400, 401, 503] {
            let (mut client, mut host) = (MobileClient::new(), Fake::default());
            login(&mut client, &mut host, "https://one.test", 1, 1);
            let generation =
                call(&mut client, &mut host, "snapshot", json!({}))["view"]["generation"].clone();
            host.responses
                .push_back((status, json!({"error":"invalid_grant"})));
            let args = json!({"if_generation":generation});
            let request = if wrapped {
                json!({"operation":"read","args":{"operation":"home","args":{},"if_generation":generation}})
            } else {
                json!({"operation":"home","args":args})
            };
            let response: Value = serde_json::from_str(&crate::bridge::dispatch(
                &std::sync::Mutex::new(client),
                &request.to_string(),
                &mut host,
            ))
            .unwrap();
            if status == 503 {
                assert_eq!(response["error"], "Token service unavailable");
                assert!(response["data"].is_null());
                assert!(response["view"]["active_profile_id"].is_string());
                continue;
            }
            assert!(response.get("error").is_none(), "{response}");
            assert_eq!(response["data"]["reason"], "sign_in_required");
            assert!(response["data"]["snapshot"].is_null());
            assert!(response["view"]["active_profile_id"].is_null());
            assert!(response["view"]["generation"].as_u64() > generation.as_u64());
            assert!(host.responses.is_empty());
        }
    }
}

#[test]
fn ship_reviews_are_online_only_and_approval_replays_the_exact_review() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let generation = call(&mut c, &mut h, "snapshot", json!({}))["view"]["generation"].clone();
    let id = "6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";
    let request = "7f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";
    let original =
        json!({"id":id,"status":"idle","can_ship":true,"archive_status":"active","messages":[]});
    h.responses.push_back((200, original.clone()));
    assert_eq!(
        call(&mut c, &mut h, "thread", json!({"id":id}))["data"]["can_ship"],
        true
    );
    let review = json!({"request_id":request,"head_sha":"a".repeat(40),"base_sha":"b".repeat(40),
        "target_branch":"threads/review","mode":"branch","diff":"reviewed diff"});
    h.responses.push_back((200, review.clone()));
    assert_eq!(
        call(
            &mut c,
            &mut h,
            "ship_preview",
            json!({"id":id,"generation":generation})
        )["data"],
        review
    );
    assert_eq!(
        call(&mut c, &mut h, "cached_thread", json!({"id":id}))["data"]["state"],
        "completed"
    );
    let mut approval = review.clone();
    approval["id"] = json!(id);
    approval["generation"] = generation.clone();
    assert!(call(&mut c, &mut h, "ship_thread", approval.clone())["error"].is_string());
    approval["consent"] = json!(true);
    h.offline = true;
    for (op, args) in [
        ("ship_preview", json!({"id":id,"generation":generation})),
        ("ship_thread", approval.clone()),
        ("reconcile_ship", approval.clone()),
    ] {
        assert!(call(&mut c, &mut h, op, args)["error"].is_string());
    }
    assert_eq!(
        call(&mut c, &mut h, "cached_thread", json!({"id":id}))["data"]["state"],
        "completed"
    );
    h.offline = false;
    assert_eq!(
        call(&mut c, &mut h, "flush_outbox", json!({}))["data"]["sent"],
        0
    );
    h.responses.push_back((0, Value::Null));
    assert!(call(&mut c, &mut h, "ship_thread", approval.clone())["error"].is_string());
    let lost_body = sent_body(&h);
    let mut shipping = original.clone();
    shipping["status"] = json!("shipping");
    h.responses.push_back((200, shipping));
    let shipped = call(&mut c, &mut h, "ship_thread", approval.clone());
    assert_eq!(shipped["data"]["working"], true, "{shipped}");
    assert_eq!(shipped["data"]["can_ship"], false);
    assert_eq!(sent_body(&h), lost_body);
    assert_eq!(
        lost_body,
        json!({"request_id":request,"head_sha":"a".repeat(40),"base_sha":"b".repeat(40),
        "target_branch":"threads/review","mode":"branch"})
    );
    h.responses.push_back((200, original));
    let reconciled = call(&mut c, &mut h, "reconcile_ship", approval.clone());
    assert_eq!(reconciled["data"]["working"], false);
    assert_eq!(sent_body(&h), json!({"request_id":request}));
    assert!(
        h.actions.last().unwrap()["url"]
            .as_str()
            .unwrap()
            .ends_with("/ship-reconcile")
    );
    assert_eq!(
        call(&mut c, &mut h, "cached_thread", json!({"id":id}))["data"]["working"],
        false
    );
    approval["generation"] = json!(u64::MAX);
    let count = h.actions.len();
    for op in ["ship_preview", "ship_thread", "reconcile_ship"] {
        assert!(call(&mut c, &mut h, op, approval.clone())["error"].is_string());
    }
    assert_eq!(
        h.actions.len(),
        count,
        "A stale screen cannot use another session"
    );
}

#[test]
fn ship_prompt_retries_without_duplicate_messages_and_keeps_confirmed_state() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let generation = call(&mut c, &mut h, "snapshot", json!({}))["view"]["generation"].clone();
    let args = json!({"id":SERVER_ID,"generation":generation});
    let count = h.actions.len();
    assert!(
        call(
            &mut c,
            &mut h,
            "ship_prompt",
            json!({"id":SERVER_ID,"generation":0})
        )["error"]
            .is_string()
    );
    assert_eq!(h.actions.len(), count);
    h.offline = true;
    assert!(call(&mut c, &mut h, "ship_prompt", args.clone())["error"].is_string());
    h.offline = false;
    assert_eq!(
        call(&mut c, &mut h, "flush_outbox", json!({}))["data"]["sent"],
        0
    );
    h.responses.push_back((0, Value::Null));
    assert!(call(&mut c, &mut h, "ship_prompt", args.clone())["error"].is_string());
    let lost = sent_body(&h);
    h.responses.push_back((200, json!({"id":SERVER_ID,"status":"queued","ship_status":"shipping","can_ship":true,"messages":[]})));
    let started = call(&mut c, &mut h, "ship_prompt", args);
    assert_eq!(sent_body(&h), lost);
    assert!(lost["request_id"].is_string());
    assert_eq!(
        h.actions.last().unwrap()["url"],
        format!("https://one.test/api/accounts/ana/threads/{SERVER_ID}/ship-prompt")
    );
    assert_eq!(started["data"]["working"], true);
    assert_eq!(started["data"]["can_ship"], false);
    h.responses.push_back((200, json!({"id":SERVER_ID,"status":"idle","ship_status":"shipped","can_ship":true,"can_archive":true,"messages":[]})));
    let shipped = call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
    assert_eq!(shipped["data"]["can_ship"], false);
    assert_eq!(shipped["data"]["can_archive"], true);
    h.offline = true;
    assert_eq!(
        call(&mut c, &mut h, "cached_thread", json!({"id":SERVER_ID}))["data"]["ship_status"],
        "shipped"
    );
}

#[derive(Default)]
struct Fake {
    vault: Option<String>,
    actions: Vec<Value>,
    responses: VecDeque<(u64, Value)>,
    fail_write: bool,
    /// Where local stores live; created on first use. `store_directory` isn't
    /// recorded in `actions`, so assertions about HTTP requests stay about HTTP.
    directory: Option<std::path::PathBuf>,
    offline: bool,
    /// What the core logged, kept out of `actions` like `store_directory`.
    logs: Vec<String>,
    /// Frames the presence socket receives on its next read.
    frames: Vec<String>,
}
impl Drop for Fake {
    fn drop(&mut self) {
        if let Some(directory) = &self.directory {
            let _ = std::fs::remove_dir_all(directory);
        }
    }
}
impl Host for Fake {
    fn perform(&mut self, action: Value) -> std::result::Result<Value, String> {
        match action["type"].as_str().unwrap() {
            "log" => {
                self.logs.push(action["message"].as_str().unwrap().into());
                return Ok(json!({"ok":true}));
            }
            "store_directory" => {
                let directory = self.directory.get_or_insert_with(|| {
                    static NEXT: std::sync::atomic::AtomicUsize =
                        std::sync::atomic::AtomicUsize::new(0);
                    let n = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                    let path =
                        std::env::temp_dir().join(format!("luft-store-{}-{n}", std::process::id()));
                    std::fs::create_dir_all(&path).unwrap();
                    path
                });
                return Ok(json!({"path":directory.to_str().unwrap()}));
            }
            "http" if self.offline => return Ok(json!({"error":"offline"})),
            _ => {}
        }
        self.actions.push(action.clone());
        match action["type"].as_str().unwrap() {
            "read" => Ok(json!({"value":self.vault})),
            "write" if self.fail_write => Ok(json!({"error":"sensitive host failure"})),
            "write" => {
                self.vault = Some(action["value"].as_str().unwrap().into());
                Ok(json!({"ok":true}))
            }
            "http" => {
                let (status, body) = self.responses.pop_front().expect("unexpected HTTP request");
                match status {
                    // The request went out but its response was lost.
                    0 => Ok(json!({"error":"offline"})),
                    // A host failure that isn't connectivity, such as a bad certificate.
                    1 => Ok(json!({"error":"certificate"})),
                    _ => Ok(json!({"status":status,"body":body.to_string()})),
                }
            }
            "socket_open" | "socket_send" | "socket_close" => Ok(json!({"ok":true})),
            "socket_read" => Ok(json!({"frames":std::mem::take(&mut self.frames),"closed":false})),
            _ => panic!("unexpected host action"),
        }
    }
}

#[test]
fn organization_prompt_settings_use_the_saved_accounts_authority_without_switching() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let one = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let two = login(&mut c, &mut h, "https://two.test", 2, i64::MAX);
    let before = call(&mut c, &mut h, "snapshot", json!({}))["view"].clone();
    let args = json!({
        "profile_id":one, "account_handle":"team", "name":"ship", "title":"Ship",
        "body":"Check Linux first", "if_generation":before["generation"]
    });
    for operation in ["prompts", "prompt", "save_prompt", "delete_prompt"] {
        h.responses
            .push_back((200, json!({"prompts":[], "can_edit":true})));
        let result = call(&mut c, &mut h, operation, args.clone());
        assert!(result.get("error").is_none(), "{result}");
        let request = h
            .actions
            .iter()
            .rev()
            .find(|a| a["type"] == "http")
            .unwrap();
        assert!(
            request["url"]
                .as_str()
                .unwrap()
                .starts_with("https://one.test/api/accounts/team/prompts")
        );
        assert_eq!(
            request["headers"]["Authorization"],
            format!("Bearer {}", token(i64::MAX, 1))
        );
        assert_eq!(result["view"]["active_profile_id"], two);
        assert_eq!(result["view"]["navigation"], before["navigation"]);
        assert_eq!(result["view"]["generation"], before["generation"]);
    }
    let before_requests = h.actions.len();
    assert!(
        call(
            &mut c,
            &mut h,
            "prompts",
            json!({"profile_id":"missing", "account_handle":"team"})
        )["error"]
            .is_string()
    );
    assert_eq!(h.actions.len(), before_requests);
}

#[test]
fn prompt_editors_cannot_use_a_new_profiles_authority_after_switching() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let generation = call(&mut c, &mut h, "snapshot", json!({}))["view"]["generation"].clone();
    login(&mut c, &mut h, "https://two.test", 2, i64::MAX);
    for operation in ["prompts", "save_prompt", "delete_prompt"] {
        let result = call(
            &mut c,
            &mut h,
            operation,
            json!({
                "account_handle":"team", "name":"ship", "title":"Ship", "body":"Check Linux first",
                "if_generation":generation
            }),
        );
        assert_eq!(
            result["error"],
            "The account changed. Reopen Saved Prompts."
        );
    }
    // Fake would panic on an unplanned request, so none of the stale operations
    // reached the second server. A freshly opened library can still load there.
    let generation = call(&mut c, &mut h, "snapshot", json!({}))["view"]["generation"].clone();
    h.responses
        .push_back((200, json!({"prompts":[], "can_edit":false})));
    let result = call(
        &mut c,
        &mut h,
        "prompts",
        json!({"account_handle":"team", "if_generation":generation}),
    );
    assert_eq!(result["data"], json!({"prompts":[], "can_edit":false}));
}

#[test]
fn session_records_use_authenticated_message_routes_and_fail_closed_after_revocation_or_switch() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let thread = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
    let message = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
    let id = "11111111-1111-4111-8111-111111111111";
    let mut catalog: Value = serde_json::from_str(include_str!(
        "../../../../apps/customer-management/app.json"
    ))
    .unwrap();
    catalog["title"] = json!("Accounts");
    catalog["ui_modules"][0]["source"] = json!("// installed source");
    let row = json!({"id":id,"revision":1,"name":"Northstar","email":null,"status":"active"});
    let entry = json!({"workspace":catalog,"module":"accounts.customers","reference":{"model":"accounts.customer","id":id}});
    let args = json!({"thread":thread,"message":message,"generation":c.vault.generation,"surface":"dddddddd-dddd-4ddd-8ddd-dddddddddddd"});
    h.responses.push_back((200, entry.clone()));
    h.responses.push_back((200, json!({"record":row})));
    let opened = call(&mut c, &mut h, "record_open", args.clone());
    assert!(opened.get("error").is_none(), "{opened}");
    assert_eq!(opened["data"]["view"]["record"], row);
    assert_eq!(opened["data"]["entry"], entry["reference"]);
    let http: Vec<_> = h.actions.iter().filter(|a| a["type"] == "http").collect();
    let base = format!("https://one.test/api/accounts/ana/threads/{thread}/records/{message}");
    assert_eq!(http[http.len() - 2]["url"], base);
    assert_eq!(http.last().unwrap()["url"], format!("{base}/query"));
    let body: Value = serde_json::from_str(http.last().unwrap()["body"].as_str().unwrap()).unwrap();
    assert_eq!(
        body,
        json!({"module":"accounts.customers","query":"accounts.customer.get","input":{"id":id}})
    );
    assert!(!opened.to_string().contains(&c.vault.profiles[0].access));

    let mut stale_surface = args.clone();
    stale_surface["surface"] = json!("eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee");
    let count = h.actions.len();
    assert!(call(&mut c, &mut h, "record_close", stale_surface)["error"].is_string());
    assert_eq!(h.actions.len(), count);

    // A retained request is retried under the same authenticated message, never
    // sent to the preview API or queued for a different profile.
    let mut update = args.clone();
    update["action"] = json!("accounts.customer.update");
    update["request_id"] = json!("cccccccc-cccc-4ccc-8ccc-cccccccccccc");
    update["input"] = json!({"id":id,"expected_revision":1,"values":{"status":"paused"}});
    h.responses
        .push_back((500, json!({"error":{"code":"UNAVAILABLE"}})));
    let unknown = call(&mut c, &mut h, "record_action", update);
    assert_eq!(unknown["data"]["view"]["can_retry"], true);
    let original = h.actions.last().unwrap()["body"].clone();

    // Foregrounding/remounting revalidates access and current data, but cannot
    // turn an uncertain submission into a fresh write with a different UUID.
    call(&mut c, &mut h, "record_close", args.clone());
    h.responses.push_back((200, entry.clone()));
    h.responses.push_back((200, json!({"record":row})));
    let reopened = call(&mut c, &mut h, "record_open", args.clone());
    assert_eq!(reopened["data"]["view"]["can_retry"], true);

    // A dropped response receives one byte-identical transport retry. A second
    // loss clears all rendered data, retaining only the unresolved submission.
    h.responses.extend([(0, Value::Null), (0, Value::Null)]);
    let disconnected = call(&mut c, &mut h, "record_retry", args.clone());
    assert_eq!(disconnected["data"]["view"]["connected"], false);
    assert!(disconnected["data"]["view"]["modules"].is_null());
    let attempts: Vec<_> = h.actions.iter().rev().take(2).collect();
    assert!(attempts.iter().all(|request| request["body"] == original));
    h.responses.push_back((200, entry.clone()));
    h.responses.push_back((200, json!({"record":row})));
    let reopened = call(&mut c, &mut h, "record_open", args.clone());
    assert_eq!(reopened["data"]["view"]["can_retry"], true);
    h.responses
        .push_back((403, json!({"error":{"code":"FORBIDDEN"}})));
    let denied = call(&mut c, &mut h, "record_retry", args.clone());
    assert_eq!(h.actions.last().unwrap()["body"], original);
    assert_eq!(denied["data"]["view"]["connected"], false);
    assert!(denied["data"]["view"]["record"].is_null());
    assert!(denied["data"]["view"]["modules"].is_null());

    h.responses.push_back((200, entry));
    h.responses.push_back((200, json!({"record":row})));
    call(&mut c, &mut h, "record_open", args.clone());
    call(&mut c, &mut h, "select_organization", json!({"name":"ana"}));
    // Change to another actual signed-in profile, then send the old surface's command.
    login(&mut c, &mut h, "https://two.test", 2, i64::MAX);
    let count = h.actions.len();
    assert!(call(&mut c, &mut h, "record_retry", args)["error"].is_string());
    assert_eq!(h.actions.len(), count);
    assert_eq!(
        call(&mut c, &mut h, "flush_outbox", json!({}))["data"]["sent"],
        0
    );
}

#[test]
fn decision_answers_are_online_only_retry_idempotently_and_cache_terminal_metadata() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let id = "6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";
    let question = "12345678-1234-5678-9abc-123456789abc";
    let decision = json!({"question":"Which approach?", "options":[{"id":"a","label":"Approach A"}],
        "allow_other":true,"status":"pending","answer":null});
    let mut thread = json!({"id":id,"status":"idle","archive_status":"active","messages":[{
        "id":question,"role":"assistant","content":"Which approach?", "decision":decision,
        "ui":{"size":"medium","source":"mount(() => null)"}
    }]});
    h.responses.push_back((200, thread.clone()));
    let pending = call(&mut c, &mut h, "thread", json!({"id":id}));
    assert_eq!(pending["data"]["messages"][0]["ui"]["height"], 240);
    assert_eq!(pending["data"]["messages"][0]["decision"], decision);
    let args = json!({"id":id,"question_id":question,"option_id":"a","content":"Approach A"});
    h.responses.push_back((0, Value::Null));
    assert_eq!(
        call(&mut c, &mut h, "answer_question", args.clone())["error"],
        OFFLINE
    );
    assert_eq!(
        call(&mut c, &mut h, "flush_outbox", json!({}))["data"]["sent"],
        0
    );
    assert_eq!(
        call(&mut c, &mut h, "cached_thread", json!({"id":id}))["data"]["messages"][0]["decision"],
        decision
    );
    let first: Value =
        serde_json::from_str(h.actions.last().unwrap()["body"].as_str().unwrap()).unwrap();
    assert_eq!(first["question_id"], question);
    assert_eq!(first["option_id"], "a");
    assert_eq!(first["content"], "Approach A");
    assert_eq!(first["request_id"].as_str().unwrap().len(), 36);
    assert_eq!(
        h.actions.last().unwrap()["url"],
        format!("https://one.test/api/accounts/ana/threads/{id}/messages")
    );

    // Live refreshes between a lost answer and its retry keep the retry key.
    h.responses.push_back((200, thread.clone()));
    call(&mut c, &mut h, "thread", json!({"id":id}));

    thread["messages"][0]["decision"]["status"] = json!("answered");
    thread["messages"][0]["decision"]["answer"] = json!({"option_id":"a","text":"Approach A"});
    thread["messages"][0].as_object_mut().unwrap().remove("ui");
    h.responses.push_back((200, thread.clone()));
    let answered = call(&mut c, &mut h, "answer_question", args);
    assert!(answered.get("error").is_none(), "{answered}");
    let retry: Value =
        serde_json::from_str(h.actions.last().unwrap()["body"].as_str().unwrap()).unwrap();
    assert_eq!(retry["request_id"], first["request_id"]);
    let cached = call(&mut c, &mut h, "cached_thread", json!({"id":id}));
    assert_eq!(
        cached["data"]["messages"][0]["decision"],
        thread["messages"][0]["decision"]
    );
    assert!(cached["data"]["messages"][0].get("ui").is_none());

    thread["messages"][0]["decision"]["status"] = json!("cancelled");
    thread["messages"][0]["decision"]["answer"] = Value::Null;
    h.responses.push_back((200, thread.clone()));
    let cancelled = call(
        &mut c,
        &mut h,
        "answer_question",
        json!({"id":id,"question_id":question,"cancel":true,"content":"Dismissed"}),
    );
    assert_eq!(
        cancelled["data"]["messages"][0]["decision"]["status"],
        "cancelled"
    );
    let body: Value =
        serde_json::from_str(h.actions.last().unwrap()["body"].as_str().unwrap()).unwrap();
    assert_eq!(body["cancel"], true);
    assert!(body.get("option_id").is_none());
    assert_ne!(body["request_id"], first["request_id"]);

    let count = h.actions.len();
    for args in [
        json!({"id":id,"question_id":"../invalid","option_id":"a","content":"A"}),
        json!({"id":id,"question_id":question,"content":"A"}),
        json!({"id":id,"question_id":question,"option_id":"a","cancel":true,"content":"A"}),
    ] {
        assert!(call(&mut c, &mut h, "answer_question", args)["error"].is_string());
    }
    assert_eq!(h.actions.len(), count);
}

fn token(exp: i64, user: u64) -> String {
    format!(
        "header.{}.sig",
        URL_SAFE_NO_PAD.encode(
            json!({"exp":exp,"iss":"luft","sub":"account-1","user_id":user,
        "type":"account","email":"ana@example.com",
        "preferred_username":if user == 1 { "ana" } else { "ben" }})
            .to_string()
        )
    )
}
fn call(c: &mut MobileClient, h: &mut Fake, op: &str, args: Value) -> Value {
    serde_json::from_str(&c.call(&json!({"operation":op,"args":args}).to_string(), h)).unwrap()
}
fn begin(c: &mut MobileClient, h: &mut Fake, server: &str) -> String {
    h.responses
        .push_back((200, json!({"luft_oauth_client_id":LUFT_CLIENT_ID})));
    let result = call(c, h, "begin_sign_in", json!({"server":server}));
    assert!(result.get("error").is_none(), "{result}");
    let url = Url::parse(result["data"]["url"].as_str().unwrap()).unwrap();
    assert_eq!(
        url.query_pairs()
            .find(|(k, _)| k == "redirect_uri")
            .unwrap()
            .1,
        CALLBACK
    );
    assert_eq!(
        url.query_pairs()
            .find(|(k, _)| k == "code_challenge_method")
            .unwrap()
            .1,
        "S256"
    );
    // Luft signs in as its first-party client, without registering one.
    assert_eq!(
        url.query_pairs().find(|(k, _)| k == "client_id").unwrap().1,
        LUFT_CLIENT_ID
    );
    assert!(url.query_pairs().all(|(k, _)| k != "scope"));
    assert_eq!(
        h.actions.last().unwrap()["url"],
        endpoint(&server_url(server).unwrap(), ".well-known/luft.json").as_str()
    );
    url.query_pairs()
        .find(|(k, _)| k == "state")
        .unwrap()
        .1
        .to_string()
}
fn login(c: &mut MobileClient, h: &mut Fake, server: &str, user: u64, exp: i64) -> String {
    let state = begin(c, h, server);
    h.responses.push_back((
        200,
        json!({"access_token":token(exp,user),"refresh_token":format!("refresh-{user}")}),
    ));
    let result = call(
        c,
        h,
        "finish_sign_in",
        json!({"url":format!("{CALLBACK}?code=code&state={state}")}),
    );
    assert!(result.get("error").is_none(), "{result}");
    assert!(!result.to_string().contains("refresh_token"));
    result["view"]["active_profile_id"]
        .as_str()
        .unwrap()
        .to_string()
}
#[test]
fn pkce_tamper_and_cancel_are_single_use_and_preserve_selection() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let id = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let state = begin(&mut c, &mut h, "https://two.test");
    let forged = call(
        &mut c,
        &mut h,
        "finish_sign_in",
        json!({"url":format!("{CALLBACK}?code=code&state=forged")}),
    );
    assert!(forged["error"].is_string());
    assert_eq!(forged["view"]["active_profile_id"], id);
    assert!(
        call(
            &mut c,
            &mut h,
            "finish_sign_in",
            json!({"url":format!("{CALLBACK}?code=code&state={state}")})
        )["error"]
            .is_string()
    );
    begin(&mut c, &mut h, "https://two.test");
    let cancelled = call(&mut c, &mut h, "cancel_sign_in", json!({}));
    assert_eq!(cancelled["view"]["active_profile_id"], id);
    assert!(c.attempt.is_none());
}
#[test]
fn connecting_github_saves_a_tuist_connection_without_signing_in() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let id = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    // A link opens Profile with Connect GitHub offered; it never starts the browser itself.
    let opened = call(
        &mut c,
        &mut h,
        "navigate",
        json!({"url":"luft://app/profile/github?server=https%3A%2F%2Fone.test"}),
    );
    assert_eq!(opened["view"]["navigation"]["tab"], "profile");
    assert_eq!(opened["view"]["navigation"]["connect_github"], true);
    assert_eq!(opened["view"]["navigation"]["path"], "/profile/github");
    assert!(c.attempt.is_none());
    let begin = |c: &mut MobileClient, h: &mut Fake| {
        h.responses.push_back((
            200,
            json!({"url":"https://tuist.test/integrations/github/connect?attempt=a"}),
        ));
        // The profile decides the server, not the caller.
        let begun = call(
            c,
            h,
            "begin_sign_in",
            json!({"provider":"github","profile_id":id,"server":"https://two.test"}),
        );
        assert_eq!(
            begun["data"]["url"],
            "https://tuist.test/integrations/github/connect?attempt=a"
        );
        let request = h.actions.last().unwrap().clone();
        assert_eq!(request["method"], "POST");
        assert_eq!(
            request["url"],
            "https://one.test/api/me/github-connection/attempts"
        );
        let body: Value = serde_json::from_str(request["body"].as_str().unwrap()).unwrap();
        assert_eq!(body["redirect_uri"], CALLBACK);
        let attempt = c.attempt.as_ref().unwrap();
        assert_eq!(body["code_challenge"], attempt.pkce.challenge.as_str());
        (
            body["state"].as_str().unwrap().to_string(),
            attempt.pkce.verifier.clone(),
        )
    };
    let (state, verifier) = begin(&mut c, &mut h);
    h.responses
        .push_back((200, json!({"connected":true,"login":"ana"})));
    let finished = call(
        &mut c,
        &mut h,
        "finish_sign_in",
        json!({"url":format!("{CALLBACK}?code=one-time&state={state}")}),
    );
    assert_eq!(finished["data"]["github"]["login"], "ana", "{finished}");
    let request = h.actions.last().unwrap();
    assert_eq!(request["url"], "https://one.test/api/me/github-connection");
    let body: Value = serde_json::from_str(request["body"].as_str().unwrap()).unwrap();
    assert_eq!(body, json!({"code":"one-time","code_verifier":verifier}));
    // Connecting never adds, switches or replaces a profile's sign-in.
    assert_eq!(finished["view"]["profiles"].as_array().unwrap().len(), 1);
    assert_eq!(finished["view"]["active_profile_id"], id);
    assert_eq!(c.vault.profiles[0].refresh, "refresh-1");
    // A code Tuist no longer accepts asks to connect again.
    let (state, _) = begin(&mut c, &mut h);
    h.responses.push_back((422, json!({"message":"expired"})));
    let expired = call(
        &mut c,
        &mut h,
        "finish_sign_in",
        json!({"url":format!("{CALLBACK}?code=old&state={state}")}),
    );
    assert_eq!(expired["error"], GITHUB_CONNECTION_EXPIRED);
    assert!(c.attempt.is_none());
    // Profile shows the connection and can remove it.
    h.responses
        .push_back((200, json!({"connected":true,"login":"ana"})));
    let shown = call(&mut c, &mut h, "github_connection", json!({}));
    assert_eq!(shown["data"]["login"], "ana");
    assert_eq!(h.actions.last().unwrap()["method"], "GET");
    h.responses
        .push_back((200, json!({"connected":false,"login":null})));
    let removed = call(&mut c, &mut h, "disconnect_github", json!({}));
    assert_eq!(removed["data"]["connected"], false);
    let request = h.actions.last().unwrap();
    assert_eq!(request["method"], "DELETE");
    assert_eq!(request["url"], "https://one.test/api/me/github-connection");
}
#[test]
fn callbacks_require_exact_route_and_unique_parameters() {
    for suffix in ["/", "/other", ":123", "@evil.test", ""] {
        let (mut c, mut h) = (MobileClient::new(), Fake::default());
        let state = begin(&mut c, &mut h, "https://one.test");
        let url = if suffix.is_empty() {
            format!("{CALLBACK}?code=x&state={state}&state={state}")
        } else {
            format!("{CALLBACK}{suffix}?code=x&state={state}")
        };
        assert!(call(&mut c, &mut h, "finish_sign_in", json!({"url":url}))["error"].is_string());
        assert!(c.attempt.is_none());
    }
}
#[test]
fn membership_refresh_preserves_navigation_unless_selected_organization_changes() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let id = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let path = "/threads/12345678-1234-5678-9abc-123456789abc";
    call(&mut c, &mut h, "navigate", json!({"url":path}));
    let before = call(&mut c, &mut h, "select_tab", json!({"tab":"profile"}));
    h.responses.extend([
        (200, json!({"organizations":[{"name":"team"}]})),
        (200, json!({"organizations":[{"name":"team"}]})),
    ]);
    let refreshed = call(&mut c, &mut h, "organizations", json!({}));
    assert_eq!(
        before["view"]["navigation"],
        refreshed["view"]["navigation"]
    );
    let after = call(&mut c, &mut h, "organizations", json!({}));
    assert_eq!(refreshed["view"], after["view"]);
    assert!(after.get("error").is_none());
    let selected = call(
        &mut c,
        &mut h,
        "select_organization",
        json!({"id":id,"name":"team"}),
    );
    // Profile, where the account menu is, stays selected.
    assert_eq!(selected["view"]["navigation"]["path"], "/profile");
    call(&mut c, &mut h, "navigate", json!({"url":path}));
    h.responses.push_back((200, json!({"organizations":[]})));
    let removed = call(&mut c, &mut h, "organizations", json!({}));
    assert_eq!(removed["view"]["navigation"]["path"], "/threads");
}
#[test]
fn multiple_origins_dedup_and_selection_are_durable() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let one = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let two = login(&mut c, &mut h, "https://two.test", 1, i64::MAX);
    assert_ne!(one, two);
    assert_eq!(login(&mut c, &mut h, "https://ONE.test/", 1, i64::MAX), one);
    assert_eq!(c.vault.profiles.len(), 2);
    h.fail_write = true;
    let failed = call(&mut c, &mut h, "switch_profile", json!({"id":two}));
    assert_eq!(failed["view"]["active_profile_id"], one);
    assert!(failed["error"].is_string());
    let failed = call(&mut c, &mut h, "sign_out", json!({}));
    assert_eq!(failed["view"]["active_profile_id"], one);
    h.fail_write = false;
    let result = call(&mut c, &mut h, "sign_out", json!({}));
    assert_eq!(result["view"]["active_profile_id"], two);
    let mut restored = MobileClient::new();
    let restored = call(&mut restored, &mut h, "snapshot", json!({}));
    for field in ["profiles", "active_profile_id", "generation"] {
        assert_eq!(restored["view"][field], result["view"][field]);
    }
    // Screen state is deliberately process-local, unlike saved accounts.
    assert_eq!(restored["view"]["navigation"]["path"], "/home");
}
#[test]
fn accounts_flatten_memberships_across_profiles_through_the_active_one() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let ben = login(&mut c, &mut h, "https://one.test", 2, i64::MAX);
    login(&mut c, &mut h, "https://two.test", 1, i64::MAX);
    h.responses.extend([
        (
            200,
            json!({"organizations":[{"name":"team"},{"name":"shared"}]}),
        ),
        (200, json!({"organizations":[{"name":"shared"}]})),
        (200, json!({"organizations":[{"name":"team"}]})),
    ]);
    call(&mut c, &mut h, "organizations", json!({}));
    let selected = call(
        &mut c,
        &mut h,
        "select_organization",
        json!({"id":ben,"name":"shared"}),
    );
    assert!(selected.get("error").is_none(), "{selected}");
    let rows: Vec<_> = selected["view"]["accounts"]
        .as_array()
        .unwrap()
        .iter()
        .map(|a| {
            (
                a["name"].as_str().unwrap(),
                a["server"].as_str().unwrap(),
                a["handle"].as_str().unwrap(),
                a["selected"].as_bool().unwrap(),
            )
        })
        .collect();
    assert_eq!(
        rows,
        [
            ("ana", "https://one.test/", "ana", false),
            ("ana", "https://two.test/", "ana", false),
            ("ben", "https://one.test/", "ben", false),
            // Both one.test logins belong to "shared"; the active login owns the row.
            ("shared", "https://one.test/", "ben", true),
            ("team", "https://one.test/", "ana", false),
            ("team", "https://two.test/", "ana", false),
        ]
    );
}
#[test]
fn rotated_pair_survives_failed_write_and_retries_before_any_network() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, 1);
    h.responses.push_back((
        200,
        json!({"access_token":token(i64::MAX,1),"refresh_token":"rotated-secret"}),
    ));
    h.fail_write = true;
    assert!(call(&mut c, &mut h, "projects", json!({}))["error"].is_string());
    assert_eq!(c.vault.profiles[0].refresh, "rotated-secret");
    let http_count = h.actions.iter().filter(|a| a["type"] == "http").count();
    assert!(call(&mut c, &mut h, "snapshot", json!({}))["error"].is_string());
    assert_eq!(
        h.actions.iter().filter(|a| a["type"] == "http").count(),
        http_count
    );
    h.fail_write = false;
    h.responses.push_back((200, json!({"projects":[]})));
    let result = call(&mut c, &mut h, "projects", json!({}));
    assert!(result.get("error").is_none());
    assert!(!result.to_string().contains("rotated-secret"));
    assert!(h.vault.as_ref().unwrap().contains("rotated-secret"));
    let token_requests: Vec<_> = h
        .actions
        .iter()
        .filter(|a| a["url"] == "https://one.test/oauth2/token")
        .collect();
    assert_eq!(token_requests.len(), 2); // code exchange + exactly one refresh
    assert!(
        token_requests.last().unwrap()["body"]
            .as_str()
            .unwrap()
            .contains(&format!("client_id={LUFT_CLIENT_ID}"))
    );
}
#[test]
fn transient_refresh_keeps_pair_definitive_rejection_blocks_profile() {
    for (status, body, reason) in [
        (503, json!({}), None),
        (400, json!({"error":"invalid_grant"}), Some("invalid_grant")),
        (401, json!({}), Some("unauthorized")),
        (
            200,
            json!({"access_token":"only"}),
            Some("incomplete_token_response"),
        ),
        (
            200,
            json!({"access_token":"malformed","refresh_token":"rotated-secret"}),
            Some("invalid_access_token"),
        ),
        (
            200,
            json!({"access_token":token(i64::MAX,2),"refresh_token":"rotated-secret"}),
            Some("identity_mismatch"),
        ),
    ] {
        let (mut c, mut h) = (MobileClient::new(), Fake::default());
        let id = login(&mut c, &mut h, "https://one.test", 1, 1);
        let before = call(&mut c, &mut h, "snapshot", json!({}));
        h.responses.push_back((status, body));
        let result = call(&mut c, &mut h, "projects", json!({}));
        assert!(result["error"].is_string());
        assert_eq!(result["view"]["profiles"][0]["id"], id);
        assert_eq!(result["view"]["profiles"][0]["rejected"], reason.is_some());
        let messages: Vec<_> = h
            .logs
            .iter()
            .filter(|message| message.starts_with("session:"))
            .map(String::as_str)
            .collect();
        if let Some(reason) = reason {
            assert_eq!(
                messages,
                [format!("session: refresh rejected reason={reason}")]
            );
            assert!(result["view"]["active_profile_id"].is_null());
            assert!(result["view"]["generation"].as_u64() > before["view"]["generation"].as_u64());
            assert!(
                call(
                    &mut c,
                    &mut h,
                    "select_organization",
                    json!({"id":id,"name":"ana"})
                )["error"]
                    .is_string()
            );
            let mut reopened = MobileClient::new();
            let snapshot = call(&mut reopened, &mut h, "snapshot", json!({}));
            assert!(snapshot["view"]["active_profile_id"].is_null());
            assert_eq!(
                login(&mut reopened, &mut h, "https://one.test", 1, i64::MAX),
                id
            );
            let snapshot = call(&mut reopened, &mut h, "snapshot", json!({}));
            assert_eq!(snapshot["view"]["active_profile_id"], id);
        } else {
            assert!(messages.is_empty());
            assert_eq!(result["view"]["active_profile_id"], id);
            assert_eq!(c.vault.profiles[0].refresh, "refresh-1");
        }
    }
}
#[test]
fn memberships_use_each_issuer_preserve_cache_on_error_and_scope_requests() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let one = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let two = login(&mut c, &mut h, "https://two.test", 1, i64::MAX);
    h.responses.extend([
        (200, json!({"organizations":[{"name":"team"}]})),
        (200, json!({"organizations":[{"name":"other"}]})),
    ]);
    assert!(
        call(&mut c, &mut h, "organizations", json!({}))
            .get("error")
            .is_none()
    );
    let actions: Vec<_> = h
        .actions
        .iter()
        .filter(|a| {
            a["url"]
                .as_str()
                .is_some_and(|u| u.ends_with("/api/organizations"))
        })
        .collect();
    assert_eq!(actions[0]["url"], "https://one.test/api/organizations");
    assert_eq!(actions[1]["url"], "https://two.test/api/organizations");
    assert!(
        call(
            &mut c,
            &mut h,
            "select_organization",
            json!({"id":one,"name":"team"})
        )
        .get("error")
        .is_none()
    );
    let count = h.actions.len();
    assert!(call(&mut c, &mut h, "previews", json!({"project":"other/app"}))["error"].is_string());
    assert_eq!(h.actions.len(), count);
    h.responses.push_back((
        200,
        json!({"previews":[],"pagination_metadata":{"has_next_page":false}}),
    ));
    assert!(
        call(
            &mut c,
            &mut h,
            "previews",
            json!({"project":"team/app","track":"beta","search":"notes"})
        )
        .get("error")
        .is_none()
    );
    let url = h.actions.last().unwrap()["url"].as_str().unwrap();
    assert!(url.starts_with("https://one.test/api/projects/team/app/previews?"));
    assert!(url.contains("track=beta") && url.contains("search=notes"));
    h.responses.extend([
        (
            200,
            json!({"threads":[
                {"id":"t1","status":"idle","archive_status":"active"},
                {"id":"t2","status":"shipping","archive_status":"active"},
                {"id":"t3","status":"running","archive_status":"archived"},
                {"id":"t4","status":"interrupted","archive_status":"active"},
                {"id":"t5","status":"queued","archive_status":"active"},
                {"id":"t6","status":"something_new","archive_status":"active"}
            ],"next_cursor":"c+/="}),
        ),
        (200, json!({"threads":[],"next_cursor":"c+/="})),
        (200, json!({"error":"not a page"})),
        (404, json!({"message":"Not found."})),
        (403, json!({})),
    ]);
    let page = call(&mut c, &mut h, "threads", json!({}));
    let sections: Vec<_> = page["data"]["threads"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| (t["section"].as_str().unwrap(), t["state"].as_str()))
        .collect();
    assert_eq!(
        sections,
        [
            ("recent", Some("completed")),
            ("in_progress", Some("running")),
            ("archived", Some("running")),
            ("recent", Some("failed")),
            ("in_progress", Some("queued")),
            ("recent", None)
        ]
    );
    // Threads follow the selected organization "team".
    assert_eq!(
        h.actions.last().unwrap()["url"],
        "https://one.test/api/accounts/team/threads"
    );
    let count = h.actions.len();
    assert!(call(&mut c, &mut h, "threads", json!({"cursor":""}))["error"].is_string());
    assert_eq!(h.actions.len(), count);
    let repeated = call(&mut c, &mut h, "threads", json!({"cursor":"c+/="}));
    assert_eq!(repeated["data"]["next_cursor"], Value::Null);
    assert_eq!(
        h.actions.last().unwrap()["url"],
        "https://one.test/api/accounts/team/threads?cursor=c%2B%2F%3D"
    );
    assert!(call(&mut c, &mut h, "threads", json!({}))["error"].is_string());
    let unavailable = call(&mut c, &mut h, "threads", json!({}));
    assert!(unavailable.get("error").is_none(), "{unavailable}");
    assert_eq!(unavailable["data"]["available"], false);
    assert_eq!(unavailable["data"]["reason"], "disabled");
    // A session the server refuses, such as one from before Luft's first-party client, is asked to sign in again.
    let forbidden = call(&mut c, &mut h, "threads", json!({}));
    assert!(forbidden.get("error").is_none(), "{forbidden}");
    assert_eq!(forbidden["data"]["reason"], "sign_in_required");
    h.responses.extend([(503, json!({})), (403, json!({}))]);
    assert!(call(&mut c, &mut h, "organizations", json!({}))["error"].is_string());
    let p = c.vault.profiles.iter().find(|p| p.id == one).unwrap();
    assert_eq!(p.organizations, ["team"]);
    assert!(!p.memberships_rejected);
    assert!(
        call(
            &mut c,
            &mut h,
            "select_organization",
            json!({"id":two,"name":"other"})
        )["error"]
            .is_string()
    );
}
#[test]
fn thread_attachments_preserve_bytes_and_retry_identity_without_text_only_offline_queueing() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let id = "6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";
    let file = json!({"name":"notes.txt", "mime_type":"text/plain", "data_base64":"SGVsbG8="});
    let args = json!({"id":id, "content":"", "attachments":[file.clone()]});
    h.offline = true;
    let offline = call(&mut c, &mut h, "send_message", args.clone());
    assert!(offline["error"].as_str().unwrap().contains("internet"));
    h.offline = false;
    assert_eq!(
        call(&mut c, &mut h, "flush_outbox", json!({}))["data"]["sent"],
        0
    );
    for _ in 0..3 {
        h.responses.push_back((503, json!({})));
    }
    call(&mut c, &mut h, "send_message", args.clone());
    call(&mut c, &mut h, "send_message", args.clone());
    let mut changed = args.clone();
    changed["attachments"][0]["data_base64"] = json!("V29ybGQ=");
    call(&mut c, &mut h, "send_message", changed);
    let posts: Vec<Value> = h
        .actions
        .iter()
        .filter(|a| {
            a["method"] == "POST" && a["url"].as_str().unwrap_or_default().ends_with("/messages")
        })
        .map(|a| serde_json::from_str(a["body"].as_str().unwrap()).unwrap())
        .collect();
    let last = &posts[posts.len() - 3..];
    assert_eq!(last[0]["attachments"], json!([file]));
    assert_eq!(last[0]["content"], "");
    assert_eq!(last[0]["request_id"], last[1]["request_id"]);
    assert_ne!(last[1]["request_id"], last[2]["request_id"]);
    let mut files = vec![file.clone(); 4];
    files[0]["data_base64"] =
        json!(base64::engine::general_purpose::STANDARD.encode(vec![42; 1_048_576]));
    let message = json!({"id":"message-1","role":"user","content":"","attachments":files});
    h.responses.push_back((
        200,
        json!({"id":id,"status":"idle","archive_status":"active","messages":[message.clone()]}),
    ));
    let sent = call(
        &mut c,
        &mut h,
        "send_message",
        json!({"id":id,"content":"","attachments":files}),
    );
    assert!(sent.get("error").is_none(), "{sent}");
    let cached = call(&mut c, &mut h, "cached_thread", json!({"id":id}));
    assert_eq!(
        cached["data"]["messages"][0]["attachments"],
        message["attachments"]
    );
    let count = h.actions.len();
    assert!(
        call(
            &mut c,
            &mut h,
            "send_message",
            json!({"id":id,"content":"x","attachments":vec![file; 5]})
        )["error"]
            .is_string()
    );
    for invalid in [
        json!({"name":"../secret", "mime_type":"text/plain", "data_base64":"YQ=="}),
        json!({"name":"empty", "mime_type":"text/plain", "data_base64":""}),
        json!({"name":"bad", "mime_type":"text/plain", "data_base64":"???"}),
        json!({"name":"large", "mime_type":"text/plain", "data_base64":base64::engine::general_purpose::STANDARD.encode(vec![42; 1_048_577])}),
    ] {
        assert!(
            call(
                &mut c,
                &mut h,
                "send_message",
                json!({"id":id,"content":"x","attachments":[invalid]})
            )["error"]
                .is_string()
        );
    }
    assert_eq!(h.actions.len(), count);
}

#[test]
fn conversations_start_on_the_server_without_a_repository_and_retry_idempotently() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let models = json!({"models":[
        {"provider":"chatgpt","id":"gpt-a","name":"A"},
        {"provider":"chatgpt","id":"gpt-b","name":"B"}
    ],"errors":[]});
    let id = "6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";
    h.responses.extend([
        (200, models.clone()),
        (503, json!({})),
        (200, models.clone()),
        (
            200,
            json!({"id":id,"status":"queued","archive_status":"active","repository":"",
                "messages":[{"role":"user","content":"Plan the release"}]}),
        ),
    ]);
    let posts = |h: &Fake| -> Vec<Value> {
        h.actions
            .iter()
            .filter(|a| a["method"] == "POST" && a["url"].as_str().unwrap().contains("/threads"))
            .map(|a| serde_json::from_str(a["body"].as_str().unwrap()).unwrap())
            .collect()
    };
    let content = json!({"content":"Plan the release"});
    assert!(call(&mut c, &mut h, "start_thread", content.clone())["error"].is_string());
    let started = call(&mut c, &mut h, "start_thread", content.clone());
    assert!(started.get("error").is_none(), "{started}");
    assert_eq!(started["data"]["working"], true);
    assert_eq!(started["data"]["section"], "in_progress");
    let sent = posts(&h);
    assert_eq!(
        h.actions.last().unwrap()["url"],
        "https://one.test/api/accounts/ana/threads"
    );
    assert_eq!(sent.len(), 2);
    // The first model answers, no repository is chosen, and a retry of the
    // failed request reuses its key so the server cannot create two threads.
    assert_eq!(sent[1]["model"], "gpt-a");
    assert_eq!(sent[1]["provider"], "chatgpt");
    assert!(sent[1].get("repository").is_none());
    assert_eq!(sent[0]["request_id"], sent[1]["request_id"]);
    let key = sent[0]["request_id"].as_str().unwrap();
    assert_eq!(key.len(), 36);
    assert_eq!(&key[14..15], "4");
    assert!("89ab".contains(&key[19..20]));

    // A new conversation, even with the same text, gets a new key once the first succeeded.
    h.responses.extend([
        (200, models.clone()),
        (
            200,
            json!({"id":id,"status":"idle","archive_status":"active","messages":[]}),
        ),
    ]);
    call(&mut c, &mut h, "start_thread", content.clone());
    assert_ne!(posts(&h)[2]["request_id"], sent[1]["request_id"]);

    h.responses.extend([
        (
            200,
            json!({"id":id,"status":"idle","archive_status":"active","messages":[]}),
        ),
        (
            200,
            json!({"id":id,"status":"queued","archive_status":"active","messages":[]}),
        ),
    ]);
    let thread = call(&mut c, &mut h, "thread", json!({"id":id,"before":40}));
    assert_eq!(thread["data"]["working"], false);
    assert_eq!(thread["data"]["state"], "completed");
    assert_eq!(
        h.actions.last().unwrap()["url"],
        format!("https://one.test/api/accounts/ana/threads/{id}?before=40")
    );
    let replied = call(
        &mut c,
        &mut h,
        "send_message",
        json!({"id":id,"content":"And the changelog?"}),
    );
    assert_eq!(replied["data"]["working"], true);
    assert_eq!(
        h.actions.last().unwrap()["url"],
        format!("https://one.test/api/accounts/ana/threads/{id}/messages")
    );
    assert_eq!(posts(&h)[3]["content"], "And the changelog?");

    let count = h.actions.len();
    for args in [
        json!({"id":"../../projects","content":"x"}),
        json!({"id":id,"content":"  "}),
    ] {
        assert!(call(&mut c, &mut h, "send_message", args)["error"].is_string());
    }
    assert_eq!(h.actions.len(), count);

    h.responses.extend([
        (200, json!({"models":[],"errors":[{"provider":"claude"}]})),
        (404, json!({"message":"Not found."})),
    ]);
    let no_model = call(&mut c, &mut h, "start_thread", content.clone());
    assert!(no_model["error"].as_str().unwrap().contains("ChatGPT"));
    let disabled = call(&mut c, &mut h, "start_thread", content);
    assert_eq!(disabled["error"], THREADS_UNAVAILABLE);
    assert_eq!(posts(&h).len(), 4);
}

#[test]
fn workspace_retry_preserves_saved_request_and_updates_cached_status() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let id = "6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";
    let run = "7f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";
    let message = json!({"id":"saved-message","role":"user","content":"are you there?"});
    h.responses.push_back((200, json!({"id":id,"status":"workspace_unavailable",
        "archive_status":"active","can_retry_workspace":true,"workspace_retry_run_id":run,"messages":[message.clone()]})));
    let blocked = call(&mut c, &mut h, "thread", json!({"id":id}));
    assert_eq!(blocked["data"]["state"], "workspace_unavailable");
    assert_eq!(blocked["data"]["working"], false);
    assert_eq!(blocked["data"]["can_retry_workspace"], true);
    h.offline = true;
    assert!(
        call(
            &mut c,
            &mut h,
            "retry_workspace",
            json!({"id":id,"run_id":run})
        )["error"]
            .is_string()
    );
    assert_eq!(
        call(&mut c, &mut h, "cached_thread", json!({"id":id}))["data"]["state"],
        "workspace_unavailable"
    );
    h.offline = false;
    h.responses.push_back((200,json!({"id":id,"status":"resuming_workspace","archive_status":"active","messages":[message.clone()]})));
    let retried = call(
        &mut c,
        &mut h,
        "retry_workspace",
        json!({"id":id,"run_id":run}),
    );
    assert_eq!(retried["data"]["working"], true);
    assert_eq!(retried["data"]["can_retry_workspace"], false);
    assert_eq!(retried["data"]["messages"], json!([message]));
    assert_eq!(
        h.actions.last().unwrap()["url"],
        format!("https://one.test/api/accounts/ana/threads/{id}/retry-workspace")
    );
    let body: Value =
        serde_json::from_str(h.actions.last().unwrap()["body"].as_str().unwrap()).unwrap();
    assert_eq!(body, json!({"run_id":run}));
    assert_eq!(
        call(&mut c, &mut h, "cached_thread", json!({"id":id}))["data"]["state"],
        "resuming_workspace"
    );
}

#[test]
fn workspace_readiness_is_live_only_and_not_replayed_from_cached_history() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let id = "6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";
    h.responses.push_back((
        200,
        json!({"id":id,"status":"running","archive_status":"active",
            "workspace_ready_id":"threads:run:3","messages":[]}),
    ));
    let live = call(&mut c, &mut h, "thread", json!({"id":id}));
    assert_eq!(live["data"]["workspace_ready_id"], "threads:run:3");
    let cached = call(&mut c, &mut h, "cached_thread", json!({"id":id}));
    assert!(cached["data"]["workspace_ready_id"].is_null());
    h.offline = true;
    let offline = call(&mut c, &mut h, "thread", json!({"id":id}));
    assert_eq!(offline["data"]["freshness"]["state"], "cached");
    assert!(offline["data"]["workspace_ready_id"].is_null());
    h.offline = false;
    for status in ["idle", "failed"] {
        h.responses.push_back((
            200,
            json!({"id":id,"status":status,"archive_status":"active",
                "workspace_ready_id":"threads:run:3","messages":[]}),
        ));
        let ended = call(&mut c, &mut h, "thread", json!({"id":id}));
        assert!(ended["data"]["workspace_ready_id"].is_null());
    }
}
#[test]
fn complete_project_enumeration_detects_repeated_pages_and_filters_account() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    h.responses.extend([
        (200,json!({"projects":[{"full_name":"ana/first"},{"full_name":"other/hidden"}],"pagination_metadata":{"has_next_page":true}})),
        (200,json!({"projects":[{"full_name":"ana/second"}],"pagination_metadata":{"has_next_page":false}}))]);
    let result = call(&mut c, &mut h, "projects", json!({}));
    assert_eq!(result["data"]["projects"].as_array().unwrap().len(), 2);
    assert!(
        h.actions.last().unwrap()["url"]
            .as_str()
            .unwrap()
            .contains("page=2")
    );
    let page = (
        200,
        json!({"projects":[{"full_name":"ana/first"}],"pagination_metadata":{"has_next_page":true}}),
    );
    h.responses.extend([page.clone(), page]);
    assert_eq!(
        call(&mut c, &mut h, "projects", json!({}))["error"],
        "Project pagination did not advance"
    );
}
#[test]
fn filters_reject_ignored_semantics_and_tracks_keep_full_counts() {
    assert!(
        validate_filters(
            &json!({"previews":[{"track":"BETA","release_notes":"Full NOTES here"}]}),
            &json!({"track":"beta","search":"notes"})
        )
        .is_ok()
    );
    assert!(
        validate_filters(
            &json!({"previews":[{"track":null}]}),
            &json!({"track":"beta"})
        )
        .is_err()
    );
    assert!(
        validate_filters(
            &json!({"previews":[{"display_name":"different"}]}),
            &json!({"search":"notes"})
        )
        .is_err()
    );
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let summary = json!({"total_count":100,"tracks":[{"name":"beta","count":60}]});
    h.responses.push_back((200, summary.clone()));
    assert_eq!(
        call(&mut c, &mut h, "tracks", json!({"project":"ana/app"}))["data"],
        summary
    );
    assert_eq!(
        h.actions.last().unwrap()["url"],
        "https://one.test/api/projects/ana/app/previews/tracks"
    );
}
#[test]
fn unsafe_servers_fail_without_a_request() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    assert!(
        call(
            &mut c,
            &mut h,
            "begin_sign_in",
            json!({"server":"http://evil.test"})
        )["error"]
            .is_string()
    );
    assert!(h.actions.iter().all(|a| a["type"] != "http"));
    assert!(c.attempt.is_none());
}
#[test]
fn servers_without_luft_client_refuse_sign_in_before_the_browser() {
    // A 404 (no discovery), discovery without the client, or another client ID.
    for response in [
        (404, Value::Null),
        (200, json!({"network_trusted_cache_access":false})),
        (200, json!({"luft_oauth_client_id":"another-client"})),
    ] {
        let (mut c, mut h) = (MobileClient::new(), Fake::default());
        h.responses.push_back(response);
        let result = call(
            &mut c,
            &mut h,
            "begin_sign_in",
            json!({"server":"https://old.test"}),
        );
        assert_eq!(result["error"], UNSUPPORTED_SERVER, "{result}");
        assert!(c.attempt.is_none());
    }
}
#[test]
fn detail_and_delete_paths_are_project_scoped() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    for op in ["preview", "delete_preview"] {
        h.responses.push_back((200, json!({"id":"opaque"})));
        assert!(
            call(
                &mut c,
                &mut h,
                op,
                json!({"project":"ana/app","id":"opaque"})
            )
            .get("error")
            .is_none()
        );
        let action = h.actions.last().unwrap();
        assert_eq!(
            action["url"],
            "https://one.test/api/projects/ana/app/previews/opaque"
        );
        assert_eq!(
            action["method"],
            if op == "preview" { "GET" } else { "DELETE" }
        );
    }
    h.responses.push_back((204, Value::Null));
    assert!(
        call(&mut c, &mut h, "delete_account", json!({}))
            .get("error")
            .is_none()
    );
    assert_eq!(
        h.actions
            .iter()
            .rev()
            .find(|a| a["type"] == "http")
            .unwrap()["url"],
        "https://one.test/api/accounts/ana"
    );
    assert!(c.vault.profiles.is_empty());
}

fn preview(id: &str, kind: &str, platform: &str, binary_id: Value) -> Value {
    json!({"id":id, "version":"0.1.0", "git_commit_sha":format!("{id}0123456789"),
        "url":format!("https://tuist.dev/tuist/luft/previews/{id}"),
        "device_url":format!("itms-services://?action=download-manifest&url=https%3A%2F%2Ftuist.dev%2F{id}"),
        "builds":[{"type":kind, "supported_platforms":[platform], "binary_id":binary_id,
            "url":format!("https://storage.test/{id}")}]})
}

#[test]
fn preview_updates_compare_the_newest_identified_build_through_luft() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://luft.work", 1, i64::MAX);
    // The selected profile is self-hosted; updates still use the hosted Luft API.
    login(&mut c, &mut h, "https://one.test", 2, i64::MAX);
    let page = json!({"previews":[
        // Newest first: an unidentifiable build and another platform's build are skipped.
        preview("unidentified", "apk", "android", Value::Null),
        preview("ios", "ipa", "ios", json!("ios-id")),
        preview("newer", "apk", "android", json!("abc123")),
        preview("running", "apk", "android", json!("def456")),
    ]});
    h.responses.push_back((200, page.clone()));
    let result = call(
        &mut c,
        &mut h,
        "preview_update",
        json!({"platform":"android","binary_id":"def456"}),
    );
    assert!(result.get("error").is_none(), "{result}");
    let update = &result["data"]["update"];
    assert_eq!(update["id"], "newer");
    assert_eq!(update["commit"], "newer01");
    assert_eq!(update["install_url"], "https://storage.test/newer");
    assert_eq!(
        result["data"]["suggest"], true,
        "a newer build is suggested"
    );
    let request = h.actions.last().unwrap();
    assert_eq!(
        request["url"],
        "https://luft.work/api/projects/tuist/luft/previews?track=internal&supported_platforms=android&page=1&page_size=20"
    );
    assert_eq!(
        request["headers"]["Authorization"],
        format!("Bearer {}", token(i64::MAX, 1))
    );

    // Later checks, such as returning to the foreground, still report the build
    // without suggesting it again.
    h.responses.push_back((200, page.clone()));
    let again = call(
        &mut c,
        &mut h,
        "preview_update",
        json!({"platform":"android","binary_id":"def456"}),
    );
    assert_eq!(again["data"]["update"]["id"], "newer");
    assert_eq!(again["data"]["suggest"], false);

    // Running the newest identified build, even with different hex case, is current.
    h.responses.push_back((200, page.clone()));
    let current = call(
        &mut c,
        &mut h,
        "preview_update",
        json!({"platform":"android","binary_id":"ABC123"}),
    );
    assert_eq!(current["data"], json!({"update":null,"suggest":false}));

    // iOS installs through the preview's over-the-air manifest. Another build
    // than the one last suggested is suggested again.
    h.responses.push_back((200, page));
    let ios = call(
        &mut c,
        &mut h,
        "preview_update",
        json!({"platform":"ios","binary_id":"other"}),
    );
    assert_eq!(
        ios["data"]["update"]["install_url"],
        "itms-services://?action=download-manifest&url=https%3A%2F%2Ftuist.dev%2Fios"
    );
    assert_eq!(ios["data"]["suggest"], true);

    // Without access to the project there is nothing to install, and nothing to report.
    h.responses.push_back((403, json!({})));
    let denied = call(
        &mut c,
        &mut h,
        "preview_update",
        json!({"platform":"android","binary_id":"def456"}),
    );
    assert!(denied.get("error").is_none(), "{denied}");
    assert_eq!(denied["data"], json!({"update":null,"suggest":false}));
}

#[test]
fn preview_updates_need_a_tuist_dev_profile() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let requests = h.actions.len();
    let result = call(
        &mut c,
        &mut h,
        "preview_update",
        json!({"platform":"macos","binary_id":"id"}),
    );
    assert_eq!(result["data"], json!({"update":null}));
    assert_eq!(
        h.actions.len(),
        requests,
        "no request leaves for another server"
    );
    assert!(
        call(
            &mut c,
            &mut h,
            "preview_update",
            json!({"platform":"linux","binary_id":"id"})
        )["error"]
            .is_string()
    );
}

#[test]
fn proactive_refresh_for_discovery_never_uses_the_active_issuer_for_another_profile() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let soon = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64
        + 29;
    login(&mut c, &mut h, "https://one.test", 1, soon);
    login(&mut c, &mut h, "https://two.test", 2, soon);
    let start = h.actions.len();
    h.responses.extend([
        (
            200,
            json!({"access_token":token(i64::MAX,1),"refresh_token":"new-one"}),
        ),
        (200, json!({"organizations":[]})),
        (
            200,
            json!({"access_token":token(i64::MAX,2),"refresh_token":"new-two"}),
        ),
        (200, json!({"organizations":[]})),
    ]);
    assert!(
        call(&mut c, &mut h, "organizations", json!({}))
            .get("error")
            .is_none()
    );
    let requests: Vec<_> = h.actions[start..]
        .iter()
        .filter(|a| a["type"] == "http")
        .collect();
    assert_eq!(requests[0]["url"], "https://one.test/oauth2/token");
    assert!(
        requests[0]["body"]
            .as_str()
            .unwrap()
            .contains("refresh_token=refresh-1")
    );
    assert_eq!(requests[2]["url"], "https://two.test/oauth2/token");
    assert!(
        requests[2]["body"]
            .as_str()
            .unwrap()
            .contains("refresh_token=refresh-2")
    );
}

#[test]
fn selection_write_failure_preserves_organization_and_generation() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let id = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    h.responses
        .push_back((200, json!({"organizations":[{"name":"team"}]})));
    let before = call(&mut c, &mut h, "organizations", json!({}));
    h.fail_write = true;
    let after = call(
        &mut c,
        &mut h,
        "select_organization",
        json!({"id":id,"name":"team"}),
    );
    assert_eq!(before["view"], after["view"]);
    assert!(after["error"].is_string());
}

#[test]
fn credential_fields_and_echoed_values_are_not_returned_to_frontends() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let access = c.vault.profiles[0].access.clone();
    h.responses.push_back((
        200,
        json!({"id":"opaque","access_token":access,
        "nested":{"refresh_token":"refresh-1","echo":"Bearer refresh-1"}}),
    ));
    let result = call(
        &mut c,
        &mut h,
        "preview",
        json!({"project":"ana/app","id":"opaque"}),
    );
    assert!(!result.to_string().contains("refresh-1"));
    assert!(!result.to_string().contains(&access));
    assert!(result["data"].get("access_token").is_none());
    assert!(result["data"]["nested"].get("refresh_token").is_none());
}

#[test]
fn profiles_that_used_the_tuist_app_session_are_dropped_on_load() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let own = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let mut vault: Value = serde_json::from_str(h.vault.as_ref().unwrap()).unwrap();
    let mut legacy = vault["profiles"][0].clone();
    legacy["id"] = json!("legacy");
    legacy["server"] = json!("https://tuist.dev/");
    legacy["access"] = json!("");
    legacy["refresh"] = json!("");
    legacy["shared"] = json!("https://tuist.dev");
    vault["profiles"].as_array_mut().unwrap().push(legacy);
    let mut direct = vault["profiles"][0].clone();
    direct["id"] = json!("direct-tuist");
    direct["server"] = json!("https://tuist.dev/");
    direct["access"] = json!(format!(
        "e30.{}.signature",
        URL_SAFE_NO_PAD.encode(json!({"sub":"2","type":"account","exp":i64::MAX}).to_string())
    ));
    vault["profiles"].as_array_mut().unwrap().push(direct);
    vault["active_profile_id"] = json!("legacy");
    vault["unlinked"] = json!([["https://tuist.dev", "account-2"]]);
    h.vault = Some(vault.to_string());
    h.actions.clear();

    let mut c = MobileClient::new();
    let view = call(&mut c, &mut h, "snapshot", json!({}))["view"].clone();

    assert_eq!(view["profiles"].as_array().unwrap().len(), 1);
    assert_eq!(view["active_profile_id"], own);
    let stored: Value = serde_json::from_str(h.vault.as_ref().unwrap()).unwrap();
    assert_eq!(stored["profiles"].as_array().unwrap().len(), 1);
    assert_eq!(stored["active_profile_id"], own);
    assert!(stored.get("unlinked").is_none());
    let types: Vec<_> = h.actions.iter().map(|a| a["type"].clone()).collect();
    assert_eq!(types, [json!("read"), json!("write")]);

    // A corrupt vault fails closed instead of panicking in the migration.
    h.vault = Some("[]".into());
    let mut c = MobileClient::new();
    assert!(call(&mut c, &mut h, "snapshot", json!({}))["error"].is_string());
}

#[test]
fn url_navigation_survives_login_preserves_tab_stacks_and_resets_between_profiles() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let path = "/threads/12345678-1234-5678-9abc-123456789abc";
    call(
        &mut c,
        &mut h,
        "navigate",
        json!({"url":format!("https://one.test/luft{path}")}),
    );
    let first = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let nav = call(&mut c, &mut h, "snapshot", json!({}))["view"]["navigation"].clone();
    assert_eq!(nav["path"], path);
    assert_eq!(nav["tab"], "threads");
    assert_eq!(nav["thread_id"], "12345678-1234-5678-9abc-123456789abc");
    call(&mut c, &mut h, "select_tab", json!({"tab":"profile"}));
    assert_eq!(
        call(&mut c, &mut h, "select_tab", json!({"tab":"threads"}))["view"]["navigation"]["path"],
        path
    );
    let invalid = call(
        &mut c,
        &mut h,
        "navigate",
        json!({"url":"https://two.test/luft/profile"}),
    );
    assert!(invalid["error"].is_string());
    assert_eq!(invalid["view"]["navigation"]["path"], path);
    assert_eq!(
        call(&mut c, &mut h, "navigation_back", json!({}))["view"]["navigation"]["path"],
        "/threads"
    );
    call(&mut c, &mut h, "navigate", json!({"url":path}));
    login(&mut c, &mut h, "https://two.test", 2, i64::MAX);
    assert_eq!(
        call(&mut c, &mut h, "snapshot", json!({}))["view"]["navigation"]["path"],
        "/threads"
    );
    assert_eq!(
        call(&mut c, &mut h, "switch_profile", json!({"id":first}))["view"]["navigation"]["path"],
        "/threads"
    );
    // Switching from Profile, where the account menu is, stays on Profile.
    let second = call(&mut c, &mut h, "snapshot", json!({}))["view"]["profiles"][1]["id"].clone();
    call(&mut c, &mut h, "select_tab", json!({"tab":"profile"}));
    let nav =
        call(&mut c, &mut h, "switch_profile", json!({"id":second}))["view"]["navigation"].clone();
    assert_eq!(
        (nav["tab"].as_str(), nav["path"].as_str()),
        (Some("profile"), Some("/profile"))
    );
    // Another account's open lounge closes, but Lounges stays selected.
    call(
        &mut c,
        &mut h,
        "navigate",
        json!({"url":"/lounges/12345678-1234-5678-9abc-123456789abc"}),
    );
    let nav =
        call(&mut c, &mut h, "switch_profile", json!({"id":first}))["view"]["navigation"].clone();
    assert_eq!(
        (nav["tab"].as_str(), nav["path"].as_str()),
        (Some("lounges"), Some("/lounges"))
    );
    assert!(nav["lounge_id"].is_null());
}

#[test]
fn pending_navigation_revalidates_server_and_is_consumed_after_sign_in() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    call(
        &mut c,
        &mut h,
        "navigate",
        json!({"url":"luft://app/profile"}),
    );
    let state = begin(&mut c, &mut h, "https://other.test");
    h.responses.push_back((
        200,
        json!({"access_token":token(i64::MAX,1),"refresh_token":"refresh-1"}),
    ));
    let result = call(
        &mut c,
        &mut h,
        "finish_sign_in",
        json!({"url":format!("{CALLBACK}?code=code&state={state}")}),
    );
    assert!(result["error"].is_string());
    assert!(result["view"]["active_profile_id"].is_string());
    assert_eq!(result["view"]["navigation"]["path"], "/home");
    assert!(
        call(&mut c, &mut h, "snapshot", json!({}))
            .get("error")
            .is_none()
    );
}

#[test]
fn pending_link_survives_reauthentication_of_the_same_profile() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let id = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    h.responses.push_back((401, json!({})));
    assert!(call(&mut c, &mut h, "organizations", json!({}))["error"].is_string());
    let queued = call(
        &mut c,
        &mut h,
        "navigate",
        json!({"url":"https://one.test/luft/profile"}),
    );
    assert!(queued.get("error").is_none());
    assert_eq!(queued["view"]["navigation"]["path"], "/home");
    assert_eq!(login(&mut c, &mut h, "https://one.test", 1, i64::MAX), id);
    let resumed = call(&mut c, &mut h, "snapshot", json!({}));
    assert_eq!(resumed["view"]["navigation"]["path"], "/profile");
}

#[test]
fn conditional_navigation_does_not_override_newer_navigation_or_sessions() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let before = call(&mut c, &mut h, "snapshot", json!({}));
    let args = json!({"url":"/profile", "if_generation":before["view"]["generation"],
        "if_revision":before["view"]["navigation"]["revision"]});
    let applied = call(&mut c, &mut h, "navigate", args.clone());
    assert_eq!(applied["view"]["navigation"]["path"], "/profile");
    call(&mut c, &mut h, "navigate", json!({"url":"/threads"}));
    let stale = call(&mut c, &mut h, "navigate", args);
    assert_eq!(stale["view"]["navigation"]["path"], "/threads");
    login(&mut c, &mut h, "https://two.test", 2, i64::MAX);
    let current = call(&mut c, &mut h, "snapshot", json!({}));
    let stale_session = call(
        &mut c,
        &mut h,
        "navigate",
        json!({"url":"/profile",
        "if_generation":before["view"]["generation"],
        "if_revision":current["view"]["navigation"]["revision"]}),
    );
    assert_eq!(stale_session["view"]["navigation"]["path"], "/threads");
}

#[test]
fn new_thread_route_opens_start_conversation_until_any_other_navigation() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    // Signed out, a shortcut's request waits for sign-in like any link.
    let queued = call(
        &mut c,
        &mut h,
        "navigate",
        json!({"url":"/threads/new/dictation"}),
    );
    assert!(queued["view"]["navigation"]["compose"].is_null());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let nav = &call(&mut c, &mut h, "snapshot", json!({}))["view"]["navigation"];
    assert_eq!(nav["compose"], "dictation");
    assert_eq!(nav["path"], "/threads/new/dictation");
    assert_eq!(nav["tab"], "threads");
    assert!(nav["thread_id"].is_null());

    let thread = "12345678-1234-5678-9abc-123456789abc";
    call(
        &mut c,
        &mut h,
        "navigate",
        json!({"url":format!("/threads/{thread}")}),
    );
    let opened = call(&mut c, &mut h, "navigate", json!({"url":"/threads/new"}));
    let nav = &opened["view"]["navigation"];
    assert_eq!(nav["compose"], "text");
    assert!(
        nav["thread_id"].is_null(),
        "starting pops the open conversation"
    );

    for (operation, args) in [
        ("select_tab", json!({"tab":"profile"})),
        ("navigation_back", json!({})),
        ("navigate", json!({"url":format!("/threads/{thread}")})),
    ] {
        call(&mut c, &mut h, "navigate", json!({"url":"/threads/new"}));
        let nav = &call(&mut c, &mut h, operation, args)["view"]["navigation"];
        assert!(nav["compose"].is_null(), "{operation}");
        assert_ne!(nav["path"], "/threads/new", "{operation}");
    }
}

#[test]
fn luft_route_catalog_roundtrips_and_rejects_ambiguous_urls() {
    use crate::navigation::{Destination, Link};
    let server = Url::parse("https://one.test/base/").unwrap();
    for (path, destination) in [
        ("/profile", Destination::Profile),
        ("/profile/github", Destination::ConnectGitHub),
        ("/threads", Destination::THREADS),
        ("/threads/new", Destination::NewThread { dictate: false }),
        (
            "/threads/12345678-1234-5678-9abc-123456789abc",
            Destination::Conversation("threads", "12345678-1234-5678-9abc-123456789abc".into()),
        ),
        ("/lounges", Destination::List("lounges")),
        (
            "/lounges/12345678-1234-5678-9abc-123456789abc",
            Destination::Conversation("lounges", "12345678-1234-5678-9abc-123456789abc".into()),
        ),
        (
            "/dms/12345678-1234-5678-9abc-123456789abc",
            Destination::Conversation("dms", "12345678-1234-5678-9abc-123456789abc".into()),
        ),
        (
            "/threads/12345678-1234-5678-9abc-123456789abc/snooze",
            Destination::Snooze("12345678-1234-5678-9abc-123456789abc".into()),
        ),
    ] {
        for value in [
            path.to_owned(),
            format!("https://one.test/base/luft{path}"),
            format!("luft://app{path}?server=https%3A%2F%2Fone.test%2Fbase"),
        ] {
            let route = Link::parse(&value).unwrap().resolve(&server).unwrap();
            assert_eq!(route, destination);
            assert_eq!(route.path(), path);
        }
    }
    assert_eq!(
        Link::parse("/threads/new/dictation")
            .unwrap()
            .resolve(&server)
            .unwrap(),
        Destination::NewThread { dictate: true }
    );
    for value in [
        "luft://app/threads/new/dictation",
        "luft://app/threads/new/dictation?server=https%3A%2F%2Fone.test%2Fbase",
        "https://one.test/base/luft/threads/new/dictation",
        "/threads/invalid",
        "/threads/new/",
        "/threads/new?dictate",
        "/threads/new/voice",
        "/threads/------------------------------------",
        "/threads/",
        "/lounges/not-an-id",
        "/threads/new/snooze",
        "/threads/snooze",
        "/lounges/12345678-1234-5678-9abc-123456789abc/snooze",
        "/threads/12345678-1234-5678-9abc-123456789abc/snooze/",
        "/channels",
        "/ops",
        "luft://app/ops",
        "/profile?",
        "/profile#fragment",
        "//profile",
        "luft://oauth-callback?code=secret",
        "luft://user@app/profile",
        "luft://app:123/profile",
        "luft://app/profile?unknown=1",
        "luft://app/profile?server=https://one.test&server=https://one.test",
        "luft://app/a/../profile",
        "luft://app/%70rofile",
        "luft://app/profile#",
        "https://one.test/base/luft/../luft/profile",
        "http://one.test/luft/profile",
        "https://one.test/base/luft/profile?token=secret",
        "https://one.test/base/luft/threads/not-an-id",
    ] {
        assert!(Link::parse(value).is_err(), "{value}");
    }
    for value in [
        "https://one.test/luft/profile",
        "https://one.test/base-other/luft/profile",
        "https://one.test:8443/base/luft/profile",
        "https://two.test/base/luft/profile",
    ] {
        assert!(
            Link::parse(value).unwrap().resolve(&server).is_err(),
            "{value}"
        );
    }
}
#[test]
fn offline_reads_come_from_the_store_and_queued_threads_replay_once_online() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let seen = "6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";
    h.responses.push_back((
        200,
        json!({"threads":[{"id":seen,"title":"Release plan","status":"idle","archive_status":"active"}],"next_cursor":null}),
    ));
    let live = call(&mut c, &mut h, "threads", json!({}));
    assert_eq!(live["data"]["freshness"]["state"], "live");

    // On a plane: the inbox still renders, and new threads queue.
    h.offline = true;
    let cached = call(&mut c, &mut h, "threads", json!({}));
    assert!(cached.get("error").is_none(), "{cached}");
    assert_eq!(cached["data"]["freshness"]["state"], "cached");
    assert_eq!(cached["data"]["threads"][0]["id"], seen);
    let queued = call(
        &mut c,
        &mut h,
        "start_thread",
        json!({"content":"Idea one"}),
    );
    assert_eq!(queued["data"]["freshness"]["state"], "queued");
    let local_id = queued["data"]["id"].as_str().unwrap().to_string();
    let reopened = call(&mut c, &mut h, "thread", json!({"id":local_id}));
    assert_eq!(reopened["data"]["messages"][0]["content"], "Idea one");
    // Earlier pages are never stored: offline they fail rather than repeat the latest page.
    let earlier = call(&mut c, &mut h, "thread", json!({"id":seen,"before":10}));
    assert!(earlier.get("error").is_some(), "{earlier}");
    // Relaunched, still offline: the store is on disk, not in memory. Replacing
    // the client closes its database, which Windows needs before sign-out
    // can delete the file.
    c = MobileClient::new();
    let inbox = call(&mut c, &mut h, "cached_threads", json!({}));
    assert_eq!(inbox["data"]["threads"][0]["pending"], true);
    assert_eq!(inbox["data"]["threads"][1]["id"], seen);
    assert_eq!(inbox["data"]["freshness"]["state"], "cached");
    // A conversation never opened on this device says so instead of looking empty.
    let unseen = call(
        &mut c,
        &mut h,
        "cached_thread",
        json!({"id":"7f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53"}),
    );
    assert_eq!(unseen["data"]["freshness"]["state"], "never_loaded");

    // Back online: the queued thread is sent with the key it was queued with.
    h.offline = false;
    h.responses.extend([
        (200, json!({"models":[{"provider":"chatgpt","id":"gpt-a"}],"errors":[]})),
        (
            200,
            json!({"id":"8f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53","status":"queued","archive_status":"active",
                "messages":[{"role":"user","content":"Idea one"}]}),
        ),
    ]);
    let flushed = call(&mut c, &mut h, "flush_outbox", json!({}));
    assert_eq!(flushed["data"]["sent"], 1, "{flushed}");
    let body: Value =
        serde_json::from_str(h.actions.last().unwrap()["body"].as_str().unwrap()).unwrap();
    assert_eq!(body["request_id"], local_id);
    // The sent thread stays in the inbox under the server's id.
    let after = call(&mut c, &mut h, "cached_threads", json!({}));
    let ids: Vec<_> = after["data"]["threads"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| t["id"].clone())
        .collect();
    assert_eq!(
        ids,
        [json!("8f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53"), json!(seen)]
    );

    // Signing out removes the profile's database.
    call(&mut c, &mut h, "sign_out", json!({}));
    let left: Vec<_> = std::fs::read_dir(h.directory.as_ref().unwrap())
        .unwrap()
        .collect();
    assert!(left.is_empty(), "{left:?}");
}
#[test]
fn boot_migrates_each_store_once_and_keeps_queued_writes() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let first = call(&mut c, &mut h, "boot", json!({}));
    let names: Vec<_> = store::MIGRATIONS.iter().map(|(name, _)| *name).collect();
    assert_eq!(
        first["data"]["stores"][0]["migrated"],
        json!(names),
        "{first}"
    );
    assert!(
        h.logs
            .iter()
            .any(|l| l.ends_with("migrated create_local_store"))
    );
    assert_eq!(h.logs.last().unwrap(), "boot: ready");

    h.offline = true;
    call(
        &mut c,
        &mut h,
        "start_thread",
        json!({"content":"Idea one"}),
    );

    // Relaunched: nothing left to migrate, and the queued write is still there.
    let mut c = MobileClient::new();
    let again = call(&mut c, &mut h, "boot", json!({}));
    assert_eq!(again["data"]["stores"][0]["migrated"], json!([]), "{again}");
    let inbox = call(&mut c, &mut h, "cached_threads", json!({}));
    assert_eq!(inbox["data"]["threads"][0]["title"], "Idea one");

    // A database written by a newer build is refused, not misread.
    let profile = again["view"]["active_profile_id"]
        .as_str()
        .unwrap()
        .to_string();
    let directory = h.directory.clone().unwrap();
    let path = directory.join(format!("{profile}.sqlite3"));
    rusqlite::Connection::open(&path)
        .unwrap()
        .pragma_update(None, "user_version", store::MIGRATIONS.len() as i64 + 1)
        .unwrap();
    let mut c = MobileClient::new();
    let newer = call(&mut c, &mut h, "boot", json!({}));
    assert_eq!(newer["data"]["stores"], json!([]), "{newer}");
    assert!(
        h.logs
            .iter()
            .any(|l| l.ends_with("newer version of the app"))
    );
}

fn sent_body(h: &Fake) -> Value {
    serde_json::from_str(h.actions.last().unwrap()["body"].as_str().unwrap()).unwrap()
}
const SERVER_ID: &str = "8f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";
fn server_thread(messages: Value) -> Value {
    json!({"id":SERVER_ID,"status":"queued","archive_status":"active","messages":messages})
}

#[test]
fn follow_ups_belong_to_the_latest_completed_answer_including_cached_reads() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let mut thread = server_thread(json!([
        {"role":"assistant","suggestions":["Old suggestion"]},
        {"role":"user","content":"What next?"},
        {"role":"assistant","content":"Done","suggestions":[
            "", 42, "  Explain the tradeoff  ", "é".repeat(120), "x".repeat(121), "Add a regression test", "Fourth"
        ], "suggestion_icons": {"Explain the tradeoff":"explain", "Add a regression test":"unknown", "Fourth":"test"}}
    ]));
    thread["status"] = json!("idle");
    h.responses.push_back((200, thread.clone()));
    let result = call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
    let expected = json!([
        "Explain the tradeoff",
        "é".repeat(120),
        "Add a regression test"
    ]);
    assert_eq!(result["data"]["suggestions"], expected, "{result}");
    assert_eq!(
        result["data"]["suggestion_icons"],
        json!({"Explain the tradeoff":"explain"})
    );
    let cached = call(&mut c, &mut h, "cached_thread", json!({"id":SERVER_ID}));
    assert_eq!(cached["data"]["suggestions"], expected, "{cached}");
    assert_eq!(
        cached["data"]["suggestion_icons"],
        json!({"Explain the tradeoff":"explain"})
    );

    for status in [
        "queued",
        "running",
        "failed",
        "interrupted",
        "outcome_unknown",
    ] {
        let mut working = thread.clone();
        working["status"] = json!(status);
        h.responses.push_back((200, working));
        let result = call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
        assert_eq!(
            result["data"]["suggestions"],
            json!([]),
            "{status}: {result}"
        );
        assert_eq!(result["data"]["suggestion_icons"], json!({}));
    }
    let mut archived = thread.clone();
    archived["archive_status"] = json!("archived");
    h.responses.push_back((200, archived));
    let result = call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
    assert_eq!(result["data"]["suggestions"], json!([]));

    // A newer answer without suggestions must not revive an older turn's.
    thread["messages"]
        .as_array_mut()
        .unwrap()
        .push(json!({"role":"assistant","content":"No follow-up"}));
    h.responses.push_back((200, thread.clone()));
    let result = call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
    assert_eq!(result["data"]["suggestions"], json!([]));

    thread["messages"].as_array_mut().unwrap().pop();
    h.responses.push_back((200, thread));
    call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
    h.offline = true;
    let queued = call(
        &mut c,
        &mut h,
        "send_message",
        json!({"id":SERVER_ID,"content":"My next question"}),
    );
    assert_eq!(queued["data"]["suggestions"], json!([]), "{queued}");
    assert_eq!(queued["data"]["suggestion_icons"], json!({}));
    let cached = call(&mut c, &mut h, "cached_thread", json!({"id":SERVER_ID}));
    assert_eq!(cached["data"]["suggestions"], json!([]), "{cached}");
}

#[test]
fn replies_to_a_thread_started_offline_follow_it_to_the_server_id() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    h.offline = true;
    let started = call(
        &mut c,
        &mut h,
        "start_thread",
        json!({"content":"Idea one"}),
    );
    let local = started["data"]["id"].as_str().unwrap().to_string();
    call(
        &mut c,
        &mut h,
        "send_message",
        json!({"id":local,"content":"More detail"}),
    );

    // Online but not flushed: the server doesn't have the thread yet, so a
    // reply queues behind it instead of posting to the local id.
    h.offline = false;
    let behind = call(
        &mut c,
        &mut h,
        "send_message",
        json!({"id":local,"content":"And this"}),
    );
    assert_eq!(behind["data"]["freshness"]["state"], "queued", "{behind}");
    let contents: Vec<_> = behind["data"]["messages"]
        .as_array()
        .unwrap()
        .iter()
        .map(|m| m["content"].clone())
        .collect();
    assert_eq!(
        contents,
        [json!("Idea one"), json!("More detail"), json!("And this")]
    );

    h.responses.extend([
        (200, json!({"models":[{"provider":"chatgpt","id":"gpt-a"}],"errors":[]})),
        (200, server_thread(json!([{"role":"user","content":"Idea one"}]))),
        (200, server_thread(json!([{"role":"user","content":"Idea one"},{"role":"user","content":"More detail"}]))),
        (200, server_thread(json!([{"role":"user","content":"Idea one"},{"role":"user","content":"More detail"},{"role":"user","content":"And this"}]))),
    ]);
    let flushed = call(&mut c, &mut h, "flush_outbox", json!({}));
    assert_eq!(flushed["data"]["sent"], 3, "{flushed}");
    let posts: Vec<_> = h
        .actions
        .iter()
        .filter(|a| a["method"] == "POST" && a["type"] == "http")
        .map(|a| a["url"].as_str().unwrap().to_string())
        .collect();
    let tail = &posts[posts.len() - 3..];
    assert!(tail[0].ends_with("/threads"), "{tail:?}");
    assert!(
        tail[1].ends_with(&format!("/threads/{SERVER_ID}/messages")),
        "{tail:?}"
    );
    assert!(
        tail[2].ends_with(&format!("/threads/{SERVER_ID}/messages")),
        "{tail:?}"
    );
    assert_eq!(sent_body(&h)["content"], "And this");

    // A view still open on the local id reads the server's thread.
    let reopened = call(&mut c, &mut h, "cached_thread", json!({"id":local}));
    assert_eq!(reopened["data"]["id"], SERVER_ID);
    assert_eq!(reopened["data"]["messages"].as_array().unwrap().len(), 3);
    assert_eq!(reopened["data"]["freshness"]["state"], "cached");
    h.responses.push_back((200, server_thread(json!([]))));
    call(&mut c, &mut h, "thread", json!({"id":local}));
    assert!(
        h.actions.last().unwrap()["url"]
            .as_str()
            .unwrap()
            .ends_with(SERVER_ID)
    );
}
#[test]
fn a_write_whose_response_was_lost_replays_under_the_key_it_was_sent_with() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    h.responses.extend([
        (
            200,
            json!({"models":[{"provider":"chatgpt","id":"gpt-a"}],"errors":[]}),
        ),
        (0, Value::Null),
    ]);
    let queued = call(
        &mut c,
        &mut h,
        "start_thread",
        json!({"content":"Idea one"}),
    );
    assert_eq!(queued["data"]["freshness"]["state"], "queued", "{queued}");
    let first = sent_body(&h)["request_id"].clone();
    assert_eq!(queued["data"]["id"], first);

    h.responses.extend([
        (
            200,
            json!({"models":[{"provider":"chatgpt","id":"gpt-a"}],"errors":[]}),
        ),
        (
            200,
            server_thread(json!([{"role":"user","content":"Idea one"}])),
        ),
    ]);
    assert_eq!(
        call(&mut c, &mut h, "flush_outbox", json!({}))["data"]["sent"],
        1
    );
    assert_eq!(sent_body(&h)["request_id"], first);

    // Writing the same text again afterwards is a new message, not a replay.
    h.responses.push_back((200, server_thread(json!([]))));
    call(
        &mut c,
        &mut h,
        "send_message",
        json!({"id":SERVER_ID,"content":"Idea one"}),
    );
    assert_ne!(sent_body(&h)["request_id"], first);
}
#[test]
fn flushing_stops_at_errors_that_may_clear_and_fails_only_refused_writes() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    h.offline = true;
    for content in ["First", "Second"] {
        call(
            &mut c,
            &mut h,
            "send_message",
            json!({"id":SERVER_ID,"content":content}),
        );
    }
    h.offline = false;
    // A server error, then a busy thread: nothing is sent, nothing is lost,
    // and the second write isn't tried ahead of the first.
    for status in [503, 409] {
        h.responses.push_back((status, Value::Null));
        assert_eq!(
            call(&mut c, &mut h, "flush_outbox", json!({}))["data"]["sent"],
            0
        );
        assert!(h.responses.is_empty());
    }
    h.responses.extend([
        (200, server_thread(json!([]))),
        (200, server_thread(json!([]))),
    ]);
    assert_eq!(
        call(&mut c, &mut h, "flush_outbox", json!({}))["data"]["sent"],
        2
    );
    assert_eq!(sent_body(&h)["content"], "Second");

    // A write the server refuses is kept and shown as failed, not retried.
    h.offline = true;
    call(
        &mut c,
        &mut h,
        "send_message",
        json!({"id":SERVER_ID,"content":"Third"}),
    );
    h.offline = false;
    h.responses.push_back((400, Value::Null));
    assert_eq!(
        call(&mut c, &mut h, "flush_outbox", json!({}))["data"]["sent"],
        0
    );
    let view = call(&mut c, &mut h, "cached_thread", json!({"id":SERVER_ID}));
    let last = view["data"]["messages"]
        .as_array()
        .unwrap()
        .last()
        .unwrap()
        .clone();
    assert_eq!(
        (last["content"].clone(), last["failed"].clone()),
        (json!("Third"), json!(true))
    );
    assert_eq!(
        call(&mut c, &mut h, "flush_outbox", json!({}))["data"]["sent"],
        0
    );
}
#[test]
fn the_store_never_masks_what_the_server_said() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let profile = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let page = json!({"threads":[{"id":SERVER_ID,"title":"Release plan","status":"idle","archive_status":"active"}],"next_cursor":null});
    h.responses.push_back((200, page.clone()));
    call(&mut c, &mut h, "threads", json!({}));

    // A host failure that isn't connectivity is an error, not a cached inbox.
    h.responses.push_back((1, Value::Null));
    let failed = call(&mut c, &mut h, "threads", json!({}));
    assert!(failed["error"].is_string(), "{failed}");
    h.responses.extend([
        (
            200,
            json!({"models":[{"provider":"chatgpt","id":"gpt-a"}],"errors":[]}),
        ),
        (1, Value::Null),
    ]);
    assert!(call(&mut c, &mut h, "start_thread", json!({"content":"Idea"}))["error"].is_string());

    // Older messages come from the server, not the cached latest page.
    h.responses.push_back((
        200,
        server_thread(json!([{"role":"user","content":"Latest"}])),
    ));
    call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
    h.responses.push_back((
        200,
        server_thread(json!([{"role":"user","content":"Older"}])),
    ));
    let older = call(&mut c, &mut h, "thread", json!({"id":SERVER_ID,"before":5}));
    assert_eq!(older["data"]["messages"][0]["content"], "Older");
    let cached = call(&mut c, &mut h, "cached_thread", json!({"id":SERVER_ID}));
    assert_eq!(cached["data"]["messages"][0]["content"], "Latest");

    // A database from a newer build can't be used, but live answers still arrive.
    let path = h
        .directory
        .clone()
        .unwrap()
        .join(format!("{profile}.sqlite3"));
    c = MobileClient::new();
    rusqlite::Connection::open(&path)
        .unwrap()
        .pragma_update(None, "user_version", store::MIGRATIONS.len() as i64 + 1)
        .unwrap();
    h.responses.push_back((200, page));
    let live = call(&mut c, &mut h, "threads", json!({}));
    assert_eq!(
        live["data"]["threads"][0]["title"], "Release plan",
        "{live}"
    );
    assert_eq!(live["data"]["freshness"]["state"], "live");
    // Sign-out still removes it.
    assert!(
        call(&mut c, &mut h, "sign_out", json!({}))
            .get("error")
            .is_none()
    );
    assert!(!path.exists());
}
#[test]
fn an_inbox_the_server_refuses_keeps_what_was_stored() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    h.responses.push_back((
        200,
        json!({"threads":[{"id":SERVER_ID,"title":"Release plan","status":"idle","archive_status":"active"}],"next_cursor":null}),
    ));
    call(&mut c, &mut h, "threads", json!({}));
    h.responses.push_back((403, Value::Null));
    let refused = call(&mut c, &mut h, "threads", json!({}));
    assert_eq!(refused["data"]["available"], false, "{refused}");
    assert_eq!(refused["data"]["reason"], "sign_in_required");
    let cached = call(&mut c, &mut h, "cached_threads", json!({}));
    assert_eq!(cached["data"]["threads"][0]["title"], "Release plan");
    call(&mut c, &mut h, "navigate", json!({"url":"/threads"}));
    let args = json!({"if_generation":refused["view"]["generation"]});
    let before = h.actions.len();
    assert_eq!(
        call(&mut c, &mut h, "prefetch", args.clone())["data"]["prefetched"],
        0
    );
    assert_eq!(
        h.actions.len(),
        before,
        "disabled Threads prefetched cached rows"
    );
    h.responses.push_back((200, json!({"threads":[{"id":SERVER_ID,"title":"Release plan","status":"idle","archive_status":"active"}],"next_cursor":null})));
    call(&mut c, &mut h, "threads", json!({}));
    h.responses.push_back((200, server_thread(json!([]))));
    assert_eq!(
        call(&mut c, &mut h, "prefetch", args)["data"]["prefetched"],
        1
    );
}

#[test]
fn lounge_operations_use_the_luft_api_and_keep_direct_conversations_private() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let profile = login(&mut c, &mut h, "https://luft.work", 1, i64::MAX);
    h.responses
        .push_back((200, json!({"organizations":[{"name":"team"}]})));
    call(&mut c, &mut h, "organizations", json!({}));
    call(
        &mut c,
        &mut h,
        "select_organization",
        json!({"id":profile,"name":"team"}),
    );

    let lounge =
        json!({"id":SERVER_ID,"kind":"lounge","name":"releases","members":[],"messages":[]});
    let direct =
        json!({"id":SERVER_ID,"kind":"direct","members":[{"id":2,"handle":"ana"}],"messages":[]});
    for (operation, args, response, method, suffix) in [
        (
            "lounges",
            json!({}),
            json!({"lounges":[lounge.clone()],"directs":[direct.clone()]}),
            "GET",
            String::new(),
        ),
        (
            "create_lounge",
            json!({"name":"releases","user_ids":[2]}),
            lounge.clone(),
            "POST",
            String::new(),
        ),
        (
            "lounge",
            json!({"id":SERVER_ID,"before":7}),
            lounge.clone(),
            "GET",
            format!("/{SERVER_ID}?before=7"),
        ),
        (
            "send_lounge_message",
            json!({"id":SERVER_ID,"content":"Hello"}),
            lounge.clone(),
            "POST",
            format!("/{SERVER_ID}/messages"),
        ),
        (
            "read_lounge",
            json!({"id":SERVER_ID,"position":7}),
            json!({"ok":true}),
            "POST",
            format!("/{SERVER_ID}/read"),
        ),
        (
            "invite_lounge",
            json!({"id":SERVER_ID,"user_ids":[2]}),
            lounge.clone(),
            "POST",
            format!("/{SERVER_ID}/members"),
        ),
        (
            "lounge_people",
            json!({}),
            json!({"people":[{"id":2,"handle":"ana"}]}),
            "GET",
            "/people".into(),
        ),
        (
            "start_direct",
            json!({"user_ids":[2]}),
            direct.clone(),
            "POST",
            "/directs".into(),
        ),
        // Reading, sending and marking read use the same operations for a DM,
        // without changing its server kind or exposing it as a public lounge.
        (
            "lounge",
            json!({"id":SERVER_ID}),
            direct.clone(),
            "GET",
            format!("/{SERVER_ID}"),
        ),
        (
            "send_lounge_message",
            json!({"id":SERVER_ID,"content":"Private"}),
            direct.clone(),
            "POST",
            format!("/{SERVER_ID}/messages"),
        ),
        (
            "read_lounge",
            json!({"id":SERVER_ID,"position":8}),
            json!({"ok":true}),
            "POST",
            format!("/{SERVER_ID}/read"),
        ),
    ] {
        let expected_kind = response.get("kind").cloned();
        h.responses.push_back((200, response));
        let result = call(&mut c, &mut h, operation, args);
        assert!(result.get("error").is_none(), "{operation}: {result}");
        if let Some(kind) = expected_kind {
            assert_eq!(result["data"]["kind"], kind, "{operation}");
        }
        let request = h
            .actions
            .iter()
            .rev()
            .find(|action| action["type"] == "http")
            .unwrap();
        assert_eq!(request["method"], method, "{operation}");
        assert_eq!(
            request["url"],
            format!("https://luft.work/api/accounts/team/lounges{suffix}"),
            "{operation}"
        );
        match operation {
            "lounges" => {
                assert_eq!(result["data"]["lounges"][0]["kind"], "lounge");
                assert_eq!(result["data"]["lounges"][0]["title"], "#releases");
                assert_eq!(result["data"]["directs"][0]["kind"], "direct");
                assert_eq!(result["data"]["directs"][0]["title"], "ana");
            }
            "create_lounge" => assert_eq!(sent_body(&h)["name"], "releases"),
            "start_direct" => {
                assert_eq!(sent_body(&h)["user_ids"], json!([2]));
                assert!(sent_body(&h).get("kind").is_none());
                assert_eq!(result["data"]["kind"], "direct");
            }
            _ => {}
        }
    }
    assert!(h.responses.is_empty());
}

#[test]
fn each_conversation_tab_keeps_its_own_stack_and_back_stays_in_it() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let lounge = "aaaaaaaa-1234-5678-9abc-123456789abc";
    let thread = "bbbbbbbb-1234-5678-9abc-123456789abc";
    call(
        &mut c,
        &mut h,
        "navigate",
        json!({"url":format!("/threads/{thread}")}),
    );
    let nav = call(
        &mut c,
        &mut h,
        "navigate",
        json!({"url":format!("/lounges/{lounge}")}),
    )["view"]["navigation"]
        .clone();
    assert_eq!(
        (nav["tab"].as_str(), nav["lounge_id"].as_str()),
        (Some("lounges"), Some(lounge))
    );
    assert_eq!(nav["thread_id"], thread);

    let dms =
        call(&mut c, &mut h, "select_tab", json!({"tab":"dms"}))["view"]["navigation"].clone();
    assert_eq!(dms["path"], "/dms");
    let back = call(&mut c, &mut h, "select_tab", json!({"tab":"lounges"}));
    assert_eq!(
        back["view"]["navigation"]["path"],
        format!("/lounges/{lounge}")
    );

    // Back leaves the lounge for the lounges list; the thread stays open in its tab.
    let nav = call(&mut c, &mut h, "navigation_back", json!({}))["view"]["navigation"].clone();
    assert_eq!(
        (nav["path"].as_str(), nav["lounge_id"].is_null()),
        (Some("/lounges"), true)
    );
    let threads = call(&mut c, &mut h, "select_tab", json!({"tab":"threads"}));
    assert_eq!(
        threads["view"]["navigation"]["path"],
        format!("/threads/{thread}")
    );
    assert!(call(&mut c, &mut h, "select_tab", json!({"tab":"channels"}))["error"].is_string());
    assert!(call(&mut c, &mut h, "select_tab", json!({"tab":"ops"}))["error"].is_string());
}

#[test]
fn presence_joins_the_selected_organization_and_marks_lounges_people_online() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let id = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    // A personal account has no presence and opens nothing.
    let personal = call(&mut c, &mut h, "presence", json!({}));
    assert_eq!(personal["data"]["reason"], "personal");
    assert!(h.actions.iter().all(|a| a["type"] != "socket_open"));

    h.responses
        .push_back((200, json!({"organizations":[{"name":"team"}]})));
    call(&mut c, &mut h, "organizations", json!({}));
    call(
        &mut c,
        &mut h,
        "select_organization",
        json!({"id":id,"name":"team"}),
    );
    call(&mut c, &mut h, "presence", json!({}));
    let open = h
        .actions
        .iter()
        .find(|a| a["type"] == "socket_open")
        .unwrap()
        .clone();
    assert_eq!(
        open["url"],
        "wss://one.test/threads/socket/websocket?vsn=2.0.0"
    );
    assert!(
        open["protocols"][1]
            .as_str()
            .unwrap()
            .starts_with("base64url.bearer.phx.")
    );
    // Credentials go to the host action only, never into a response.
    h.frames = vec![
        r#"["1","1","presence:team","phx_reply",{"status":"ok","response":{}}]"#.into(),
        r#"["1",null,"presence:team","presence_state",{"2":{"metas":[{"handle":"ben","phx_ref":"x"}]}}]"#.into(),
    ];
    let joined = call(&mut c, &mut h, "presence", json!({}));
    assert_eq!(joined["data"]["online"], json!([{"id":2,"handle":"ben"}]));
    assert!(!joined.to_string().contains("base64url.bearer"));

    h.responses.push_back((200, json!({"people":[{"id":2,"handle":"ben","online":false},{"id":3,"handle":"cai","online":true}]})));
    let people = call(&mut c, &mut h, "lounge_people", json!({}));
    assert_eq!(people["data"]["people"][0]["online"], true);
    assert_eq!(people["data"]["people"][1]["online"], false);

    let before = h.actions.len();
    call(&mut c, &mut h, "sign_out", json!({}));
    assert!(
        h.actions[before..]
            .iter()
            .any(|a| a["type"] == "socket_close")
    );
}

#[test]
fn cards_get_the_height_of_their_size_class_and_unshowable_ones_fall_back_to_text() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let card = |size: Value, source: &str| json!({"role":"assistant","content":"Fallback","ui":{"size":size,"source":source}});
    h.responses.push_back((
        200,
        server_thread(json!([
            card(json!("compact"), "mount()"),
            card(json!("tall"), "mount()"),
            card(json!("huge"), "mount()"),
            card(json!(null), "mount()"),
            card(json!("medium"), ""),
            card(json!("medium"), &"x".repeat(256 * 1024 + 1)),
        ])),
    ));
    let shown = |thread: &Value| -> Vec<Value> {
        thread["data"]["messages"]
            .as_array()
            .unwrap()
            .iter()
            .map(|m| m.get("ui").map_or(Value::Null, |ui| ui["height"].clone()))
            .collect()
    };
    let expected = vec![
        json!(120),
        json!(400),
        Value::Null,
        Value::Null,
        Value::Null,
        Value::Null,
    ];
    let thread = call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
    assert_eq!(shown(&thread), expected, "{thread}");
    assert!(
        thread["data"]["messages"]
            .as_array()
            .unwrap()
            .iter()
            .all(|m| m["content"] == "Fallback")
    );
    // Offline, the stored conversation keeps the same frames.
    let cached = call(&mut c, &mut h, "cached_thread", json!({"id":SERVER_ID}));
    assert_eq!(shown(&cached), expected, "{cached}");
}

#[test]
fn checkout_activity_distinguishes_refusals_from_an_unavailable_permission_check() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let messages = [
        ("running", "", json!({"state": "running"})),
        (
            "complete",
            "Checked out tuist/tuist (main) at /workspace/repository on threads/example.",
            json!({"state": "succeeded", "repository": "tuist/tuist", "branch": "main"}),
        ),
        (
            "complete",
            "Tool failed: The thread's owner has no linked GitHub identity.",
            json!({"state": "missing_identity"}),
        ),
        (
            "complete",
            "Tool failed: GitHub reports that the thread's owner's linked GitHub account cannot read this repository.",
            json!({"state": "access_denied"}),
        ),
        (
            "complete",
            "Tool failed: The thread owner's GitHub repository permission could not be verified.",
            json!({"state": "access_unavailable"}),
        ),
        (
            "complete",
            "Tool failed: The owner hasn't linked GitHub or doesn't have access.",
            json!({"state": "blocked"}),
        ),
        (
            "complete",
            "Cancelled: the run ended before this call finished.",
            json!({"state": "unknown"}),
        ),
    ];
    h.responses.push_back((200, server_thread(json!(messages.iter().map(|(status, content, _)| {
        json!({"role": "tool", "toolName": "request_repository", "toolStatus": status, "content": content})
    }).collect::<Vec<_>>()))));
    let thread = call(&mut c, &mut h, "thread", json!({"id": SERVER_ID}));
    for (index, (_, content, expected)) in messages.iter().enumerate() {
        let result = &thread["data"]["messages"][index]["toolResult"];
        assert_eq!(&result["checkout"], expected);
        assert_eq!(result["raw"], *content);
    }
}

#[test]
fn tool_results_unwrap_text_without_replacing_raw_evidence() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let payload = json!({"test_cases":[
        {"name":"shard_with_remote_test_products()", "module_name":"TuistServerAcceptanceTests",
         "suite_name":"ShardAcceptanceTests", "is_flaky":true, "state":"muted", "id":"keep-in-raw"},
        {"name":"test_run_tests_with_specified_arch()", "is_flaky":false}
    ]});
    let raw = json!({"content":[{"type":"text","text":payload.to_string()}]}).to_string();
    let mixed = json!({"content":[{"type":"text","text":"keep me"},
        {"type":"image","data":"image-evidence","mimeType":"image/png"}]})
    .to_string();
    let long = "🛠".repeat(1201);
    let messages = json!([
        {"role":"tool","content":raw},
        {"role":"tool","content":"{truncated"},
        {"role":"tool","content":mixed},
        {"role":"tool","content":long},
        {"role":"assistant","content":raw},
        {"role":"tool","content":json!({"content":[{"type":"text","text":"First"},{"type":"text","text":"Second"}]}).to_string()}
    ]);
    h.responses.push_back((200, server_thread(messages)));
    let thread = call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
    let shown = &thread["data"]["messages"];
    assert_eq!(shown[0]["content"], raw);
    assert_eq!(
        serde_json::from_str::<Value>(shown[0]["toolResult"]["text"].as_str().unwrap()).unwrap(),
        payload
    );
    assert_eq!(
        serde_json::from_str::<Value>(shown[0]["toolResult"]["raw"].as_str().unwrap()).unwrap(),
        serde_json::from_str::<Value>(&raw).unwrap()
    );
    assert_eq!(
        shown[0]["toolResult"]["testCases"][0],
        json!({
            "name":"shard_with_remote_test_products()", "module":"TuistServerAcceptanceTests",
            "suite":"ShardAcceptanceTests", "flaky":true, "state":"muted"
        })
    );
    assert_eq!(shown[0]["toolResult"]["testCases"][1]["flaky"], false);
    assert_eq!(shown[1]["toolResult"]["text"], "{truncated");
    assert_eq!(shown[1]["toolResult"]["raw"], "{truncated");
    assert!(
        shown[2]["toolResult"]["text"]
            .as_str()
            .unwrap()
            .contains("image-evidence")
    );
    assert_eq!(shown[3]["toolResult"]["preview"], "🛠".repeat(1200));
    assert_eq!(shown[3]["toolResult"]["text"], long);
    assert_eq!(shown[4].get("toolResult"), None);
    assert_eq!(shown[5]["toolResult"]["text"], "First\n\nSecond");
}

#[test]
fn a_bash_calls_struo_build_shows_its_share_of_planned_targets_while_it_runs() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let build = |state: &str, planned: u64, done: u64| {
        json!({"command":"build","state":state,"target":"//app","planned":planned,"done":done,
               "cached":1,"failed":0,"running":[],"tests":{"passed":0,"failed":0,"skipped":0}})
    };
    let messages = json!([
        {"role":"user","content":"Build it"},
        {"role":"tool","content":"Building //app with Struo · 3 of 4 targets (1 cached)","toolName":"Bash",
         "toolStatus":"running","build":build("running", 4, 3)},
        {"role":"tool","content":"Building","toolName":"Bash","toolStatus":"running","build":build("running", 0, 2)},
        {"role":"tool","content":"done","toolName":"Bash","toolStatus":"complete","build":build("succeeded", 4, 4)},
        {"role":"tool","content":"Building","toolName":"Bash","toolStatus":"running",
         "build":{"command":"deploy","state":"running"}},
        {"role":"tool","content":"Testing","toolName":"Bash","toolStatus":"running",
         "build":{"command":"test","state":"running","planned":2,"done":3,"cached":0,"failed":0,
                  "tests":{"passed":5,"failed":1,"skipped":0}}},
    ]);
    h.responses
        .push_back((200, server_thread(messages.clone())));
    let thread = call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
    let shown = &thread["data"]["messages"];
    assert_eq!(shown[1]["build"]["fraction"], json!(0.75), "{thread}");
    assert_eq!(shown[1]["build"]["active"], true);
    // No plan yet: the share is unknown, not zero.
    assert_eq!(shown[2]["build"]["fraction"], Value::Null);
    // A finished call's build stays as evidence but no longer animates.
    assert_eq!(shown[3]["build"]["active"], false);
    assert_eq!(shown[3]["build"]["fraction"], json!(1.0));
    // A build this core can't show falls back to the message's content.
    assert_eq!(shown[4].get("build"), None);
    // Edges draw what the core decided: no tests until a case ran, counts
    // within the plan, and a failing case marks the build failing.
    assert_eq!(shown[1]["build"]["tests"], Value::Null);
    assert_eq!(shown[1]["build"]["failing"], false);
    assert_eq!(shown[5]["build"]["done"], 2);
    assert_eq!(shown[5]["build"]["fraction"], json!(1.0));
    assert_eq!(shown[5]["build"]["failing"], true);
    assert_eq!(
        shown[5]["build"]["tests"],
        json!({"passed":5,"failed":1,"skipped":0})
    );

    let mut ended = server_thread(messages);
    ended["status"] = json!("interrupted");
    h.responses.push_back((200, ended));
    let thread = call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
    assert_eq!(thread["data"]["messages"][1]["build"]["active"], false);
}

#[test]
fn only_the_answering_runs_plan_is_active_and_says_what_the_thread_does_now() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let plan =
        |steps: Value| json!({"role":"system","content":"- [ ] Plan","progress":{"steps":steps}});
    let step = |title: &str, status: &str| json!({"title":title,"status":status});
    let messages = json!([
        {"role":"user","content":"First"},
        plan(json!([step("Read", "completed"), step("Answer", "in_progress")])),
        {"role":"assistant","content":"Done"},
        {"role":"user","content":"Second"},
        plan(json!([step("Read", "done")])),
        plan(json!([step("Find the bug", "completed"), step("Fix it", "in_progress"), step("Test it", "pending")])),
        {"role":"tool","content":"Working…","toolName":"Bash","toolStatus":"running"},
    ]);
    h.responses
        .push_back((200, server_thread(messages.clone())));
    let thread = call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
    let data = &thread["data"];
    assert_eq!(
        data["activity"],
        json!({"title":"Fix it","step":2,"total":3}),
        "{thread}"
    );
    let progress: Vec<Value> = data["messages"]
        .as_array()
        .unwrap()
        .iter()
        .map(|m| m.get("progress").cloned().unwrap_or(Value::Null))
        .collect();
    assert_eq!(progress[1]["active"], false);
    assert_eq!(
        (&progress[1]["completed"], &progress[1]["total"]),
        (&json!(1), &json!(2))
    );
    // A plan with a step this core can't show falls back to its content.
    assert_eq!(progress[4], Value::Null);
    assert_eq!(data["messages"][4]["content"], "- [ ] Plan");
    assert_eq!(progress[5]["active"], true);
    let cached = call(&mut c, &mut h, "cached_thread", json!({"id":SERVER_ID}));
    assert_eq!(cached["data"]["activity"], data["activity"], "{cached}");

    // Once the run ends, its plan is no longer active, even with a step left.
    let mut ended = server_thread(messages);
    ended["status"] = json!("idle");
    h.responses.push_back((200, ended));
    let thread = call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
    assert_eq!(thread["data"]["activity"], Value::Null, "{thread}");
    assert_eq!(thread["data"]["messages"][5]["progress"]["active"], false);

    // A new message's run has no plan yet, so the previous one isn't current.
    let asked = json!([{"role":"user","content":"First"}, plan(json!([step("Read", "in_progress")])), {"role":"user","content":"Third"}]);
    h.responses.push_back((200, server_thread(asked)));
    let thread = call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
    assert_eq!(thread["data"]["activity"], Value::Null, "{thread}");
    assert_eq!(thread["data"]["messages"][1]["progress"]["active"], false);
}

#[test]
fn live_activities_register_for_the_active_profile_and_report_retired_ids() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let id = "11111111-1111-4111-8111-111111111111";
    let token = "ab".repeat(32);
    let last = |h: &Fake| {
        h.actions
            .iter()
            .rev()
            .find(|a| a["type"] == "http")
            .unwrap()
            .clone()
    };
    let register = json!({"id":id,"token":token,"environment":"sandbox"});

    h.responses.push_back((204, Value::Null));
    let registered = call(&mut c, &mut h, "live_activity_register", register.clone());
    assert_eq!(registered["data"], json!({"registered":true}));
    let request = last(&h);
    assert_eq!(request["method"], "PUT");
    assert_eq!(
        request["url"],
        format!("https://one.test/api/me/thread-live-activities/{id}")
    );
    assert_eq!(
        serde_json::from_str::<Value>(request["body"].as_str().unwrap()).unwrap(),
        json!({"token":token,"environment":"sandbox"})
    );

    h.responses.push_back((410, json!({"message":"retired"})));
    let retired = call(&mut c, &mut h, "live_activity_register", register.clone());
    assert_eq!(
        retired["data"],
        json!({"registered":false,"reason":"retired"})
    );

    // Servers from before Live Activities answer 404: nothing to show, no error.
    h.responses.push_back((404, Value::Null));
    let old = call(&mut c, &mut h, "live_activity_register", register);
    assert_eq!(
        old["data"],
        json!({"registered":false,"reason":"unavailable"})
    );

    let before = h.actions.len();
    let invalid = call(
        &mut c,
        &mut h,
        "live_activity_register",
        json!({"id":id,"token":"not-hex","environment":"sandbox"}),
    );
    assert!(invalid["error"].is_string());
    assert_eq!(h.actions.len(), before);

    h.responses.push_back((204, Value::Null));
    let gone = call(&mut c, &mut h, "live_activity_unregister", json!({"id":id}));
    assert_eq!(gone["data"], json!({"unregistered":true}));
    assert_eq!(last(&h)["method"], "DELETE");

    // The push-to-start token goes with the active profile's ID, which the
    // server echoes in the attributes of the activities it starts.
    let profile = c.vault.active_profile_id.clone().unwrap();
    h.responses.push_back((204, Value::Null));
    let starter = call(
        &mut c,
        &mut h,
        "live_activity_starter_register",
        json!({"token":token,"environment":"production"}),
    );
    assert_eq!(starter["data"], json!({"registered":true}));
    let request = last(&h);
    assert_eq!(request["method"], "PUT");
    assert_eq!(
        request["url"],
        "https://one.test/api/me/thread-live-activity-starter"
    );
    assert_eq!(
        serde_json::from_str::<Value>(request["body"].as_str().unwrap()).unwrap(),
        json!({"token":token,"environment":"production","profile_id":profile})
    );

    h.responses.push_back((404, Value::Null));
    let old = call(
        &mut c,
        &mut h,
        "live_activity_starter_register",
        json!({"token":token,"environment":"production"}),
    );
    assert_eq!(
        old["data"],
        json!({"registered":false,"reason":"unavailable"})
    );

    h.responses.push_back((204, Value::Null));
    let forgotten = call(
        &mut c,
        &mut h,
        "live_activity_starter_unregister",
        json!({}),
    );
    assert_eq!(forgotten["data"], json!({"unregistered":true}));
    assert_eq!(last(&h)["method"], "DELETE");

    // Moving to a profile on another server forgets the token on the old one.
    login(&mut c, &mut h, "https://two.test", 2, i64::MAX);
    h.responses.push_back((204, Value::Null));
    let moved = call(
        &mut c,
        &mut h,
        "live_activity_starter_unregister",
        json!({"profile_id":profile}),
    );
    assert_eq!(moved["data"], json!({"unregistered":true}));
    assert_eq!(
        last(&h)["url"],
        "https://one.test/api/me/thread-live-activity-starter"
    );

    let before = h.actions.len();
    let unknown = call(
        &mut c,
        &mut h,
        "live_activity_starter_unregister",
        json!({"profile_id":"gone"}),
    );
    assert!(unknown["error"].is_string());
    assert_eq!(h.actions.len(), before);
}

#[test]
fn push_registration_keeps_one_installation_per_profile_and_rotates_when_retired() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let [first, second, third] = [
        "11111111-1111-4111-8111-111111111111",
        "22222222-2222-4222-8222-222222222222",
        "33333333-3333-4333-8333-333333333333",
    ];
    let device = |id: &str| json!({"installation_id":id,"platform":"ios","token":"ab".repeat(32),"environment":"production","name":"iPhone 17 Pro"});
    let last_url = |h: &Fake| {
        let request = h
            .actions
            .iter()
            .rev()
            .find(|a| a["type"] == "http")
            .unwrap();
        (request["method"].clone(), request["url"].clone())
    };

    // Off until the person turns them on: nothing reaches the server.
    let before = h.actions.len();
    let off = call(&mut c, &mut h, "push_register", device(first));
    assert_eq!(off["data"], json!({"registered":false,"reason":"disabled"}));
    assert_eq!(h.actions.len(), before);
    let on = call(&mut c, &mut h, "push_enable", json!({"enabled":true}));
    assert_eq!(on["view"]["profiles"][0]["push_enabled"], true);

    h.responses
        .push_back((200, json!({"registration_id":"r1"})));
    let registered = call(&mut c, &mut h, "push_register", device(first));
    assert_eq!(
        registered["data"],
        json!({"registered":true,"registration_id":"r1"})
    );
    assert_eq!(
        last_url(&h),
        (
            json!("PUT"),
            json!(format!("https://one.test/api/me/push-devices/{first}"))
        )
    );
    let body = &h
        .actions
        .iter()
        .rev()
        .find(|a| a["type"] == "http")
        .unwrap()["body"];
    assert_eq!(
        serde_json::from_str::<Value>(body.as_str().unwrap()).unwrap(),
        json!({"platform":"ios","token":"ab".repeat(32),"environment":"production","name":"iPhone 17 Pro"})
    );

    // The profile keeps its installation, whatever ID the edge proposes.
    h.responses
        .push_back((200, json!({"registration_id":"r1"})));
    call(&mut c, &mut h, "push_register", device(second));
    assert!(last_url(&h).1.as_str().unwrap().ends_with(first));

    // A retired installation moves to the edge's fresh ID.
    h.responses.extend([
        (410, json!({"reason":"retired"})),
        (200, json!({"registration_id":"r2"})),
    ]);
    let rotated = call(&mut c, &mut h, "push_register", device(second));
    assert_eq!(rotated["data"]["registration_id"], "r2");
    assert!(last_url(&h).1.as_str().unwrap().ends_with(second));
    // Saved without a new generation, so screens keep their state.
    assert_eq!(
        rotated["view"]["generation"],
        registered["view"]["generation"]
    );

    // Turning them off must reach the server; until it does they stay on.
    h.responses.push_back((500, Value::Null));
    let failed = call(&mut c, &mut h, "push_enable", json!({"enabled":false}));
    assert!(failed["error"].is_string());
    assert_eq!(failed["view"]["profiles"][0]["push_enabled"], true);
    h.responses.push_back((204, Value::Null));
    let off = call(&mut c, &mut h, "push_enable", json!({"enabled":false}));
    assert_eq!(off["view"]["profiles"][0]["push_enabled"], false);
    assert_eq!(
        last_url(&h),
        (
            json!("DELETE"),
            json!(format!("https://one.test/api/me/push-devices/{second}"))
        )
    );

    // Back on, the device registers as a new installation.
    call(&mut c, &mut h, "push_enable", json!({"enabled":true}));
    h.responses
        .push_back((200, json!({"registration_id":"r3"})));
    call(&mut c, &mut h, "push_register", device(first));
    assert!(last_url(&h).1.as_str().unwrap().ends_with(first));

    // Removed from the device list: the switch turns off, and nothing is sent
    // until the person turns it back on.
    h.responses.push_back((410, json!({"reason":"removed"})));
    let removed = call(&mut c, &mut h, "push_register", device(third));
    assert_eq!(
        removed["data"],
        json!({"registered":false,"reason":"removed"})
    );
    assert_eq!(removed["view"]["profiles"][0]["push_enabled"], false);
    let before = h.actions.len();
    let again = call(&mut c, &mut h, "push_register", device(third));
    assert_eq!(again["data"]["reason"], "disabled");
    assert_eq!(h.actions.len(), before);

    assert!(call(&mut c, &mut h, "push_register", device("not-a-uuid"))["error"].is_string());
}

#[test]
fn sign_out_unregisters_the_profiles_push_installation() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let id = "11111111-1111-4111-8111-111111111111";
    call(&mut c, &mut h, "push_enable", json!({"enabled":true}));
    h.responses
        .push_back((200, json!({"registration_id":"r1"})));
    call(
        &mut c,
        &mut h,
        "push_register",
        json!({"installation_id":id,"platform":"macos","token":"ab".repeat(32),"environment":"sandbox"}),
    );
    // Unreachable: sign-out still goes ahead.
    h.responses.push_back((0, Value::Null));
    let signed_out = call(&mut c, &mut h, "sign_out", json!({}));
    assert!(signed_out.get("error").is_none(), "{signed_out}");
    // The edge invalidates its device token, since the server still sends to it.
    assert_eq!(signed_out["data"]["push_unregister_failed"], true);
    let request = h
        .actions
        .iter()
        .rev()
        .find(|a| a["type"] == "http")
        .unwrap();
    assert_eq!(request["method"], "DELETE");
    assert_eq!(
        request["url"],
        format!("https://one.test/api/me/push-devices/{id}")
    );
}

#[test]
fn notifications_open_their_thread_in_the_account_they_belong_to() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let thread = "12345678-1234-5678-9abc-123456789abc";
    let url = |server: &str| format!("{server}/luft/threads/{thread}");

    // Signed out, the link waits for sign-in like any other.
    call(
        &mut c,
        &mut h,
        "open_notification",
        json!({"url":url("https://one.test"),"account":"ana"}),
    );
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    assert_eq!(
        call(&mut c, &mut h, "snapshot", json!({}))["view"]["navigation"]["path"],
        format!("/threads/{thread}")
    );
    call(&mut c, &mut h, "navigation_back", json!({}));

    h.responses
        .push_back((200, json!({"organizations":[{"name":"team"}]})));
    call(&mut c, &mut h, "organizations", json!({}));
    let opened = call(
        &mut c,
        &mut h,
        "open_notification",
        json!({"url":url("https://one.test"),"account":"team"}),
    );
    assert!(opened.get("error").is_none(), "{opened}");
    assert_eq!(
        opened["view"]["navigation"]["path"],
        format!("/threads/{thread}")
    );
    assert_eq!(c.vault.profiles[0].organization.as_deref(), Some("team"));

    // Another server's, or an account no profile has: nothing changes.
    for (server, account) in [
        ("https://two.test", "ana"),
        ("https://one.test", "strangers"),
    ] {
        call(&mut c, &mut h, "navigation_back", json!({}));
        let refused = call(
            &mut c,
            &mut h,
            "open_notification",
            json!({"url":url(server),"account":account}),
        );
        assert!(refused["error"].is_string());
        assert_eq!(refused["view"]["navigation"]["path"], "/threads");
        assert_eq!(c.vault.profiles[0].organization.as_deref(), Some("team"));
    }

    // Back to the personal account.
    let personal = call(
        &mut c,
        &mut h,
        "open_notification",
        json!({"url":url("https://one.test"),"account":"ana"}),
    );
    assert_eq!(
        personal["view"]["navigation"]["path"],
        format!("/threads/{thread}")
    );
    assert_eq!(c.vault.profiles[0].organization, None);
}

#[test]
fn notifications_open_in_the_owners_profile_when_several_share_the_account() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let ana = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let ben = login(&mut c, &mut h, "https://one.test", 2, i64::MAX);
    h.responses.extend([
        (200, json!({"organizations":[{"name":"team"}]})),
        (200, json!({"organizations":[{"name":"team"}]})),
    ]);
    call(&mut c, &mut h, "organizations", json!({}));
    let url = "https://one.test/luft/threads/12345678-1234-5678-9abc-123456789abc";

    // Ben is active and in `team`, but the thread is Ana's.
    let opened = call(
        &mut c,
        &mut h,
        "open_notification",
        json!({"url":url,"account":"team","user":"ana"}),
    );
    assert!(opened.get("error").is_none(), "{opened}");
    assert_eq!(opened["view"]["active_profile_id"], ana);

    // Nobody signed in as the owner: nothing changes.
    let refused = call(
        &mut c,
        &mut h,
        "open_notification",
        json!({"url":url,"account":"team","user":"cleo"}),
    );
    assert!(refused["error"].is_string());
    assert_eq!(refused["view"]["active_profile_id"], ana);
    assert_ne!(ana, ben);
}

#[test]
fn threads_start_on_a_runner_only_online_and_runners_register_with_their_secret() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let runner = "9a1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";

    h.responses.push_back((
        201,
        json!({"id":runner,"name":"macbook","platform":"macos","online":false,"token":"tgr_secret"}),
    ));
    let registered = call(
        &mut c,
        &mut h,
        "register_runner",
        json!({"name":"macbook","platform":"macos"}),
    );
    assert_eq!(registered["data"]["token"], "tgr_secret", "{registered}");
    assert_eq!(registered["data"]["server"], "https://one.test");
    assert_eq!(
        h.actions.last().unwrap()["url"],
        "https://one.test/api/me/thread-runners"
    );
    let refused = call(
        &mut c,
        &mut h,
        "register_runner",
        json!({"name":"x","platform":"beos"}),
    );
    assert!(refused.get("error").is_some());

    h.responses.extend([
        (
            200,
            json!({"models":[{"provider":"chatgpt","id":"gpt-a"}],"errors":[]}),
        ),
        (
            200,
            server_thread(json!([{"role":"user","content":"Look around"}])),
        ),
    ]);
    let started = call(
        &mut c,
        &mut h,
        "start_thread",
        json!({"content":"Look around","runner_id":runner}),
    );
    assert!(started.get("error").is_none(), "{started}");
    let body = sent_body(&h);
    assert_eq!(body["runner_id"], runner);
    let on_runner = body["request_id"].clone();

    // The same text on Tuist's sandbox is another thread, under another key.
    h.responses.extend([
        (
            200,
            json!({"models":[{"provider":"chatgpt","id":"gpt-a"}],"errors":[]}),
        ),
        (
            200,
            server_thread(json!([{"role":"user","content":"Look around"}])),
        ),
    ]);
    call(
        &mut c,
        &mut h,
        "start_thread",
        json!({"content":"Look around"}),
    );
    assert!(sent_body(&h).get("runner_id").is_none());
    assert_ne!(sent_body(&h)["request_id"], on_runner);

    // A runner the server hasn't heard from is refused, with its own message.
    h.responses.extend([
        (
            200,
            json!({"models":[{"provider":"chatgpt","id":"gpt-a"}],"errors":[]}),
        ),
        (
            409,
            json!({"reason":"runner_offline","message":"The runner is offline."}),
        ),
    ]);
    let refused = call(
        &mut c,
        &mut h,
        "start_thread",
        json!({"content":"Look again","runner_id":runner}),
    );
    assert_eq!(
        refused["error"],
        "That runner is offline. Open Luft on that machine and check its runner is connected"
    );

    // Offline, a thread on a runner fails instead of queueing without its runner.
    h.offline = true;
    let offline = call(
        &mut c,
        &mut h,
        "start_thread",
        json!({"content":"Later","runner_id":runner}),
    );
    assert_eq!(
        offline["error"],
        "Connect to the internet to start a thread on a runner"
    );
    let inbox = call(&mut c, &mut h, "cached_threads", json!({}));
    assert!(
        inbox["data"]["threads"]
            .as_array()
            .unwrap()
            .iter()
            .all(|t| t["pending"] != true),
        "{inbox}"
    );
}

#[test]
fn snooze_options_follow_the_local_clock() {
    use crate::threads::snooze_options;
    let until = |options: &Value, id: &str| {
        options["options"]
            .as_array()
            .unwrap()
            .iter()
            .find(|o| o["id"] == id)
            .map(|o| o["until"].clone())
    };
    // Wednesday 2026-11-18 08:30 UTC is 09:30 in Berlin (UTC+1).
    let wednesday = 1794990600;
    let options = snooze_options(wednesday, 3600, true);
    assert_eq!(until(&options, "until_needed"), Some(Value::Null));
    assert_eq!(
        until(&options, "in_2_hours"),
        Some(json!("2026-11-18T10:30:00Z"))
    );
    // 18:00 and 09:00 Berlin time, in UTC.
    assert_eq!(
        until(&options, "this_evening"),
        Some(json!("2026-11-18T17:00:00Z"))
    );
    assert_eq!(
        until(&options, "tomorrow"),
        Some(json!("2026-11-19T08:00:00Z"))
    );
    assert_eq!(
        until(&options, "next_week"),
        Some(json!("2026-11-23T08:00:00Z"))
    );
    // A finished thread has nothing to wait for.
    assert_eq!(
        until(&snooze_options(wednesday, 3600, false), "until_needed"),
        None
    );
    // At 17:30 Berlin, the evening is here already.
    assert_eq!(
        until(
            &snooze_options(wednesday + 8 * 3600, 3600, false),
            "this_evening"
        ),
        None
    );
    // 23:30 UTC on Wednesday is already Thursday in Tokyo (UTC+9).
    let tokyo = snooze_options(wednesday + 15 * 3600, 9 * 3600, false);
    assert_eq!(
        until(&tokyo, "tomorrow"),
        Some(json!("2026-11-20T00:00:00Z"))
    );
    // On a Sunday, next week starts the Monday after tomorrow.
    let sunday = wednesday + 4 * 86_400;
    assert_eq!(
        until(&snooze_options(sunday, 3600, false), "next_week"),
        Some(json!("2026-11-30T08:00:00Z"))
    );
}

#[test]
fn snoozed_threads_leave_their_section_until_the_snooze_ends() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let id = "6f1c2a8e-0b7d-4c3e-9a1f-2d4b8e0c7f53";
    let later = "2099-01-01T09:00:00Z";
    h.responses.extend([
        (
            200,
            json!({"threads":[
                {"id":"a","status":"running","archive_status":"active","snoozed_until_needed":true},
                {"id":"b","status":"idle","archive_status":"active","snoozed_until":later},
                {"id":"c","status":"idle","archive_status":"active","snoozed_until":"2020-01-01T09:00:00Z"},
                {"id":"d","status":"idle","archive_status":"active","snoozed_until_needed":true}
            ],"next_cursor":null}),
        ),
        (
            200,
            json!({"id":id,"status":"running","archive_status":"active","snoozed_until":later,"messages":[]}),
        ),
        (409, json!({})),
    ]);
    let page = call(&mut c, &mut h, "threads", json!({}));
    let shown: Vec<_> = page["data"]["threads"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| (t["section"].as_str().unwrap(), t["snooze"].clone()))
        .collect();
    assert_eq!(
        shown,
        [
            ("snoozed", json!({"until":null,"until_needed":true})),
            ("snoozed", json!({"until":later,"until_needed":false})),
            ("recent", Value::Null),
            ("recent", Value::Null),
        ]
    );

    let snoozed = call(
        &mut c,
        &mut h,
        "snooze_thread",
        json!({"id":id,"snooze":later}),
    );
    assert_eq!(snoozed["data"]["section"], "snoozed", "{snoozed}");
    assert_eq!(snoozed["data"]["working"], true);
    let request = h.actions.last().unwrap();
    assert_eq!(request["method"], "PATCH");
    assert_eq!(
        request["url"],
        format!("https://one.test/api/accounts/ana/threads/{id}")
    );
    assert_eq!(sent_body(&h), json!({"snooze":{"until":later}}));

    let finished = call(
        &mut c,
        &mut h,
        "snooze_thread",
        json!({"id":id,"snooze":"until_needed"}),
    );
    assert!(
        finished["error"]
            .as_str()
            .unwrap()
            .contains("nothing to wait for")
    );
    let count = h.actions.len();
    for snooze in [
        json!("2020-01-01T09:00:00Z"),
        json!("tomorrow"),
        json!(true),
    ] {
        assert!(
            call(
                &mut c,
                &mut h,
                "snooze_thread",
                json!({"id":id,"snooze":snooze})
            )["error"]
                .is_string()
        );
    }
    assert_eq!(h.actions.len(), count);

    // The stored conversation keeps the snooze offline.
    h.offline = true;
    let cached = call(&mut c, &mut h, "thread", json!({"id":id}));
    assert_eq!(cached["data"]["section"], "snoozed", "{cached}");
}

#[test]
fn reauthorization_requires_explicit_online_consent_and_never_sends_a_message() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    h.responses.push_back((
        200,
        json!({"id":SERVER_ID,"status":"idle","messages":[],
        "reauthorization_required":true,"can_reauthorize":true}),
    ));
    let thread = call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
    assert_eq!(thread["data"]["can_reauthorize"], true);
    let count = h.actions.len();
    let denied = call(
        &mut c,
        &mut h,
        "reauthorize_thread",
        json!({"id":SERVER_ID}),
    );
    assert!(denied["error"].is_string());
    assert_eq!(h.actions.len(), count);
    h.offline = true;
    assert!(
        call(
            &mut c,
            &mut h,
            "send_message",
            json!({"id":SERVER_ID,"content":"draft"})
        )["error"]
            .is_string()
    );
    let consent = json!({"id":SERVER_ID,"consent":true});
    assert!(call(&mut c, &mut h, "reauthorize_thread", consent.clone())["error"].is_string());
    assert_eq!(
        call(&mut c, &mut h, "cached_thread", json!({"id":SERVER_ID}))["data"]["reauthorization_required"],
        true
    );
    h.offline = false;
    h.responses.push_back((403, json!({})));
    assert!(call(&mut c, &mut h, "reauthorize_thread", consent.clone())["error"].is_string());
    h.responses.push_back((
        200,
        json!({"id":SERVER_ID,"status":"idle","messages":[],
        "reauthorization_required":false,"can_reauthorize":true}),
    ));
    let authorized = call(&mut c, &mut h, "reauthorize_thread", consent);
    assert_eq!(authorized["data"]["reauthorization_required"], false);
    assert_eq!(authorized["data"]["can_reauthorize"], false);
    let request = h.actions.last().unwrap();
    assert_eq!(request["method"], "POST");
    assert_eq!(
        request["url"],
        format!("https://one.test/api/accounts/ana/threads/{SERVER_ID}/reauthorize")
    );
    assert_eq!(sent_body(&h), json!({}));
    assert_eq!(
        call(&mut c, &mut h, "flush_outbox", json!({}))["data"]["sent"],
        0
    );
    h.offline = true;
    assert_eq!(
        call(&mut c, &mut h, "cached_thread", json!({"id":SERVER_ID}))["data"]["reauthorization_required"],
        false
    );
}

#[test]
fn archiving_and_restoring_a_thread_moves_it_in_the_stored_inbox() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    h.responses.extend([
        (
            200,
            json!({"threads":[{"id":SERVER_ID,"status":"running","archive_status":"active"}],"next_cursor":null}),
        ),
        (
            200,
            json!({"id":SERVER_ID,"status":"idle","archive_status":"archived","messages":[]}),
        ),
    ]);
    call(&mut c, &mut h, "threads", json!({}));

    let archived = call(&mut c, &mut h, "archive_thread", json!({"id":SERVER_ID}));
    assert_eq!(archived["data"]["section"], "archived", "{archived}");
    let request = h.actions.last().unwrap();
    assert_eq!(request["method"], "PATCH");
    assert_eq!(
        request["url"],
        format!("https://one.test/api/accounts/ana/threads/{SERVER_ID}")
    );
    assert_eq!(sent_body(&h), json!({"status":"archived"}));

    let inbox = call(&mut c, &mut h, "cached_threads", json!({}));
    assert_eq!(
        inbox["data"]["threads"][0]["section"], "archived",
        "{inbox}"
    );

    h.responses.push_back((
        200,
        json!({"id":SERVER_ID,"status":"idle","archive_status":"active","messages":[]}),
    ));
    let restored = call(
        &mut c,
        &mut h,
        "archive_thread",
        json!({"id":SERVER_ID,"archived":false}),
    );
    assert_eq!(restored["data"]["section"], "recent", "{restored}");
    assert_eq!(sent_body(&h), json!({"status":"active"}));
    let inbox = call(&mut c, &mut h, "cached_threads", json!({}));
    assert_eq!(inbox["data"]["threads"][0]["section"], "recent", "{inbox}");

    let count = h.actions.len();
    let invalid = call(
        &mut c,
        &mut h,
        "archive_thread",
        json!({"id":SERVER_ID,"archived":"no"}),
    );
    assert!(invalid["error"].is_string());
    assert_eq!(h.actions.len(), count);
}

#[test]
fn palette_searches_the_stored_inbox_plugins_and_lounges_of_the_selected_account() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let id = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    h.responses
        .push_back((200, json!({"organizations":[{"name":"team"}]})));
    call(&mut c, &mut h, "organizations", json!({}));
    call(
        &mut c,
        &mut h,
        "select_organization",
        json!({"id":id,"name":"team"}),
    );
    h.responses.push_back((
        200,
        json!({"threads":[{"id":SERVER_ID,"title":"Release plan","status":"idle","archive_status":"active"}],"next_cursor":null}),
    ));
    call(&mut c, &mut h, "threads", json!({}));
    let lounge = "11111111-1111-1111-1111-111111111111";
    h.responses.push_back((
        200,
        json!({"lounges":[{"id":lounge,"kind":"lounge","name":"releases","members":[],"unread":0}],"directs":[]}),
    ));
    call(&mut c, &mut h, "lounges", json!({}));

    h.responses.push_back((
        200,
        json!({"plugins":[{"id":"crm","name":"Customers","icon":"people"}]}),
    ));
    let generation = call(&mut c, &mut h, "snapshot", json!({}))["view"]["generation"].clone();
    call(
        &mut c,
        &mut h,
        "read",
        json!({"operation":"plugins","args":{},"if_generation":generation}),
    );

    // Offline and without requests: the palette reads only what is stored.
    h.offline = true;
    let before = h.actions.len();
    let found = call(&mut c, &mut h, "palette", json!({"query":"release"}));
    assert_eq!(h.actions.len(), before);
    let urls: Vec<&str> = found["data"]["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|i| i["url"].as_str().unwrap())
        .collect();
    assert_eq!(
        urls,
        [
            format!("/threads/{SERVER_ID}"),
            format!("/lounges/{lounge}")
        ]
    );
    let plugin = call(&mut c, &mut h, "palette", json!({"query":"cust"}));
    assert_eq!(plugin["data"]["items"][0]["id"], "crm");
    let threads = call(
        &mut c,
        &mut h,
        "palette",
        json!({"query":"cust","kind":"thread"}),
    );
    assert_eq!(threads["data"]["items"], json!([]));
    // Navigating to a result opens it like any link.
    call(&mut c, &mut h, "navigate", json!({"url":urls[1]}));
    let view = call(&mut c, &mut h, "snapshot", json!({}));
    assert_eq!(view["view"]["navigation"]["lounge_id"], lounge);

    // Another account's lounges and plugins are not offered.
    call(
        &mut c,
        &mut h,
        "select_organization",
        json!({"id":id,"name":null}),
    );
    for query in ["#rel", "cust"] {
        let personal = call(&mut c, &mut h, "palette", json!({"query":query}));
        assert_eq!(personal["data"]["items"], json!([]));
    }
}
/// A plugin's logic may take seconds, and its screen may ask for a lot.
#[test]
fn a_slow_plugin_does_not_hold_up_the_app_and_its_answer_stays_with_its_account() {
    use std::{
        sync::{Arc, Mutex, mpsc},
        time::Duration,
    };
    struct Slow(mpsc::Sender<()>, mpsc::Receiver<()>);
    impl Host for Slow {
        fn perform(&mut self, _: Value) -> std::result::Result<Value, String> {
            self.0.send(()).unwrap();
            self.1.recv().unwrap();
            Ok(json!({"status":200,"body":json!({"result":"private"}).to_string()}))
        }
    }
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let first = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    login(&mut c, &mut h, "https://two.test", 2, i64::MAX);
    let generation = call(&mut c, &mut h, "snapshot", json!({}))["view"]["generation"].clone();
    let client = Arc::new(Mutex::new(c));
    let ((entered, waiting), (release, released)) = (mpsc::channel(), mpsc::channel());
    let running = client.clone();
    let act = std::thread::spawn(move || {
        let args = json!({"id":"crm","action":"slow","input":{},"if_generation":generation});
        crate::bridge::dispatch(
            &running,
            &json!({"operation":"plugin_act","args":args}).to_string(),
            &mut Slow(entered, released),
        )
    });
    waiting.recv_timeout(Duration::from_secs(5)).unwrap();
    let free = client
        .try_lock()
        .map(|mut client| call(&mut client, &mut h, "switch_profile", json!({"id":first})));
    release.send(()).unwrap();
    let answer: Value = serde_json::from_str(&act.join().unwrap()).unwrap();
    assert!(
        free.expect("the plugin held the client")
            .get("error")
            .is_none()
    );
    assert_eq!(
        answer["error"],
        "The account changed. Open the plugin again."
    );
    assert!(answer["data"].is_null());
}
#[test]
fn a_refreshed_first_page_keeps_the_pages_loaded_after_it() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let thread =
        |id: &str, status: &str| json!({"id":id,"status":status,"archive_status":"active"});
    let ids = |page: &Value| -> Vec<String> {
        page["data"]["threads"]
            .as_array()
            .unwrap()
            .iter()
            .map(|t| t["id"].as_str().unwrap().to_string())
            .collect()
    };
    h.responses.extend([
        (
            200,
            json!({"threads":[thread("a","idle"), thread("b","idle")],"next_cursor":"after-b"}),
        ),
        (
            200,
            json!({"threads":[thread("c","idle"), thread("d","idle")],"next_cursor":"after-d"}),
        ),
        // `d` started working, so it moved to the top and pushed `b` off the first page.
        (
            200,
            json!({"threads":[thread("d","running"), thread("a","idle")],"next_cursor":"after-a"}),
        ),
    ]);
    call(&mut c, &mut h, "threads", json!({}));
    call(&mut c, &mut h, "threads", json!({"cursor":"after-b"}));
    let refreshed = call(&mut c, &mut h, "threads", json!({}));
    assert_eq!(ids(&refreshed), ["d", "a", "b", "c"]);
    assert_eq!(refreshed["data"]["threads"][0]["section"], "in_progress");
    // Paging continues after the last thread loaded, not after the new first page.
    assert_eq!(refreshed["data"]["next_cursor"], "after-d");
    assert_eq!(
        call(&mut c, &mut h, "cached_threads", json!({}))["data"]["next_cursor"],
        "after-d"
    );

    // A first page that is the whole inbox replaces it: `b` and `c` are gone.
    h.responses.push_back((
        200,
        json!({"threads":[thread("d","idle"), thread("a","idle")],"next_cursor":null}),
    ));
    let whole = call(&mut c, &mut h, "threads", json!({}));
    assert_eq!(ids(&whole), ["d", "a"]);
    assert_eq!(whole["data"]["next_cursor"], Value::Null);
}

#[test]
fn ai_subscriptions_connect_claude_and_sign_in_to_chatgpt() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    const ADA: &str = "0192f0a0-0000-7000-8000-00000000000a";
    const GRACE: &str = "0192f0a0-0000-7000-8000-00000000000b";
    const CLAUDE: &str = "0192f0a0-0000-7000-8000-00000000000c";
    // The server's answer: every subscription, then what can be added.
    let index = |claude: bool| {
        let mut connections = vec![
            json!({"id":ADA,"provider":"chatgpt","name":"Work","account":"ada@example.com","connected":true,"runs_threads":true}),
            json!({"id":GRACE,"provider":"chatgpt","name":"","account":"grace@example.com","connected":true,"runs_threads":false}),
        ];
        if claude {
            connections.push(json!({"id":CLAUDE,"provider":"claude","name":null,"account":null,"connected":true,"runs_threads":false}));
        }
        json!({
            "subscriptions":[],
            "connections":connections,
            "providers":[
                {"provider":"claude","login_available":true},
                {"provider":"chatgpt","login_available":true}]
        })
    };
    let chatgpt = json!([
        {"id":ADA,"provider":"chatgpt","name":"Work","account":"ada@example.com","runs_threads":true},
        {"id":GRACE,"provider":"chatgpt","name":null,"account":"grace@example.com","runs_threads":false}
    ]);

    // Several subscriptions of one provider are listed, each with its name
    // and account; a provider stays offered while connected, but not one this
    // server can't sign in to, and a sign-in that never finished isn't listed.
    h.responses.push_back((
        200,
        json!({
            "connections":[
                {"id":ADA,"provider":"chatgpt","name":"Work","account":"ada@example.com","connected":true,"runs_threads":true},
                {"id":GRACE,"provider":"chatgpt","name":null,"account":"grace@example.com","connected":true,"runs_threads":false},
                {"id":CLAUDE,"provider":"chatgpt","name":null,"account":null,"connected":false,"runs_threads":false}],
            "providers":[
                {"provider":"claude","login_available":true},
                {"provider":"chatgpt","login_available":false}]
        }),
    ));
    let listed = call(&mut c, &mut h, "ai_subscriptions", json!({}));
    assert_eq!(
        listed["data"],
        json!({"subscriptions":chatgpt,"available":[{"provider":"claude"}]})
    );
    h.responses.push_back((200, index(false)));
    let listed = call(&mut c, &mut h, "ai_subscriptions", json!({}));
    assert_eq!(
        listed["data"]["available"],
        json!([{"provider":"claude"},{"provider":"chatgpt"}])
    );
    assert_eq!(
        h.actions.last().unwrap()["url"],
        "https://one.test/api/me/ai-subscriptions"
    );

    // An API key instead of the setup token: the server refuses it, and the person hears why.
    h.responses
        .push_back((422, json!({"message":"Provide the subscription token"})));
    let refused = call(
        &mut c,
        &mut h,
        "connect_claude",
        json!({"token":"sk-ant-api03"}),
    );
    assert_eq!(refused["error"], CLAUDE_TOKEN_REFUSED);

    h.responses.push_back((200, index(true)));
    let connected = call(
        &mut c,
        &mut h,
        "connect_claude",
        json!({"token":"  sk-ant-oat01-x \n"}),
    );
    // A Claude token names no account.
    assert_eq!(
        connected["data"]["subscriptions"][2],
        json!({"id":CLAUDE,"provider":"claude","name":null,"account":null,"runs_threads":false})
    );
    let request = h.actions.last().unwrap();
    assert_eq!(request["method"], "PUT");
    assert_eq!(
        request["url"],
        "https://one.test/api/me/ai-subscriptions/claude"
    );
    // Pasted tokens keep no surrounding whitespace.
    assert_eq!(sent_body(&h), json!({"token":"sk-ant-oat01-x"}));
    // The token never reaches a view or the vault.
    assert!(!connected.to_string().contains("sk-ant-oat01-x"));
    assert!(!h.vault.as_ref().unwrap().contains("sk-ant-oat01-x"));

    h.responses.push_back((
        200,
        json!({"login_id":"l&1","user_code":"ABCD-EFGH","verification_url":"https://auth.openai.com/codex/device","interval":5,"expires_at":"2026-11-25T23:00:00Z"}),
    ));
    let started = call(&mut c, &mut h, "start_chatgpt_login", json!({}));
    assert_eq!(started["data"]["user_code"], "ABCD-EFGH");

    h.responses.push_back((200, json!({"status":"pending"})));
    let pending = call(
        &mut c,
        &mut h,
        "poll_chatgpt_login",
        json!({"login_id":"l&1"}),
    );
    assert_eq!(pending["data"]["status"], "pending");
    assert_eq!(sent_body(&h), json!({"login_id":"l&1"}));

    h.responses.push_back((410, json!({"message":"expired"})));
    let expired = call(
        &mut c,
        &mut h,
        "poll_chatgpt_login",
        json!({"login_id":"l&1"}),
    );
    assert_eq!(expired["data"]["status"], "failed");

    // Cancelling a sign-in the server already forgot is done.
    h.responses
        .push_back((404, json!({"message":"Not found."})));
    let cancelled = call(
        &mut c,
        &mut h,
        "cancel_chatgpt_login",
        json!({"login_id":"l&1"}),
    );
    assert!(cancelled.get("error").is_none(), "{cancelled}");
    let request = h.actions.last().unwrap();
    assert_eq!(request["method"], "DELETE");
    assert_eq!(
        request["url"],
        "https://one.test/api/me/ai-subscriptions/chatgpt/login?login_id=l%261"
    );

    // Renaming names one subscription; an empty name goes back to the provider's.
    h.responses.push_back((200, index(true)));
    let renamed = call(
        &mut c,
        &mut h,
        "rename_ai_subscription",
        json!({"id":GRACE,"name":"  Personal "}),
    );
    assert!(renamed.get("error").is_none(), "{renamed}");
    let request = h.actions.last().unwrap();
    assert_eq!(request["method"], "PATCH");
    assert_eq!(
        request["url"],
        format!("https://one.test/api/me/ai-subscriptions/{GRACE}")
    );
    assert_eq!(sent_body(&h), json!({"name":"Personal"}));
    h.responses
        .push_back((422, json!({"message":"Use a name"})));
    let refused = call(
        &mut c,
        &mut h,
        "rename_ai_subscription",
        json!({"id":GRACE,"name":"x"}),
    );
    assert_eq!(refused["error"], NAME_REFUSED);

    // Disconnecting names one subscription, never a whole provider.
    h.responses.push_back((200, index(false)));
    let disconnected = call(
        &mut c,
        &mut h,
        "disconnect_ai_subscription",
        json!({"id":CLAUDE}),
    );
    assert_eq!(disconnected["data"]["subscriptions"], chatgpt);
    let request = h.actions.last().unwrap();
    assert_eq!(request["method"], "DELETE");
    assert_eq!(
        request["url"],
        format!("https://one.test/api/me/ai-subscriptions/{CLAUDE}")
    );
    // Nothing reaches the server for an ID that isn't one, or a bad name.
    let requests = h.actions.len();
    for (operation, args) in [
        ("disconnect_ai_subscription", json!({"id":"../x"})),
        ("disconnect_ai_subscription", json!({"provider":"claude"})),
        (
            "rename_ai_subscription",
            json!({"id":GRACE,"name":"two\nlines"}),
        ),
        (
            "rename_ai_subscription",
            json!({"id":GRACE,"name":"x".repeat(61)}),
        ),
    ] {
        let refused = call(&mut c, &mut h, operation, args);
        assert!(refused["error"].is_string(), "{operation}: {refused}");
    }
    assert_eq!(h.actions.len(), requests);

    // A server or account without the feature.
    h.responses
        .push_back((404, json!({"message":"Not found."})));
    let unavailable = call(&mut c, &mut h, "ai_subscriptions", json!({}));
    assert_eq!(unavailable["error"], AI_SUBSCRIPTIONS_UNAVAILABLE);
}

#[test]
fn model_routing_shapes_routes_and_changes_only_what_was_picked() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    const WORK: &str = "0192f0a0-0000-7000-8000-00000000000a";
    const HOME: &str = "0192f0a0-0000-7000-8000-00000000000b";
    let models = json!([
        {"id":"gpt-6-sol","name":"GPT-6 Sol","efforts":["low","medium","high"]},
        {"id":"fast","name":"Fast","efforts":["low"]}]);
    // The server's answer: Threads pinned to the second subscription, a
    // model and high effort; Home on Auto.
    let settings = |threads_subscription: Value, available: bool| {
        json!({
            "subscriptions":[
                {"id":WORK,"name":"Work","account":"ada@example.com"},
                {"id":HOME,"name":null,"account":"ada@home.example"}],
            "default_model":"gpt-6-sol",
            "default_effort":"low",
            "routes":[
                {"route":"threads","subscription_id":threads_subscription,"model":"gpt-6-sol","effort":"high",
                 "subscription_available":available,
                 "efforts":["minimal","low","medium","high","xhigh"],"models":models},
                {"route":"home","subscription_id":null,"model":null,"effort":null,
                 "subscription_available":true,"efforts":["minimal","low","medium"],"models":models}]
        })
    };

    h.responses.push_back((200, settings(json!(HOME), true)));
    let listed = call(&mut c, &mut h, "model_routing", json!({}));
    assert_eq!(
        h.actions.last().unwrap()["url"],
        "https://one.test/api/me/model-routing"
    );
    let threads = &listed["data"]["routes"][0];
    assert_eq!(listed["data"]["available"], true);
    assert_eq!(threads["title"], "New Threads");
    // An unnamed subscription shows its account.
    assert_eq!(threads["summary"], "ada@home.example · GPT-6 Sol · High");
    assert_eq!(threads["warning"], Value::Null);
    // Auto says what it runs on now: the first subscription, Luft's model and
    // effort. Accounts are a second line, so long emails never wrap a menu.
    assert_eq!(
        threads["subscriptions"],
        json!([
            {"id":null,"label":"Auto (Work)","detail":"ada@example.com"},
            {"id":WORK,"label":"Work","detail":"ada@example.com"},
            {"id":HOME,"label":"ChatGPT","detail":"ada@home.example"}])
    );
    assert_eq!(
        threads["models"][0],
        json!({"id":null,"label":"Auto (GPT-6 Sol)"})
    );
    // Only the efforts both the route and its model allow.
    let efforts = |route: &Value| -> Vec<Value> {
        route["efforts"]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| e["label"].clone())
            .collect()
    };
    assert_eq!(efforts(threads), ["Auto (Low)", "Low", "Medium", "High"]);
    let home = &listed["data"]["routes"][1];
    assert_eq!(home["summary"], "Work · GPT-6 Sol · Low");
    assert_eq!(efforts(home), ["Auto (Low)", "Low", "Medium"]);

    // A model that can't run at high sets the effort back to Auto.
    h.responses.push_back((200, settings(json!(HOME), true)));
    h.responses.push_back((200, settings(json!(HOME), true)));
    call(
        &mut c,
        &mut h,
        "set_model_route",
        json!({"route":"threads","model":"fast"}),
    );
    let request = h.actions.last().unwrap();
    assert_eq!(request["method"], "PUT");
    assert_eq!(
        request["url"],
        "https://one.test/api/me/model-routing/threads"
    );
    assert_eq!(
        sent_body(&h),
        json!({"subscription_id":HOME,"model":"fast","effort":null})
    );

    // An effort alone keeps the subscription and model.
    h.responses.push_back((200, settings(json!(HOME), true)));
    h.responses.push_back((200, settings(json!(HOME), true)));
    call(
        &mut c,
        &mut h,
        "set_model_route",
        json!({"route":"threads","effort":"medium"}),
    );
    assert_eq!(
        sent_body(&h),
        json!({"subscription_id":HOME,"model":"gpt-6-sol","effort":"medium"})
    );

    // Another subscription may not offer them, so model and effort go back to Auto.
    h.responses.push_back((200, settings(json!(HOME), true)));
    h.responses.push_back((422, json!({"message":"no"})));
    let refused = call(
        &mut c,
        &mut h,
        "set_model_route",
        json!({"route":"threads","subscription_id":WORK}),
    );
    assert_eq!(
        sent_body(&h),
        json!({"subscription_id":WORK,"model":null,"effort":null})
    );
    assert_eq!(refused["error"], MODEL_ROUTE_REFUSED);

    // Nothing is sent for a route, subscription or value the server can't have.
    let sent = h.actions.len();
    for args in [
        json!({"route":"other"}),
        json!({"route":"threads","subscription_id":"../x"}),
        json!({"route":"threads","model":7}),
    ] {
        assert!(call(&mut c, &mut h, "set_model_route", args)["error"].is_string());
    }
    assert_eq!(h.actions.len(), sent);

    // A pinned subscription that was disconnected stays selected, and says why
    // the route won't run.
    h.responses.push_back((
        200,
        settings(json!("0192f0a0-0000-7000-8000-0000000000ff"), false),
    ));
    let listed = call(&mut c, &mut h, "model_routing", json!({}));
    let threads = &listed["data"]["routes"][0];
    assert!(
        threads["warning"]
            .as_str()
            .unwrap()
            .contains("disconnected")
    );
    assert_eq!(
        threads["subscriptions"].as_array().unwrap().last().unwrap()["label"],
        "Disconnected subscription"
    );
    assert!(
        threads["summary"]
            .as_str()
            .unwrap()
            .starts_with("Disconnected subscription")
    );

    h.responses.push_back((404, json!({})));
    let unavailable = call(&mut c, &mut h, "model_routing", json!({}));
    assert_eq!(unavailable["error"], MODEL_ROUTING_UNAVAILABLE);
}

#[test]
fn account_settings_use_the_selected_identity_without_switching_workspace() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let one = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let two = login(&mut c, &mut h, "https://one.test", 2, i64::MAX);
    let before = call(&mut c, &mut h, "navigate", json!({"url":"/profile"}))["view"].clone();
    let id = "0192f0a0-0000-7000-8000-000000000001";
    for (operation, mut args, response) in [
        (
            "ai_subscriptions",
            json!({}),
            json!({"subscriptions":[{"provider":"chatgpt","connected":true}]}),
        ),
        (
            "disconnect_ai_subscription",
            json!({"id":id}),
            json!({"subscriptions":[]}),
        ),
        ("mcp_servers", json!({}), json!({"servers":[]})),
        (
            "add_mcp_server",
            json!({"url":"https://tools.test/mcp"}),
            json!({"server":{"id":id,"connected":false}}),
        ),
        (
            "authorize_mcp_server",
            json!({"id":id}),
            json!({"url":"https://auth.example/authorize?state=s"}),
        ),
        (
            "complete_mcp_server",
            json!({"url":"luft://mcp-callback?state=s&code=c"}),
            json!({"server":{"id":id,"connected":true}}),
        ),
        ("remove_mcp_server", json!({"id":id}), Value::Null),
    ] {
        args["profile_id"] = json!(one);
        h.responses.push_back((200, response));
        let result = call(&mut c, &mut h, operation, args);
        assert!(result.get("error").is_none(), "{operation}: {result}");
        assert_eq!(
            h.actions.last().unwrap()["headers"]["Authorization"],
            format!("Bearer {}", token(i64::MAX, 1))
        );
        for field in ["active_profile_id", "navigation", "generation"] {
            assert_eq!(result["view"][field], before[field], "{operation}: {field}");
        }
    }
    let live = call(
        &mut c,
        &mut h,
        "live_connect",
        json!({"profile_id":one,"id":"ai_subscriptions","socket":"settings"}),
    );
    assert!(live.get("error").is_none(), "{live}");
    assert!(
        live["data"]["protocols"]
            .as_array()
            .unwrap()
            .contains(&json!(format!(
                "base64url.bearer.phx.{}",
                URL_SAFE_NO_PAD.encode(token(i64::MAX, 1))
            )))
    );
    let count = h.actions.len();
    for profile in [json!("missing"), Value::Null] {
        assert!(
            call(&mut c, &mut h, "mcp_servers", json!({"profile_id":profile}))["error"].is_string()
        );
    }
    assert_eq!(h.actions.len(), count);
    h.responses.push_back((200, json!({"subscriptions":[]})));
    call(&mut c, &mut h, "ai_subscriptions", json!({}));
    assert_eq!(
        h.actions.last().unwrap()["headers"]["Authorization"],
        format!("Bearer {}", token(i64::MAX, 2))
    );
    let signed_out = call(&mut c, &mut h, "sign_out", json!({"profile_id":one}));
    assert_eq!(signed_out["view"]["active_profile_id"], two);
    assert_eq!(signed_out["view"]["navigation"], before["navigation"]);
    assert_eq!(signed_out["view"]["profiles"].as_array().unwrap().len(), 1);
}

#[test]
fn sign_out_removes_expired_accounts_and_is_idempotent() {
    for explicit in [false, true] {
        let (mut c, mut h) = (MobileClient::new(), Fake::default());
        let one = login(&mut c, &mut h, "https://one.test", 1, 1);
        h.responses.push_back((401, json!({})));
        let rejected = call(&mut c, &mut h, "ai_subscriptions", json!({}));
        assert_eq!(rejected["view"]["profiles"][0]["rejected"], true);
        let args = if explicit {
            json!({"profile_id":one})
        } else {
            json!({})
        };
        let removed = call(&mut c, &mut h, "sign_out", args);
        assert!(removed.get("error").is_none(), "{removed}");
        assert_eq!(removed["view"]["profiles"], json!([]));
        let again = call(&mut c, &mut h, "sign_out", json!({}));
        assert!(again.get("error").is_none(), "{again}");
    }
}

#[test]
fn deleting_an_inactive_account_preserves_the_active_workspace() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let one = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let two = login(&mut c, &mut h, "https://one.test", 2, i64::MAX);
    let before = call(&mut c, &mut h, "navigate", json!({"url":"/profile"}))["view"].clone();
    h.responses.push_back((204, Value::Null));
    let removed = call(&mut c, &mut h, "delete_account", json!({"profile_id":one}));
    assert!(removed.get("error").is_none(), "{removed}");
    let request = h
        .actions
        .iter()
        .rev()
        .find(|a| a["type"] == "http")
        .unwrap();
    assert_eq!(request["url"], "https://one.test/api/accounts/ana");
    assert_eq!(
        request["headers"]["Authorization"],
        format!("Bearer {}", token(i64::MAX, 1))
    );
    assert_eq!(removed["view"]["active_profile_id"], two);
    assert_eq!(removed["view"]["navigation"], before["navigation"]);
    assert_eq!(removed["view"]["profiles"].as_array().unwrap().len(), 1);
}

#[test]
fn mcp_servers_are_listed_changed_and_signed_in_to_per_list() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let id = "0192f0a0-0000-7000-8000-000000000001";

    h.responses.push_back((200, json!({"servers":[]})));
    let listed = call(&mut c, &mut h, "mcp_servers", json!({}));
    assert_eq!(listed["data"], json!({"servers":[]}));
    assert_eq!(
        h.actions.last().unwrap()["url"],
        "https://one.test/api/me/mcp-servers"
    );

    h.responses.push_back((
        422,
        json!({"code":"invalid_url","message":"Enter the server's HTTPS URL."}),
    ));
    let refused = call(
        &mut c,
        &mut h,
        "add_mcp_server",
        json!({"url":"http://x","account_handle":"team"}),
    );
    assert_eq!(refused["error"], "Enter the server's HTTPS URL.");
    assert_eq!(
        h.actions.last().unwrap()["url"],
        "https://one.test/api/accounts/team/mcp-servers"
    );

    h.responses.push_back((403, json!({"code":"forbidden"})));
    let members = call(
        &mut c,
        &mut h,
        "remove_mcp_server",
        json!({"id":id,"account_handle":"team"}),
    );
    assert_eq!(members["error"], ADMINS_ONLY);

    // Handles and IDs never reach the URL unchecked.
    let requests = h.actions.len();
    for args in [json!({"account_handle":"../x"}), json!({"id":"../x"})] {
        let op = if args.get("id").is_some() {
            "remove_mcp_server"
        } else {
            "mcp_servers"
        };
        assert!(call(&mut c, &mut h, op, args)["error"].is_string());
    }
    assert_eq!(h.actions.len(), requests);

    // Nothing started: a callback completes nothing.
    let stray = call(
        &mut c,
        &mut h,
        "complete_mcp_server",
        json!({"url":"luft://mcp-callback?state=s&code=c"}),
    );
    assert!(stray["error"].is_string());
    assert_eq!(h.actions.len(), requests);

    h.responses
        .push_back((200, json!({"url":"https://auth.example/authorize?state=s"})));
    let started = call(
        &mut c,
        &mut h,
        "authorize_mcp_server",
        json!({"id":id,"account_handle":"team"}),
    );
    assert_eq!(
        started["data"],
        json!({"url":"https://auth.example/authorize?state=s","callback_scheme":"luft"})
    );
    assert_eq!(
        h.actions.last().unwrap()["url"],
        format!("https://one.test/api/accounts/team/mcp-servers/{id}/authorize")
    );

    // The core remembers the list: the callback goes to the organization's.
    h.responses
        .push_back((200, json!({"server":{"id":id,"connected":true}})));
    let completed = call(
        &mut c,
        &mut h,
        "complete_mcp_server",
        json!({"url":"luft://mcp-callback?state=s&code=c%26d&iss=https%3A%2F%2Fauth.example"}),
    );
    assert_eq!(completed["data"]["server"]["connected"], true);
    assert_eq!(
        h.actions.last().unwrap()["url"],
        "https://one.test/api/accounts/team/mcp-servers/complete"
    );
    assert_eq!(
        sent_body(&h),
        json!({"state":"s","code":"c&d","iss":"https://auth.example"})
    );

    // Used once.
    let requests = h.actions.len();
    let again = call(
        &mut c,
        &mut h,
        "complete_mcp_server",
        json!({"url":"luft://mcp-callback?state=s&code=c"}),
    );
    assert!(again["error"].is_string());

    // A refused sign-in says so without asking the server.
    h.responses
        .push_back((200, json!({"url":"https://auth.example/authorize"})));
    call(&mut c, &mut h, "authorize_mcp_server", json!({"id":id}));
    let denied = call(
        &mut c,
        &mut h,
        "complete_mcp_server",
        json!({"url":"luft://mcp-callback?state=s&error=access_denied"}),
    );
    assert_eq!(denied["error"], MCP_CANCELLED);
    assert_eq!(h.actions.len(), requests + 1);
}

#[test]
fn an_mcp_sign_in_survives_another_profiles_mcp_operations() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let one = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let two = login(&mut c, &mut h, "https://two.test", 2, i64::MAX);
    let id = "0192f0a0-0000-7000-8000-000000000001";

    call(&mut c, &mut h, "switch_profile", json!({"id":one}));
    h.responses
        .push_back((200, json!({"url":"https://auth.example/authorize?state=s"})));
    call(&mut c, &mut h, "authorize_mcp_server", json!({"id":id}));

    // The other profile can't complete it, and listing its servers keeps it.
    call(&mut c, &mut h, "switch_profile", json!({"id":two}));
    let elsewhere = call(
        &mut c,
        &mut h,
        "complete_mcp_server",
        json!({"url":"luft://mcp-callback?state=s&code=c"}),
    );
    assert!(elsewhere["error"].is_string());
    h.responses.push_back((200, json!({"servers":[]})));
    call(&mut c, &mut h, "mcp_servers", json!({}));

    call(&mut c, &mut h, "switch_profile", json!({"id":one}));
    h.responses
        .push_back((200, json!({"server":{"id":id,"connected":true}})));
    let completed = call(
        &mut c,
        &mut h,
        "complete_mcp_server",
        json!({"url":"luft://mcp-callback?state=s&code=c"}),
    );
    assert_eq!(
        completed["data"]["server"]["connected"], true,
        "{completed}"
    );
    assert_eq!(
        h.actions.last().unwrap()["url"],
        "https://one.test/api/me/mcp-servers/complete"
    );
}

#[test]
fn live_diffs_merge_into_the_store_and_queued_replies_stay_unsent_until_the_server_has_them() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let message = |id: &str, position: u64, role: &str, content: &str| json!({"id":id,"position":position,"role":role,"content":content});
    let mut loaded = server_thread(json!([
        message("m1", 1, "assistant", "first"),
        message("m2", 2, "assistant", "second"),
    ]));
    loaded["revision"] = json!(2);
    loaded["has_more"] = json!(true);
    loaded["next_before"] = json!(1);
    h.responses.push_back((200, loaded.clone()));
    call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));

    // The socket resumes from the stored revision.
    let plan = call(
        &mut c,
        &mut h,
        "live_connect",
        json!({"id":SERVER_ID,"socket":"s"}),
    );
    let join: Value = serde_json::from_str(plan["data"]["join"].as_str().unwrap()).unwrap();
    assert_eq!(join[4]["sync"], true);
    assert_eq!(join[4]["since"], 2);

    h.offline = true;
    let queued = call(
        &mut c,
        &mut h,
        "send_message",
        json!({"id":SERVER_ID,"content":"Ship it"}),
    );
    let unsent = queued["data"]["messages"]
        .as_array()
        .unwrap()
        .last()
        .unwrap()
        .clone();
    assert_eq!(unsent["send_state"], "offline", "{queued}");
    h.offline = false;

    let receive = |c: &mut MobileClient, h: &mut Fake, event: &str, payload: Value| {
        let frame = json!(["1", "1", format!("threads:ana:{SERVER_ID}"), event, payload]);
        let out = call(
            c,
            h,
            "live_receive",
            json!({"socket":"s","id":SERVER_ID,"message":frame.to_string()}),
        );
        assert!(out.get("error").is_none(), "{out}");
        out["data"].clone()
    };
    let joined = receive(
        &mut c,
        &mut h,
        "phx_reply",
        json!({"status":"ok","response":{}}),
    );
    assert_eq!(joined["changed"], false, "{joined}");

    // An edit to a stored message, the queued reply as the server stored it,
    // and an edit to a message before the stored page.
    let mut reply = message("m3", 4, "user", "Ship it");
    reply["request_id"] = unsent["id"].clone();
    let diff = json!({"reset":false,"cursor":4,"thread":{
        "id":SERVER_ID,"status":"running","archive_status":"active","revision":4,
        "messages":[message("m0", 0, "assistant", "older"), message("m1", 1, "assistant", "edited"), reply]
    }});
    let out = receive(&mut c, &mut h, "diff", diff.clone());
    assert_eq!(out["changed"], true, "{out}");
    assert!(out.get("diff").is_none());

    let cached = call(&mut c, &mut h, "cached_thread", json!({"id":SERVER_ID}))["data"].clone();
    let contents: Vec<_> = cached["messages"]
        .as_array()
        .unwrap()
        .iter()
        .map(|m| m["content"].clone())
        .collect();
    assert_eq!(
        contents,
        [json!("edited"), json!("second"), json!("Ship it")],
        "{cached}"
    );
    assert!(cached["messages"][2].get("send_state").is_none());
    assert_eq!(cached["freshness"]["state"], "live");
    assert_eq!(cached["working"], true);
    assert_eq!(cached["has_more"], true);
    assert_eq!(cached["next_before"], 1);

    // A repeated diff and a slower load of an older revision change nothing.
    assert_eq!(receive(&mut c, &mut h, "diff", diff)["changed"], false);
    h.responses.push_back((200, loaded));
    let load = call(&mut c, &mut h, "thread", json!({"id":SERVER_ID}));
    assert_eq!(load["data"]["messages"][0]["content"], "edited", "{load}");

    let plan = call(
        &mut c,
        &mut h,
        "live_connect",
        json!({"id":SERVER_ID,"socket":"s"}),
    );
    let join: Value = serde_json::from_str(plan["data"]["join"].as_str().unwrap()).unwrap();
    assert_eq!(join[4]["since"], 4);

    // A delta the store can't apply (the conversation was dropped since the
    // join) reconnects, and the next join asks for the latest page.
    let directory = h.directory.clone().unwrap();
    let file = std::fs::read_dir(&directory)
        .unwrap()
        .map(|e| e.unwrap().path())
        .find(|p| p.extension().is_some_and(|e| e == "sqlite3"))
        .unwrap();
    rusqlite::Connection::open(file)
        .unwrap()
        .execute("DELETE FROM conversations WHERE id = ?1", [SERVER_ID])
        .unwrap();
    let out = receive(
        &mut c,
        &mut h,
        "diff",
        json!({"reset":false,"cursor":5,"thread":{"id":SERVER_ID,"messages":[]}}),
    );
    assert_eq!(
        (out["changed"].clone(), out["reconnect"].clone()),
        (json!(false), json!(true))
    );
    let plan = call(
        &mut c,
        &mut h,
        "live_connect",
        json!({"id":SERVER_ID,"socket":"s"}),
    );
    let join: Value = serde_json::from_str(plan["data"]["join"].as_str().unwrap()).unwrap();
    assert_eq!(join[4]["since"], Value::Null);
}

#[test]
fn live_refreshes_reach_the_edge_while_refresh_tokens_stay_scrubbed() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    call(
        &mut c,
        &mut h,
        "live_connect",
        json!({"id":"inbox","socket":"i"}),
    );
    let frame = json!([null, null, "threads:ana:inbox", "snapshot", {"revision": 7}]);
    let out = call(
        &mut c,
        &mut h,
        "live_receive",
        json!({"socket":"i","id":"inbox","message":frame.to_string()}),
    );
    assert_eq!(out["data"]["refresh"], true, "{out}");
    let profile = &out["view"]["profiles"][0];
    assert!(profile.is_object(), "{out}");
    assert!(profile.get("refresh").is_none() && profile.get("access").is_none());
    assert!(!out.to_string().contains("refresh-1"));
}

#[test]
fn failure_matches_a_new_clients_envelope() {
    // Swift decodes `view` strictly before it reads `error`, so a field the
    // constant lacks turns every bridge failure into a decoding error.
    let failure: Value = serde_json::from_str(crate::bridge::FAILURE).unwrap();
    let fresh: Value =
        serde_json::from_str(&MobileClient::new().read_error("Native bridge failed")).unwrap();
    assert_eq!(failure, fresh);
}

#[test]
fn a_panicked_operation_does_not_disable_the_bridge() {
    use std::sync::{Arc, Mutex};

    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let id = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let client = Arc::new(Mutex::new(c));
    let holder = client.clone();
    let panicked = std::thread::spawn(move || {
        let _guard = holder.lock().unwrap();
        panic!("an operation panicked while holding the client");
    })
    .join();
    assert!(panicked.is_err() && client.is_poisoned());

    let request = json!({"operation":"snapshot","args":{}}).to_string();
    let after: Value =
        serde_json::from_str(&crate::bridge::dispatch(&client, &request, &mut h)).unwrap();

    // The recovered client reads the vault from the host again.
    assert!(after.get("error").is_none(), "{after}");
    assert_eq!(after["view"]["active_profile_id"], id.as_str(), "{after}");
    assert!(!client.is_poisoned());
}

#[test]
fn a_socket_without_a_stored_thread_keeps_the_active_profiles_store() {
    let (mut c, mut h) = (MobileClient::new(), Fake::default());
    let other = login(&mut c, &mut h, "https://one.test", 1, i64::MAX);
    let active = login(&mut c, &mut h, "https://two.test", 2, i64::MAX);
    let cached = call(&mut c, &mut h, "cached_threads", json!({}));
    assert!(cached.get("error").is_none(), "{cached}");
    assert_eq!(c.store.as_ref().map(|(profile, _)| profile), Some(&active));

    // Settings follows another profile's AI subscriptions while the active
    // profile's inbox stays open.
    let plan = call(
        &mut c,
        &mut h,
        "live_connect",
        json!({"id":crate::live::AI_SUBSCRIPTIONS,"socket":"a","profile_id":other}),
    );
    assert!(plan.get("error").is_none(), "{plan}");
    assert_eq!(c.store.as_ref().map(|(profile, _)| profile), Some(&active));
}
