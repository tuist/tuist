//! The cache grants a token or an introspection response carries, and whether
//! they cover a request.
//!
//! Tuist's server mints these and this reads them back, so the shape is a type
//! rather than a set of map lookups: the two sides agree by convention, and a
//! type is where that convention is written down on this side.

use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::target::{Action, RequestTarget, Scope};
use crate::auth::Access;

/// Handles are compared lowercased, and an empty handle is treated as absent,
/// matching what the server writes.
fn normalized_handles(value: Option<&Value>) -> Vec<String> {
    let Some(Value::Array(items)) = value else {
        return Vec::new();
    };

    items
        .iter()
        .filter_map(Value::as_str)
        .map(str::trim)
        .filter(|handle| !handle.is_empty())
        .map(str::to_lowercase)
        .collect()
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct GrantBucket {
    #[serde(default)]
    pub read: Vec<String>,
    #[serde(default)]
    pub write: Vec<String>,
    /// Whether the handles in `write` may also be cleaned. `None` is a server
    /// that predates the flag, where every writer could clean; reading it as a
    /// refusal would stop everyone from cleaning until that server is upgraded.
    /// Make absence a refusal once the oldest supported self-hosted server
    /// sends it.
    #[serde(default)]
    pub clean: Option<bool>,
}

impl GrantBucket {
    fn from_value(value: Option<&Value>) -> Self {
        Self {
            read: normalized_handles(value.and_then(|bucket| bucket.get("read"))),
            write: normalized_handles(value.and_then(|bucket| bucket.get("write"))),
            clean: value
                .and_then(|bucket| bucket.get("clean"))
                .filter(|clean| !clean.is_null())
                // Only absence is a server that predates the flag. Any other
                // value than `true` allows nothing.
                .map(|clean| clean == &Value::Bool(true)),
        }
    }

    fn allows(&self, action: &Action, identifier: &str) -> bool {
        let granted = match action {
            Action::Read => &self.read,
            Action::Write => &self.write,
            Action::Clean if self.clean == Some(false) => return false,
            Action::Clean => &self.write,
        };
        if granted.iter().any(|handle| handle == identifier) {
            return true;
        }
        // Write implies read, so a writer never has to be granted both.
        matches!(action, Action::Read) && self.write.iter().any(|handle| handle == identifier)
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct CacheGrants {
    #[serde(default)]
    pub account: GrantBucket,
    #[serde(default)]
    pub project: GrantBucket,
    /// Accounts the server withheld from the grants because their free tier is
    /// exhausted. Absence from the grants is otherwise indistinguishable from
    /// never having had access, and the two need different answers.
    #[serde(default)]
    pub payment_required: Vec<String>,
    /// The subset of `payment_required` whose paid plan lapsed because a
    /// subscription payment failed, which needs a different answer again.
    #[serde(default)]
    pub payment_failed: Vec<String>,
}

impl CacheGrants {
    /// Reads the grants out of a JWT's claims or an introspection response.
    /// Absent or malformed grants read as empty rather than failing, so a token
    /// that predates them falls through to the paths that handle it.
    pub fn from_body(body: &Value) -> Self {
        let mut grants = Self::from_grants_value(body.get("cache_grants"));
        // Claims namespace the field alongside `cache_grants`; the introspection
        // response names it for the object it sits in. Both carry the same list.
        grants.payment_required = normalized_handles(
            body.get("cache_payment_required")
                .or_else(|| body.get("payment_required")),
        );
        grants.payment_failed = normalized_handles(
            body.get("cache_payment_failed")
                .or_else(|| body.get("payment_failed")),
        );
        grants
    }

    /// Whether the target was withheld for payment rather than never granted.
    pub fn payment_required_for(&self, target: &RequestTarget<'_>) -> bool {
        self.payment_required
            .iter()
            .any(|handle| handle == target.account.as_ref())
    }

    /// The billing refusal the target was withheld for, if any.
    pub fn payment_refusal_for(&self, target: &RequestTarget<'_>) -> Option<Access> {
        let payment_failed = self
            .payment_failed
            .iter()
            .any(|handle| handle == target.account.as_ref());

        if payment_failed {
            Some(Access::PaymentFailed)
        } else if self.payment_required_for(target) {
            Some(Access::PaymentRequired)
        } else {
            None
        }
    }

    /// The level these grants give one target: write implies read, so the
    /// answer is the highest action the buckets name it for.
    pub fn level(&self, target: &RequestTarget<'_>) -> Access {
        if self.allow(target, &Action::Clean) {
            Access::Clean
        } else if self.allow(target, &Action::Write) {
            Access::ReadWrite
        } else if self.allow(target, &Action::Read) {
            Access::Read
        } else {
            self.payment_refusal_for(target).unwrap_or(Access::Refused)
        }
    }

    fn from_grants_value(grants: Option<&Value>) -> Self {
        Self {
            // Filled in by `from_body`, which sees the enclosing object this
            // only receives the grants out of.
            payment_required: Vec::new(),
            payment_failed: Vec::new(),
            account: GrantBucket::from_value(grants.and_then(|grants| grants.get("account"))),
            project: GrantBucket::from_value(grants.and_then(|grants| grants.get("project"))),
        }
    }

    fn bucket(&self, scope: &Scope) -> &GrantBucket {
        match scope {
            Scope::Account => &self.account,
            Scope::Project => &self.project,
        }
    }

    /// A request naming no project is authorized against the account bucket
    /// alone, and one naming a project against the project bucket alone. There
    /// is deliberately no fallback between them: an account grant is access to
    /// the account's own cache, not to every project in it.
    pub fn allow(&self, target: &RequestTarget<'_>, action: &Action) -> bool {
        self.bucket(&target.scope)
            .allows(action, &target.identifier)
    }
}

#[cfg(test)]
mod tests {
    use std::sync::{Arc, Barrier};

    use serde_json::json;

    use super::*;
    use crate::auth::target::RequestTarget;

    fn target(scope: Scope, identifier: &str) -> RequestTarget<'_> {
        RequestTarget {
            scope,
            account: "acme".into(),
            namespace: None,
            identifier: identifier.into(),
        }
    }

    #[test]
    fn reads_the_grants_the_server_writes() {
        let grants = CacheGrants::from_body(&json!({
            "cache_grants": {
                "account": { "read": ["acme"], "write": [] },
                "project": { "read": ["acme/ios"], "write": ["acme/ios"] },
            }
        }));

        assert_eq!(grants.account.read, vec!["acme"]);
        assert_eq!(grants.project.write, vec!["acme/ios"]);
    }

    // Absence from the grants is how an exhausted plan arrives, and on its own
    // it cannot be told apart from never having had access. The server names
    // the accounts it withheld so the two get different answers.
    #[test]
    fn names_an_account_withheld_for_payment() {
        for body in [
            json!({ "cache_grants": {}, "cache_payment_required": ["acme"] }),
            json!({ "projects": [], "payment_required": ["ACME"] }),
        ] {
            let grants = CacheGrants::from_body(&body);

            assert!(grants.payment_required_for(&target(Scope::Project, "acme/ios")));
            assert_eq!(
                grants.level(&target(Scope::Project, "acme/ios")),
                Access::PaymentRequired
            );
        }
    }

    // The server names these as a subset of the accounts withheld for payment,
    // so a node that does not read the list still answers with a payment
    // refusal, only a less specific one.
    #[test]
    fn names_an_account_withheld_for_a_failed_payment() {
        for body in [
            json!({
                "cache_grants": {},
                "cache_payment_required": ["acme"],
                "cache_payment_failed": ["acme"]
            }),
            json!({ "projects": [], "payment_required": ["ACME"], "payment_failed": ["ACME"] }),
        ] {
            let grants = CacheGrants::from_body(&body);

            assert!(grants.payment_required_for(&target(Scope::Project, "acme/ios")));
            assert_eq!(
                grants.level(&target(Scope::Project, "acme/ios")),
                Access::PaymentFailed
            );
        }
    }

    #[test]
    fn an_account_not_named_is_refused_rather_than_billed() {
        let grants = CacheGrants::from_body(&json!({
            "cache_grants": {},
            "cache_payment_required": ["someone-else"]
        }));

        assert!(!grants.payment_required_for(&target(Scope::Project, "acme/ios")));
        assert_eq!(
            grants.level(&target(Scope::Project, "acme/ios")),
            Access::Refused
        );
    }

    #[test]
    fn a_granted_account_is_never_billed() {
        let grants = CacheGrants::from_body(&json!({
            "cache_grants": { "project": { "read": ["acme/ios"], "write": [] } },
            "cache_payment_required": ["acme"]
        }));

        assert_eq!(
            grants.level(&target(Scope::Project, "acme/ios")),
            Access::Read
        );
    }

    #[test]
    fn absent_or_malformed_grants_grant_nothing() {
        for body in [
            json!({}),
            json!({ "cache_grants": null }),
            json!({ "cache_grants": { "project": 7 } }),
        ] {
            let grants = CacheGrants::from_body(&body);

            assert!(!grants.allow(&target(Scope::Project, "acme/ios"), &Action::Read));
            assert!(!grants.allow(&target(Scope::Account, "acme"), &Action::Read));
            assert_eq!(
                grants.level(&target(Scope::Project, "acme/ios")),
                Access::Refused
            );
        }
    }

    #[test]
    fn compares_handles_lowercased_and_drops_empty_ones() {
        let grants = CacheGrants::from_body(&json!({
            "cache_grants": { "project": { "read": ["ACME/iOS", "", "  "] } }
        }));

        assert_eq!(grants.project.read, vec!["acme/ios"]);
        assert!(grants.allow(&target(Scope::Project, "acme/ios"), &Action::Read));
    }

    #[test]
    fn lets_a_writer_read_without_being_granted_both() {
        let grants = CacheGrants::from_body(&json!({
            "cache_grants": { "project": { "write": ["acme/ios"] } }
        }));

        assert!(grants.allow(&target(Scope::Project, "acme/ios"), &Action::Read));
        assert!(grants.allow(&target(Scope::Project, "acme/ios"), &Action::Write));
    }

    #[test]
    fn only_an_absent_clean_flag_falls_back_to_write_access() {
        for (bucket, level) in [
            (json!({ "write": ["acme/ios"] }), Access::Clean),
            (
                json!({ "write": ["acme/ios"], "clean": null }),
                Access::Clean,
            ),
            (
                json!({ "write": ["acme/ios"], "clean": true }),
                Access::Clean,
            ),
            (
                json!({ "write": ["acme/ios"], "clean": false }),
                Access::ReadWrite,
            ),
            (
                json!({ "write": ["acme/ios"], "clean": "true" }),
                Access::ReadWrite,
            ),
            (json!({ "read": ["acme/ios"], "clean": true }), Access::Read),
        ] {
            let grants = CacheGrants::from_body(&json!({ "cache_grants": { "project": bucket } }));

            assert_eq!(grants.level(&target(Scope::Project, "acme/ios")), level);
        }
    }

    #[test]
    fn does_not_let_a_reader_write() {
        let grants = CacheGrants::from_body(&json!({
            "cache_grants": { "project": { "read": ["acme/ios"] } }
        }));

        assert!(!grants.allow(&target(Scope::Project, "acme/ios"), &Action::Write));
    }

    // The buckets answer different questions, so neither stands in for the
    // other: an account grant is the account's own cache, not its projects'.
    #[test]
    fn does_not_cross_between_the_account_and_project_buckets() {
        let account_only = CacheGrants::from_body(&json!({
            "cache_grants": { "account": { "write": ["acme"] } }
        }));
        assert!(!account_only.allow(&target(Scope::Project, "acme/ios"), &Action::Read));

        let project_only = CacheGrants::from_body(&json!({
            "cache_grants": { "project": { "write": ["acme/ios"] } }
        }));
        assert!(!project_only.allow(&target(Scope::Account, "acme"), &Action::Read));
    }

    // The level is the highest action the buckets name the target for, which
    // is the ordered form of the two `allow` rules above.
    #[test]
    fn the_level_is_the_highest_action_granted() {
        let grants = CacheGrants::from_body(&json!({
            "cache_grants": {
                "project": { "read": ["acme/web"], "write": ["acme/ios"], "clean": false }
            }
        }));

        assert_eq!(
            grants.level(&target(Scope::Project, "acme/ios")),
            Access::ReadWrite
        );
        assert_eq!(
            grants.level(&target(Scope::Project, "acme/web")),
            Access::Read
        );
        assert_eq!(
            grants.level(&target(Scope::Project, "acme/api")),
            Access::Refused
        );
    }

    #[test]
    #[ignore = "performance benchmark run manually"]
    fn normalized_payment_required_benchmark() {
        const WORKERS: usize = 8;
        const ITERATIONS_PER_WORKER: usize = 500_000;
        const SAMPLES: usize = 6;

        let grants = Arc::new(CacheGrants {
            payment_required: vec!["other".into(), "acme".into()],
            ..CacheGrants::default()
        });
        let account = Arc::<str>::from("acme");

        let measure = |reuse_normalized: bool| {
            let barrier = Arc::new(Barrier::new(WORKERS + 1));
            let started_at = std::thread::scope(|scope| {
                for _ in 0..WORKERS {
                    let barrier = barrier.clone();
                    let grants = grants.clone();
                    let account = account.clone();
                    scope.spawn(move || {
                        let target = RequestTarget {
                            scope: Scope::Project,
                            account: account.as_ref().into(),
                            namespace: Some("ios".into()),
                            identifier: "acme/ios".into(),
                        };
                        barrier.wait();
                        for _ in 0..ITERATIONS_PER_WORKER {
                            let found = if reuse_normalized {
                                grants.payment_required_for(std::hint::black_box(&target))
                            } else {
                                let account = std::hint::black_box(&target).account.to_lowercase();
                                grants
                                    .payment_required
                                    .iter()
                                    .any(|handle| handle == &account)
                            };
                            std::hint::black_box(found);
                        }
                    });
                }
                barrier.wait();
                std::time::Instant::now()
            });
            (WORKERS * ITERATIONS_PER_WORKER) as f64 / started_at.elapsed().as_secs_f64()
        };

        let mut baseline_rates = Vec::with_capacity(SAMPLES - 1);
        let mut candidate_rates = Vec::with_capacity(SAMPLES - 1);
        let mut speedups = Vec::with_capacity(SAMPLES - 1);
        for sample in 0..SAMPLES {
            let (baseline, candidate) = if sample % 2 == 0 {
                (measure(false), measure(true))
            } else {
                let candidate = measure(true);
                (measure(false), candidate)
            };
            if sample > 0 {
                baseline_rates.push(baseline);
                candidate_rates.push(candidate);
                speedups.push(candidate / baseline);
            }
        }
        baseline_rates.sort_by(f64::total_cmp);
        candidate_rates.sort_by(f64::total_cmp);
        speedups.sort_by(f64::total_cmp);
        let median = speedups.len() / 2;

        println!(
            "METRIC normalized_payment_required_baseline_per_second={:.3}",
            baseline_rates[median]
        );
        println!(
            "METRIC normalized_payment_required_candidate_per_second={:.3}",
            candidate_rates[median]
        );
        println!(
            "METRIC normalized_payment_required_speedup_ratio={:.6}",
            speedups[median]
        );
    }
}
