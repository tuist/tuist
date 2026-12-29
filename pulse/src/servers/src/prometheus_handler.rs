// Copyright 2023 Greptime Team
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// Modified by Tuist; see pulse/FORK.md.

//! prom supply the prometheus HTTP API Server compliance

use std::sync::Arc;
use std::time::{Duration, SystemTime};

use async_trait::async_trait;
use auth::PermissionTableTargets;
use catalog::CatalogManagerRef;
use common_query::Output;
use promql_parser::label::{MatchOp, Matcher};
use promql_parser::parser::{AtModifier, Expr as PromqlExpr};
use promql_parser::util::{ExprVisitor, walk_expr};
use query::parser::{PromQuery, QueryLanguageParser, QueryStatement};
use session::context::QueryContextRef;
use snafu::ResultExt;

use crate::error::{InvalidQuerySnafu, ParsePromQLSnafu, Result};

pub const PROMETHEUS_API_VERSION: &str = "v1";

const PROMQL_SCHEMA_MATCHERS: [&str; 2] = ["__database__", "__schema__"];

pub type PrometheusHandlerRef = Arc<dyn PrometheusHandler + Send + Sync>;

/// A Prometheus query paired with its parsed statement.
#[derive(Debug, Clone)]
pub struct ParsedPromQuery {
    query: PromQuery,
    statement: QueryStatement,
    requires_output_ordering: bool,
}

impl ParsedPromQuery {
    /// Parses a Prometheus query once for permission checking and execution.
    pub fn parse(query: PromQuery, query_ctx: &QueryContextRef) -> Result<Self> {
        let statement =
            QueryLanguageParser::parse_promql(&query, query_ctx).with_context(|_| {
                ParsePromQLSnafu {
                    query: query.clone(),
                }
            })?;
        Ok(Self {
            query,
            statement,
            requires_output_ordering: true,
        })
    }

    /// Returns the original query parameters.
    pub fn query(&self) -> &PromQuery {
        &self.query
    }

    /// Returns the parsed query statement.
    pub fn statement(&self) -> &QueryStatement {
        &self.statement
    }

    /// Returns whether the caller observes the query output in execution order.
    /// When it does not, the executor may drop the plan's output sort.
    pub fn requires_output_ordering(&self) -> bool {
        self.requires_output_ordering
    }

    /// Marks the output order as irrelevant to the caller.
    pub(crate) fn with_unordered_output(mut self) -> Self {
        self.requires_output_ordering = false;
        self
    }

    /// Returns the parsed PromQL expression.
    pub fn expr(&self) -> &PromqlExpr {
        let QueryStatement::Promql(eval_stmt, _) = &self.statement else {
            unreachable!("query is parsed from PromQL")
        };
        &eval_stmt.expr
    }

    pub(crate) fn update_expr(&mut self, update: impl FnOnce(&mut PromqlExpr)) {
        let QueryStatement::Promql(eval_stmt, _) = &mut self.statement else {
            unreachable!("query is parsed from PromQL")
        };
        update(&mut eval_stmt.expr);
        self.query.query = eval_stmt.expr.to_string();
    }

    /// Splits the parsed query into its original parameters and statement.
    pub fn into_parts(self) -> (PromQuery, QueryStatement) {
        (self.query, self.statement)
    }

    /// Tuist: a range query longer than `span` as consecutive queries over at
    /// most `span` each, or `None` when it is shorter or cannot be split.
    ///
    /// A range query evaluates each step independently, so pieces evaluating
    /// the same step timestamps return the same samples, while each reads
    /// only its own span of data (plus lookback and ranges). `@ start()` and
    /// `@ end()` refer to the whole query's range, so queries using them, and
    /// wrapped (aliased, explained) ones, are not split.
    pub(crate) fn split_by_time(&self, span: Duration) -> Option<Vec<ParsedPromQuery>> {
        let QueryStatement::Promql(eval_stmt, None) = &self.statement else {
            return None;
        };
        let step = eval_stmt.interval;
        let range = eval_stmt.end.duration_since(eval_stmt.start).ok()?;
        if step.is_zero() || range <= span || !splittable(&eval_stmt.expr) {
            return None;
        }
        // Each piece evaluates `steps` steps, starting on the query's own
        // grid, so it spans (steps - 1) * step <= span.
        let steps = u32::try_from(span.as_nanos() / step.as_nanos())
            .ok()?
            .max(1);
        let mut pieces = Vec::new();
        let mut start = eval_stmt.start;
        while start <= eval_stmt.end {
            let end = start
                .checked_add(step * (steps - 1))
                .map_or(eval_stmt.end, |end| end.min(eval_stmt.end));
            let mut piece = self.clone();
            piece.query.start = unix_seconds(start);
            piece.query.end = unix_seconds(end);
            if let QueryStatement::Promql(stmt, _) = &mut piece.statement {
                stmt.start = start;
                stmt.end = end;
            }
            pieces.push(piece);
            match start.checked_add(step * steps) {
                Some(next) => start = next,
                None => break,
            }
        }
        Some(pieces)
    }
}

/// Whether evaluating `expr` over part of a range returns the same samples
/// as over the whole range (see [`ParsedPromQuery::split_by_time`]).
fn splittable(expr: &PromqlExpr) -> bool {
    struct Visitor(bool);

    impl ExprVisitor for Visitor {
        type Error = ();

        fn pre_visit(&mut self, expr: &PromqlExpr) -> std::result::Result<bool, ()> {
            let whole_range = |at: &Option<AtModifier>| {
                matches!(at, Some(AtModifier::Start) | Some(AtModifier::End))
            };
            self.0 &= match expr {
                PromqlExpr::VectorSelector(selector) => !whole_range(&selector.at),
                PromqlExpr::MatrixSelector(selector) => !whole_range(&selector.vs.at),
                PromqlExpr::Subquery(subquery) => !whole_range(&subquery.at),
                PromqlExpr::Extension(_) => false,
                _ => true,
            };
            Ok(self.0)
        }
    }

    let mut visitor = Visitor(true);
    let _ = walk_expr(&mut visitor, expr);
    visitor.0
}

/// A timestamp as the fractional Unix seconds range queries accept.
fn unix_seconds(time: SystemTime) -> String {
    let since = time
        .duration_since(SystemTime::UNIX_EPOCH)
        .unwrap_or_default();
    format!("{}.{:03}", since.as_secs(), since.subsec_millis())
}

/// Resolves the optional schema selector shared by Prometheus query paths.
///
/// Like the PromQL planner, the last equality matcher selects the schema.
pub fn resolve_schema_from_matchers(matchers: &[Matcher]) -> Result<Option<String>> {
    let mut schema = None;
    for matcher in matchers
        .iter()
        .filter(|matcher| PROMQL_SCHEMA_MATCHERS.contains(&matcher.name.as_str()))
    {
        if matcher.op != MatchOp::Equal || matcher.value.is_empty() {
            return Err(InvalidQuerySnafu {
                reason: format!(
                    "expected a non-empty equality matcher for '{}'",
                    matcher.name
                ),
            }
            .build());
        }
        schema = Some(matcher.value.clone());
    }
    Ok(schema)
}

#[async_trait]
pub trait PrometheusHandler {
    async fn do_query(&self, query: &PromQuery, query_ctx: QueryContextRef) -> Result<Output>;

    /// Executes a query whose statement has already been parsed.
    async fn do_query_parsed(
        &self,
        query: ParsedPromQuery,
        query_ctx: QueryContextRef,
    ) -> Result<Output> {
        self.do_query(query.query(), query_ctx).await
    }

    /// Checks access to every table referenced by a batch of PromQL queries.
    ///
    /// An empty batch still checks the operation privilege.
    async fn check_query_permission(
        &self,
        queries: &[PromQuery],
        query_ctx: &QueryContextRef,
    ) -> Result<()>;

    /// Checks access without parsing the queries again.
    async fn check_query_permission_parsed(
        &self,
        queries: &[ParsedPromQuery],
        query_ctx: &QueryContextRef,
    ) -> Result<()> {
        let queries = queries
            .iter()
            .map(|query| query.query().clone())
            .collect::<Vec<_>>();
        self.check_query_permission(&queries, query_ctx).await
    }

    /// Checks access to targets resolved by Prometheus metadata APIs.
    async fn check_query_target_permission(
        &self,
        targets: PermissionTableTargets,
        query_ctx: &QueryContextRef,
    ) -> Result<()>;

    /// Removes inaccessible metric names from logical-table metadata enumeration results.
    async fn filter_metadata_metric_names(
        &self,
        metric_names: Vec<String>,
        schema: &str,
        query_ctx: &QueryContextRef,
    ) -> Result<Vec<String>>;

    /// Query metric table names by the `__name__` matchers.
    async fn query_metric_names(
        &self,
        matchers: Vec<Matcher>,
        schema: &str,
        ctx: &QueryContextRef,
    ) -> Result<Vec<String>>;

    /// Query metric table names that carry data matching `matchers` in the time
    /// range. `matchers` must hold only ordinary label matchers: `__name__`
    /// names a table and the database and field matchers name no column, so the
    /// caller resolves all three before calling.
    ///
    /// Only metric engine tables are covered.
    async fn query_metric_names_by_labels(
        &self,
        matchers: Vec<Matcher>,
        schema: &str,
        start: SystemTime,
        end: SystemTime,
        ctx: &QueryContextRef,
    ) -> Result<Vec<String>>;

    async fn query_label_values(
        &self,
        metric: String,
        label_name: String,
        matchers: Vec<Matcher>,
        start: SystemTime,
        end: SystemTime,
        ctx: &QueryContextRef,
    ) -> Result<Vec<String>>;

    fn catalog_manager(&self) -> CatalogManagerRef;
}

#[cfg(test)]
mod tests {
    use super::*;

    // Tuist: the pieces of split range queries, as (start, end) seconds.
    fn split(query: &str, start: &str, end: &str, step: &str) -> Option<Vec<(u64, u64)>> {
        let query = ParsedPromQuery::parse(
            PromQuery {
                query: query.to_string(),
                start: start.to_string(),
                end: end.to_string(),
                step: step.to_string(),
                ..Default::default()
            },
            &session::context::QueryContext::arc(),
        )
        .unwrap();
        let seconds = |time: SystemTime| {
            time.duration_since(SystemTime::UNIX_EPOCH)
                .unwrap()
                .as_secs()
        };
        query
            .split_by_time(Duration::from_secs(86_400))
            .map(|pieces| {
                pieces
                    .into_iter()
                    .map(|piece| {
                        let QueryStatement::Promql(stmt, _) = piece.statement() else {
                            unreachable!()
                        };
                        // The parameters say the same as the statement.
                        assert_eq!(piece.query().start, format!("{}.000", seconds(stmt.start)));
                        (seconds(stmt.start), seconds(stmt.end))
                    })
                    .collect()
            })
    }

    #[test]
    fn test_split_by_time() {
        // Three days at 300 s steps evaluate 0, 300, ..., 259_200: 865 steps,
        // 288 a day (0 to 86_100), the last alone.
        assert_eq!(
            Some(vec![
                (0, 86_100),
                (86_400, 172_500),
                (172_800, 258_900),
                (259_200, 259_200)
            ]),
            split("up", "0", "259200", "300")
        );
        // Steps that do not divide a day: 12 steps of 7_000 s (77_000 s) a
        // piece, from 100; the last piece ends at the query's own end.
        assert_eq!(
            Some(vec![(100, 77_100), (84_100, 161_100), (168_100, 200_000)]),
            split("up", "100", "200000", "7000")
        );
        // A day or less runs whole.
        assert_eq!(None, split("up", "0", "86400", "300"));
        // `@ start()` and `@ end()` refer to the whole range; a fixed `@` does not.
        assert_eq!(None, split("up @ start()", "0", "259200", "300"));
        assert_eq!(None, split("rate(up[5m] @ end())", "0", "259200", "300"));
        assert_eq!(
            None,
            split("max_over_time(up[1h:5m] @ end())", "0", "259200", "300")
        );
        assert_eq!(4, split("up @ 100", "0", "259200", "300").unwrap().len());
    }

    #[test]
    fn test_resolve_schema_from_matchers() {
        assert_eq!(resolve_schema_from_matchers(&[]).unwrap(), None);

        for label in ["__database__", "__schema__"] {
            let matchers = [Matcher::new(MatchOp::Equal, label, "private")];
            assert_eq!(
                resolve_schema_from_matchers(&matchers).unwrap(),
                Some("private".to_string())
            );
        }

        let matchers = [Matcher::new(MatchOp::Equal, "x_pulse_database", "private")];
        assert_eq!(resolve_schema_from_matchers(&matchers).unwrap(), None);

        let matchers = [
            Matcher::new(MatchOp::Equal, "__database__", "private"),
            Matcher::new(MatchOp::Equal, "__schema__", "public"),
        ];
        assert_eq!(
            resolve_schema_from_matchers(&matchers).unwrap(),
            Some("public".to_string())
        );
    }

    #[test]
    fn test_resolve_schema_from_matchers_rejects_unsafe_matchers() {
        assert!(
            resolve_schema_from_matchers(&[Matcher::new(
                MatchOp::NotEqual,
                "__database__",
                "private",
            )])
            .is_err()
        );
        assert!(
            resolve_schema_from_matchers(&[Matcher::new(MatchOp::Equal, "__database__", "",)])
                .is_err()
        );
    }
}
