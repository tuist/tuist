//! Feature-registered read synchronization. The engine owns scheduling, not schemas.
use crate::{Transport, navigation::Navigation, request::Result, store::Store};
use serde_json::Value;
use std::{
    collections::HashSet,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
};
use url::Url;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Request {
    pub operation: String,
    pub args: Value,
}

/// Used by every background read lane, even when a feature accidentally tries
/// to send a mutation through its read handler.
pub struct ReadOnly<'a>(pub &'a mut dyn Transport);

impl Transport for ReadOnly<'_> {
    fn send(&mut self, method: &str, url: Url, body: Option<Value>) -> Result<(u64, Value)> {
        if method != "GET" || body.is_some() {
            return Err("Invalid background read");
        }
        self.0.send(method, url, body)
    }
}

/// A feature proposes destinations in priority order. Freshness and the total
/// network budget are enforced across all features, not separately per feature.
pub struct Candidate {
    pub request: Request,
    pub cached_at: Option<i64>,
    pub max_age_seconds: u32,
}

pub struct Context<'a> {
    pub store: &'a mut Store,
    pub account: &'a str,
    pub navigation: &'a Navigation,
    pub now: i64,
}

#[derive(Default)]
pub struct Preparation {
    pub response: Option<Result<Value>>,
    pub version: Option<u64>,
}

/// Features own API validation, cache reconciliation and invalidation. Only
/// registered read operations can enter the background lane; its transport also
/// rejects mutations. Network-only features keep the default cache hooks.
pub trait Feature: Send + Sync {
    fn operations(&self) -> &'static [&'static str];
    fn uses_store(&self) -> bool {
        true
    }
    fn load(
        &self,
        server: &Url,
        account: &str,
        request: &Request,
        now: i64,
        transport: &mut dyn Transport,
    ) -> Result<Value>;
    fn prepare(&self, _store: &mut Store, _request: &mut Request) -> Result<Preparation> {
        Ok(Preparation::default())
    }
    /// Present preparation/transport failures too, after session validation and
    /// before cache reconciliation. Authentication failures may be feature state.
    fn present(&self, result: Result<Value>) -> Result<Value> {
        result
    }
    /// Local-only presentation; must never call the transport.
    fn cached(
        &self,
        _store: &mut Store,
        _account: &str,
        _request: &Request,
        _now: i64,
    ) -> Result<Value> {
        Err("This read has no offline cache")
    }
    fn record(
        &self,
        _store: &mut Store,
        _account: &str,
        _request: &Request,
        result: Result<Value>,
        _now: i64,
        _version: Option<u64>,
    ) -> Result<Value> {
        result
    }
    fn candidates(&self, _context: &mut Context<'_>) -> Result<Vec<Candidate>> {
        Ok(Vec::new())
    }
}

pub struct Engine {
    features: Vec<Arc<dyn Feature>>,
    active: Option<Arc<AtomicBool>>,
}

impl Default for Engine {
    fn default() -> Self {
        let mut engine = Self {
            features: Vec::new(),
            active: None,
        };
        engine
            .register(Arc::new(crate::threads::Sync))
            .expect("thread read registration");
        engine
            .register(Arc::new(crate::home::Sync))
            .expect("home read registration");
        engine
            .register(Arc::new(crate::plugins::Sync))
            .expect("plugins read registration");
        engine
    }
}

impl Engine {
    /// Registration order is priority order. Ambiguous ownership is rejected,
    /// including duplicates within a single feature, before changing the registry.
    pub fn register(&mut self, feature: Arc<dyn Feature>) -> Result<()> {
        let mut operations = HashSet::new();
        if feature.operations().is_empty()
            || feature
                .operations()
                .iter()
                .any(|op| !operations.insert(*op) || self.feature(op).is_some())
        {
            return Err("Sync read operation already registered or empty");
        }
        self.features.push(feature);
        Ok(())
    }

    pub fn feature(&self, operation: &str) -> Option<Arc<dyn Feature>> {
        self.features
            .iter()
            .find(|feature| feature.operations().contains(&operation))
            .cloned()
    }

    /// Plan from local state only. No HTTP or UI types enter the scheduler.
    pub fn start(&mut self, context: &mut Context<'_>) -> Result<Job> {
        if self
            .active
            .as_ref()
            .is_some_and(|active| active.load(Ordering::SeqCst))
        {
            return Err("Prefetch already running");
        }
        let mut requests: Vec<(Arc<dyn Feature>, Request)> = Vec::new();
        for feature in &self.features {
            for candidate in feature.candidates(context)? {
                let fresh = candidate.cached_at.is_some_and(|at| {
                    at <= context.now
                        && context.now.saturating_sub(at) < i64::from(candidate.max_age_seconds)
                });
                if !fresh
                    && feature
                        .operations()
                        .contains(&candidate.request.operation.as_str())
                    && !requests
                        .iter()
                        .any(|(_, request)| request == &candidate.request)
                {
                    requests.push((feature.clone(), candidate.request));
                    if requests.len() == 3 {
                        break;
                    }
                }
            }
            if requests.len() == 3 {
                break;
            }
        }
        let active = Arc::new(AtomicBool::new(true));
        self.active = Some(active.clone());
        Ok(Job { active, requests })
    }

    pub fn cancel(&mut self) {
        if let Some(active) = self.active.take() {
            active.store(false, Ordering::SeqCst);
        }
    }
}

pub struct Job {
    active: Arc<AtomicBool>,
    requests: Vec<(Arc<dyn Feature>, Request)>,
}

impl Job {
    /// One read at a time; stop on cancellation or the first unavailable answer.
    pub fn run(self, mut load: impl FnMut(&dyn Feature, &Request) -> bool) -> usize {
        let mut warmed = 0;
        for (feature, request) in &self.requests {
            if !self.active.load(Ordering::SeqCst) || !load(feature.as_ref(), request) {
                break;
            }
            warmed += 1;
        }
        warmed
    }
}

impl Drop for Job {
    fn drop(&mut self) {
        self.active.store(false, Ordering::SeqCst);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    struct Fixture {
        operations: &'static [&'static str],
        candidates: Vec<(&'static str, Option<i64>)>,
        max_age_seconds: u32,
    }

    impl Feature for Fixture {
        fn operations(&self) -> &'static [&'static str] {
            self.operations
        }
        fn load(
            &self,
            _: &Url,
            _: &str,
            _: &Request,
            _: i64,
            _: &mut dyn Transport,
        ) -> Result<Value> {
            unreachable!()
        }
        fn candidates(&self, _: &mut Context<'_>) -> Result<Vec<Candidate>> {
            Ok(self
                .candidates
                .iter()
                .map(|(id, cached_at)| Candidate {
                    request: Request {
                        operation: self.operations[0].into(),
                        args: json!({"key":id}),
                    },
                    cached_at: *cached_at,
                    max_age_seconds: self.max_age_seconds,
                })
                .collect())
        }
    }

    #[test]
    fn registered_features_share_freshness_deduplication_and_one_budget() {
        let mut engine = Engine::default();
        engine
            .register(Arc::new(Fixture {
                operations: &["notes"],
                candidates: vec![
                    ("recent", Some(991)),
                    ("boundary", Some(990)),
                    ("boundary", None),
                    ("future", Some(1001)),
                ],
                max_age_seconds: 10,
            }))
            .unwrap();
        engine
            .register(Arc::new(Fixture {
                operations: &["tasks"],
                candidates: vec![
                    ("recent", Some(941)),
                    ("boundary", Some(940)),
                    ("outside-budget", None),
                ],
                max_age_seconds: 60,
            }))
            .unwrap();
        // A conflicting registration must fail atomically, not install its other read.
        assert!(
            engine
                .register(Arc::new(Fixture {
                    operations: &["other", "notes"],
                    candidates: vec![],
                    max_age_seconds: 0
                }))
                .is_err()
        );
        assert!(engine.feature("other").is_none());
        let (mut store, _) = Store::open(":memory:").unwrap();
        let navigation = Navigation::default();
        let mut context = Context {
            store: &mut store,
            account: "ana",
            navigation: &navigation,
            now: 1000,
        };
        let job = engine.start(&mut context).unwrap();
        assert!(engine.start(&mut context).is_err());
        let mut requests = Vec::new();
        assert_eq!(
            job.run(|feature, request| {
                assert!(feature.operations().contains(&request.operation.as_str()));
                requests.push((
                    request.operation.clone(),
                    request.args["key"].as_str().unwrap().to_owned(),
                ));
                true
            }),
            3
        );
        assert_eq!(
            requests,
            [
                ("notes".into(), "boundary".into()),
                ("notes".into(), "future".into()),
                ("tasks".into(), "boundary".into())
            ]
        );
    }

    #[test]
    fn canceled_job_cannot_cancel_its_replacement_and_unavailable_reads_stop_the_burst() {
        let mut engine = Engine::default();
        engine
            .register(Arc::new(Fixture {
                operations: &["notes"],
                candidates: vec![("one", None), ("two", None)],
                max_age_seconds: 60,
            }))
            .unwrap();
        let (mut store, _) = Store::open(":memory:").unwrap();
        let navigation = Navigation::default();
        let mut context = Context {
            store: &mut store,
            account: "ana",
            navigation: &navigation,
            now: 1000,
        };
        let old = engine.start(&mut context).unwrap();
        engine.cancel();
        let replacement = engine.start(&mut context).unwrap();
        assert_eq!(old.run(|_, _| panic!("canceled job performed HTTP")), 0);
        assert!(engine.start(&mut context).is_err());
        let mut requested = Vec::new();
        assert_eq!(
            replacement.run(|_, request| {
                requested.push(request.args["key"].clone());
                false
            }),
            0
        );
        assert_eq!(requested, [json!("one")]);
        assert_eq!(engine.start(&mut context).unwrap().run(|_, _| true), 2);
    }
}
