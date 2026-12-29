//! Ring A, end to end in one process: two or three nodes on real internal
//! listeners, membership views set by hand, the coordinator opening the
//! links the roles ask for. Covers A-9, A-10, A-14 and the shape of B-1.

use std::time::Duration;

use axum::http;
use tokio::net::TcpListener;
use tower::ServiceExt;

use crate::{
    artifact::producer::ArtifactProducer,
    http::internal_router,
    state::SharedState,
    sync::{
        coordinator::{LinkFrontier, LinkKind, LinkPhase},
        roles::PeerView,
    },
    test_support::{TestContext, test_context},
    utils::artifact_storage_id,
};

struct Node {
    context: TestContext,
    url: String,
    region: &'static str,
    _server: tokio::task::JoinHandle<()>,
}

impl Node {
    fn state(&self) -> &SharedState {
        &self.context.state
    }

    fn view(&self) -> PeerView {
        PeerView {
            private_healthy: true,
            topology: None,
            url: self.url.clone(),
            region: self.region.to_owned(),
            serving: true,
            draining: false,
        }
    }

    /// What the membership loop would have stored: the other nodes' status.
    fn see(&self, peers: &[&Node]) {
        let views: Vec<PeerView> = peers.iter().map(|peer| peer.view()).collect();
        self.state().apply_peer_views(views);
        self.state().sync.evaluate(self.state());
    }

    async fn write(&self, key: &str, body: &[u8]) -> String {
        self.state()
            .store
            .persist_inline_artifact_from_bytes(
                ArtifactProducer::Xcode,
                "ios",
                key,
                "application/octet-stream",
                body,
            )
            .await
            .expect("write should persist");
        artifact_storage_id(ArtifactProducer::Xcode, "test-tenant", "ios", key)
    }

    fn has(&self, artifact_id: &str) -> bool {
        self.state()
            .store
            .manifest(artifact_id)
            .expect("manifest read")
            .is_some()
    }

    async fn wait_for(&self, artifact_id: &str) {
        for _ in 0..600 {
            if self.has(artifact_id) {
                return;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        panic!("{} never received {artifact_id}", self.url);
    }
}

async fn node(region: &'static str, tune: impl FnOnce(&mut crate::config::Config)) -> Node {
    let listener = TcpListener::bind("127.0.0.1:0")
        .await
        .expect("bind test listener");
    let url = format!("http://{}", listener.local_addr().expect("address"));
    let node_url = url.clone();
    let context = test_context(move |config| {
        config.node_url = node_url;
        config.region = region.to_owned();
        config.sync_long_poll_secs = 1;
        config.sync_region_settle_ms = 100;
        config.peers = Vec::new();
        tune(config);
    })
    .await;
    context
        .state
        .store
        .run_backfill_index_build()
        .expect("index build");
    // The view a node publishes about itself says `serving`; the gateway
    // rule ranks a joining node behind a serving one, so without this two
    // nodes of a region each elect the other and neither takes the role.
    context.state.runtime.mark_serving();
    let app = internal_router(context.state.clone());
    let server = tokio::spawn(async move {
        axum::serve(listener, app).await.expect("test server");
    });
    Node {
        context,
        url,
        region,
        _server: server,
    }
}

// A-9 (the cursor advances page by page), B-1 (write on one replica, read
// on the other), and the bootstrap: records written before the link opened
// arrive through the backward pass, records after it through the feed.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn siblings_converge_through_the_backward_pass_and_the_feed() {
    let a = node("local", |_| {}).await;
    let b = node("local", |_| {}).await;
    let before = a.write("before-link", b"1").await;

    a.see(&[&b]);
    b.see(&[&a]);
    b.wait_for(&before).await;

    let after = a.write("after-link", b"2").await;
    b.wait_for(&after).await;
    let reverse = b.write("from-b", b"3").await;
    a.wait_for(&reverse).await;

    for node in [&a, &b] {
        let links = node.state().sync.link_statuses();
        assert_eq!(links.len(), 1, "{}: one replica link", node.url);
        assert_eq!(links[0].kind, LinkKind::Replica);
        assert!(links[0].settled, "{}: bootstrap settled", node.url);
        assert_eq!(links[0].phase, LinkPhase::Forward);
        assert!(
            node.state().sync.bootstrap_settled(),
            "{}: readiness term holds",
            node.url
        );
        assert!(
            node.state().store.sync_feed().enabled(),
            "{}: the sibling asked, so the feed is on",
            node.url
        );
    }
    // The echo rule end to end: b's copy of a's write earned no row on b.
    let b_rows = b.state().store.sync_feed_page(0, 100).expect("page");
    assert_eq!(
        b_rows
            .iter()
            .map(|row| row.record_id.as_str())
            .collect::<Vec<_>>(),
        vec![reverse.as_str()],
        "only b's own write is in b's feed"
    );
}

// Membership keeps ticking while a node drains, so a tick after the links
// were shut down must not open them again.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_membership_tick_after_shutdown_opens_no_link() {
    let a = node("local", |_| {}).await;
    let b = node("local", |_| {}).await;
    b.see(&[&a]);
    assert_eq!(b.state().sync.link_statuses().len(), 1);

    b.state().sync.shutdown();
    b.see(&[&a]);
    assert!(b.state().sync.link_statuses().is_empty());
}

// A-10: a sibling that fell off the feed re-bootstraps and misses nothing.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_sibling_that_fell_off_the_feed_rebootstraps_completely() {
    let a = node("local", |config| config.sync_feed_max_rows = 8).await;
    let b = node("local", |_| {}).await;
    a.see(&[&b]);
    b.see(&[&a]);
    let warm = a.write("warm", b"w").await;
    b.wait_for(&warm).await;
    // Warm bodies can be visible before bootstrap persists the feed cursor.
    // Disconnect only after the state required for a floor-410 is committed.
    tokio::time::timeout(Duration::from_secs(30), async {
        loop {
            let links = b.state().sync.link_statuses();
            if b.state()
                .store
                .sync_cursor(&a.url)
                .expect("persisted cursor")
                .is_some()
                && links.len() == 1
                && links[0].settled
                && links[0].phase == LinkPhase::Forward
            {
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .expect("bootstrap must persist its cursor before disconnect");

    // b loses sight of a: its link closes, its cursor stays persisted.
    b.see(&[]);
    assert!(b.state().sync.link_statuses().is_empty());
    let mut ids = Vec::new();
    for index in 0..20 {
        ids.push(a.write(&format!("while-away-{index}"), b"x").await);
    }
    assert!(
        a.state().store.sync_feed().floor() > 0,
        "the cap dropped the oldest rows while b was away"
    );

    b.see(&[&a]);
    for id in &ids {
        b.wait_for(id).await;
    }
    let metrics = b.state().metrics.render();
    assert!(
        metrics.contains("kura_sync_forward_fell_behind_total_total{reason=\"floor\"} 1"),
        "b recorded the 410: {metrics}"
    );
    let late = a.write("after-recovery", b"y").await;
    b.wait_for(&late).await;
}

// B-5 in one process: two regions of one, both gateways, converge through
// the ascending region read; the watermark follows the origin's records.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn regions_of_one_converge_through_the_ascending_read() {
    let us = node("us", |_| {}).await;
    let eu = node("eu", |_| {}).await;
    let early = eu.write("eu-early", b"e").await;

    us.see(&[&eu]);
    eu.see(&[&us]);
    assert!(us.state().sync.own_gateway());
    assert!(eu.state().sync.own_gateway());
    us.wait_for(&early).await;

    let late = eu.write("eu-late", b"l").await;
    us.wait_for(&late).await;
    let from_us = us.write("us-write", b"u").await;
    eu.wait_for(&from_us).await;

    let links = us.state().sync.link_statuses();
    assert_eq!(links.len(), 1);
    assert_eq!(links[0].kind, LinkKind::Region);
    assert_eq!(links[0].region, "eu");
    assert!(links[0].settled);
    let late_version = us
        .state()
        .store
        .manifest(&late)
        .expect("read")
        .expect("present")
        .version_ms;
    // The forward read advanced eu's watermark to the newest eu record it
    // consumed; a us record never moves it.
    for _ in 0..100 {
        if us.state().store.sync_watermark("eu").expect("read") >= Some(late_version) {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert!(us.state().store.sync_watermark("eu").expect("read") >= Some(late_version));
    assert_eq!(
        us.state()
            .store
            .manifest(&late)
            .expect("read")
            .expect("present")
            .origin_region
            .as_deref(),
        Some("eu"),
        "the origin travels with the body"
    );
    // Records that arrived cross-region earn feed rows on the receiver.
    assert!(
        us.state().store.sync_feed().head() == 0,
        "no sibling asked, so no rows yet"
    );
}

// A-28: three nodes, two regions. The gateway serves the remote's ascending
// read only up to what its sibling link has delivered, so a record that
// link could still be carrying cannot be stepped over. The withheld entry's
// own recovery through the cursor is asserted at the endpoint level in
// `sync::tests`; here the link's frontier is real and moves on its own.
#[tokio::test(flavor = "multi_thread", worker_threads = 6)]
async fn a_gateway_lists_a_region_read_only_up_to_its_replica_link_frontier() {
    let one = node("local", |_| {}).await;
    let two = node("local", |_| {}).await;
    let remote = node("eu", |_| {}).await;
    one.see(&[&two, &remote]);
    two.see(&[&one, &remote]);
    remote.see(&[&one, &two]);
    let (gateway, writer) = if one.state().sync.own_gateway() {
        (&one, &two)
    } else {
        (&two, &one)
    };
    assert!(gateway.state().sync.own_gateway());
    assert!(!writer.state().sync.own_gateway());
    assert!(remote.state().sync.own_gateway());
    assert_eq!(
        remote
            .state()
            .sync
            .link_statuses()
            .iter()
            .map(|status| status.peer.as_str())
            .collect::<Vec<_>>(),
        vec![gateway.url.as_str()],
        "the remote reads the region through its gateway"
    );

    // End to end: writer -> gateway over the feed -> remote over the
    // ascending read, which is only possible once the gateway's link
    // frontier has passed the record's version.
    let warm = writer.write("warm", b"w").await;
    remote.wait_for(&warm).await;
    let replica_frontier = || {
        gateway
            .state()
            .sync
            .link_statuses()
            .into_iter()
            .find(|status| status.kind == LinkKind::Replica)
            .expect("the gateway keeps a replica link")
            .frontier
            .reported_ms()
            .unwrap_or_default()
    };
    let warm_version = gateway
        .state()
        .store
        .manifest(&warm)
        .expect("read")
        .expect("present")
        .version_ms;
    assert!(
        replica_frontier() > warm_version,
        "the link frontier passed the record it delivered"
    );

    // Hold the frontier at a record's own version: the bound sits one
    // millisecond below it, and the gateway lists nothing that far up.
    let held = gateway.write("held", b"h").await;
    let held_version = gateway
        .state()
        .store
        .manifest(&held)
        .expect("read")
        .expect("present")
        .version_ms;
    gateway
        .state()
        .sync
        .set_replica_link_frontier(&writer.url, held_version);
    assert_eq!(
        gateway.state().sync.listing_bound(gateway.state()),
        held_version - 1
    );
    assert!(
        !ascending_lists(gateway, warm_version, &held).await,
        "an entry at the replica link's frontier is withheld"
    );

    // The link refreshes its frontier on its own, and the record follows.
    // Both terms of the served ceiling have to pass it: the coordinator's
    // bound — this node's own feed frontier as well as the link's — and the
    // settle window the endpoint applies on top.
    let settle = gateway.state().config.sync_region_settle_ms;
    for _ in 0..200 {
        let bound = gateway.state().sync.listing_bound(gateway.state());
        if bound >= held_version && crate::utils::now_ms().saturating_sub(settle) >= held_version {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert!(replica_frontier() > held_version, "the frontier moved on");
    assert!(ascending_lists(gateway, warm_version, &held).await);
    remote.wait_for(&held).await;
}

/// Whether the node's ascending region listing shows `artifact_id`.
async fn ascending_lists(node: &Node, from_version_ms: u64, artifact_id: &str) -> bool {
    let response = crate::http::internal_router(node.state().clone())
        .oneshot(
            tokio::task::block_in_place(|| {
                http::Request::builder()
                    .uri(format!(
                        "/_internal/backfill/entries?order=asc&origin_region=local&limit=100&from_version_ms={from_version_ms}"
                    ))
                    .body(axum::body::Body::empty())
            })
            .expect("request"),
        )
        .await
        .expect("route");
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .expect("body");
    let page: serde_json::Value = serde_json::from_slice(&bytes).expect("json");
    page["entries"]
        .as_array()
        .expect("entries")
        .iter()
        .any(|entry| entry["record_id"].as_str() == Some(artifact_id))
}

// A-29b: a gap at the sibling's feed head — seqs whose allocation was
// aborted before staging — leaves the link caught up, so its frontier keeps
// moving and this node's own later writes stay listable (D-26). Without it
// the link reads "behind" on every empty page and its frontier freezes
// until the sibling's next write, which on a quiet sibling is never.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_gap_at_the_siblings_feed_head_does_not_freeze_the_link_frontier() {
    let a = node("local", |_| {}).await;
    let b = node("local", |_| {}).await;
    a.see(&[&b]);
    b.see(&[&a]);
    let warm = a.write("warm", b"w").await;
    b.wait_for(&warm).await;

    // Two allocations on a that never stage a row: a's contiguous head
    // passes them, and no row will ever fill their seqs.
    let gap = {
        let feed = a.state().store.sync_feed();
        (feed.allocate(), feed.allocate())
    };
    let head_before = a.state().store.sync_feed().head();
    drop(gap);
    assert_eq!(
        a.state().store.sync_feed().head(),
        head_before + 2,
        "the aborted seqs are a gap the head passed"
    );

    // b's own write is younger than anything the link had reported when the
    // gap opened, so it is listable only once the link's frontier moves on.
    tokio::time::sleep(Duration::from_millis(200)).await;
    let own = b.write("own", b"o").await;
    let own_version = b
        .state()
        .store
        .manifest(&own)
        .expect("read")
        .expect("present")
        .version_ms;
    for _ in 0..200 {
        if b.state().sync.listing_bound(b.state()) >= own_version {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert!(
        b.state().sync.listing_bound(b.state()) >= own_version,
        "the link frontier moved past b's own write over the gap"
    );
    let link = b
        .state()
        .sync
        .link_statuses()
        .into_iter()
        .find(|status| status.kind == LinkKind::Replica)
        .expect("b keeps a replica link");
    assert_eq!(link.lag_entries, 0, "the gap is not lag");
    assert!(
        link.frontier
            .reported_ms()
            .is_some_and(|ms| ms > own_version)
    );
}

// A-29c: a link that spent its bootstrap failure budget is settled but
// delivers nothing, so it stops bounding the serving listing (D-25). While
// it is still within the budget it bounds everything, and the bound-lag
// gauge saturates rather than reporting the epoch.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_link_that_gave_up_its_bootstrap_stops_bounding_the_listing() {
    let a = node("local", |_| {}).await;
    let ghost = PeerView {
        private_healthy: true,
        topology: None,
        url: "http://127.0.0.1:1".to_owned(),
        region: "local".to_owned(),
        serving: true,
        draining: false,
    };
    let evaluate = |views: Vec<PeerView>| {
        a.state().apply_peer_views(views);
        a.state().sync.evaluate(a.state());
    };
    async fn failures_reach(a: &Node, peer: &str, target: u32) {
        for _ in 0..600 {
            if a.state().sync.bootstrap_failures(peer) >= target {
                return;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        panic!("{peer} never reached {target} bootstrap failures");
    }

    evaluate(vec![ghost.clone()]);
    assert_eq!(
        a.state().sync.listing_bound(a.state()),
        0,
        "a link that has yet to report bounds everything"
    );
    assert!(
        a.state()
            .metrics
            .render()
            .contains("kura_region_listing_bound_lag_seconds 86400"),
        "the held listing reports the gauge's ceiling, not the epoch"
    );

    // Spend the budget: a respawned link retries at once, so the count is
    // charged without waiting out the pass backoff (D-23).
    for attempt in 1..=crate::constants::BACKFILL_INITIAL_CYCLE_FAILURE_BUDGET {
        failures_reach(&a, &ghost.url, attempt).await;
        evaluate(Vec::new());
        evaluate(vec![ghost.clone()]);
    }
    failures_reach(
        &a,
        &ghost.url,
        crate::constants::BACKFILL_INITIAL_CYCLE_FAILURE_BUDGET + 1,
    )
    .await;

    for _ in 0..200 {
        if a.state().sync.link_statuses()[0].frontier == LinkFrontier::Abandoned {
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    let link = a.state().sync.link_statuses().remove(0);
    assert!(link.settled, "the budget is spent: ready but cold");
    assert_eq!(link.frontier, LinkFrontier::Abandoned);
    assert!(
        a.state().sync.bootstrap_settled(),
        "readiness no longer waits on it"
    );

    let bound = a.state().sync.listing_bound(a.state());
    let settle = a.state().config.sync_region_settle_ms;
    let expected = crate::utils::now_ms() - settle;
    assert!(
        bound > 0 && expected.saturating_sub(bound) < 5_000,
        "an abandoned link bounds nothing: bound {bound} should track {expected}"
    );
    a.state().sync.evaluate(a.state());
    assert!(
        a.state()
            .metrics
            .render()
            .contains("kura_region_listing_bound_lag_seconds 0"),
        "the gauge follows the freed bound"
    );

    // A later successful bootstrap reports a frontier (`replica::run`'s
    // bootstrap arm), and the link bounds the listing again.
    let frontier_ms = crate::utils::now_ms() - 60_000;
    a.state()
        .sync
        .set_replica_link_frontier(&ghost.url, frontier_ms);
    assert_eq!(
        a.state().sync.listing_bound(a.state()),
        frontier_ms - 1,
        "a re-bootstrapped link bounds with its snapshot frontier again"
    );
}

// A-27: a sibling that flaps through the membership view keeps charging the
// same bootstrap budget, so readiness cannot be held open by a peer that
// reappears faster than the budget expires.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_flapping_sibling_keeps_its_bootstrap_budget_across_respawns() {
    let a = node("local", |_| {}).await;
    let ghost = PeerView {
        private_healthy: true,
        topology: None,
        url: "http://127.0.0.1:1".to_owned(),
        region: "local".to_owned(),
        serving: true,
        draining: false,
    };
    async fn failures_reach(a: &Node, peer: &str, target: u32) -> u32 {
        for _ in 0..200 {
            let count = a.state().sync.bootstrap_failures(peer);
            if count >= target {
                return count;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        panic!("{peer} never reached {target} bootstrap failures");
    }

    a.state().apply_peer_views(vec![ghost.clone()]);
    a.state().sync.evaluate(a.state());
    assert_eq!(failures_reach(&a, &ghost.url, 1).await, 1);
    assert!(
        !a.state().sync.bootstrap_settled(),
        "one failure is within the budget"
    );

    // The sibling drops out of the view (link cancelled) and returns (link
    // respawned): the count continues instead of restarting at one.
    a.state().apply_peer_views(Vec::new());
    a.state().sync.evaluate(a.state());
    assert!(a.state().sync.link_statuses().is_empty());
    a.state().apply_peer_views(vec![ghost.clone()]);
    a.state().sync.evaluate(a.state());
    assert_eq!(failures_reach(&a, &ghost.url, 2).await, 2);
}

async fn age_into_old_segment(node: &Node, artifact_id: &str) -> String {
    let segment = node
        .state()
        .store
        .manifest(artifact_id)
        .expect("manifest read")
        .expect("artifact present")
        .segment_id
        .expect("segment-backed artifact");
    node.state()
        .store
        .install_segment_state_for_testing(crate::segment::state::SegmentState {
            old: vec![crate::segment::reference::SegmentReference::new(
                segment.clone(),
                1,
            )],
            current: Vec::new(),
            new: vec![crate::segment::reference::SegmentReference::new(
                "fresh-segment".into(),
                2,
            )],
        })
        .await
        .expect("ring state should install");
    segment
}

// A client read that keeps an aging record alive on one replica tells its
// sibling, which keeps its own copy alive instead of evicting it first.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_promotion_on_one_sibling_keeps_the_other_copy_alive() {
    let a = node("local", |_| {}).await;
    let b = node("local", |_| {}).await;
    a.see(&[&b]);
    b.see(&[&a]);
    a.state()
        .store
        .persist_artifact_from_bytes(
            ArtifactProducer::Xcode,
            "ios",
            "hot",
            "application/octet-stream",
            &vec![7; 64 * 1024],
        )
        .await
        .expect("write should persist");
    let hot = artifact_storage_id(ArtifactProducer::Xcode, "test-tenant", "ios", "hot");
    b.wait_for(&hot).await;
    age_into_old_segment(&a, &hot).await;
    let b_segment = age_into_old_segment(&b, &hot).await;

    a.state()
        .store
        .fetch_artifact(ArtifactProducer::Xcode, "ios", "hot")
        .await
        .expect("serving read")
        .expect("artifact present");

    tokio::time::timeout(Duration::from_secs(30), async {
        while b.state().store.pending_promotion(&hot) != Some(crate::store::RefreshTrigger::Sibling)
        {
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    })
    .await
    .expect("b queues its own copy from a's hint");
    assert_eq!(
        b.state()
            .store
            .manifest(&hot)
            .expect("manifest read")
            .and_then(|manifest| manifest.segment_id),
        Some(b_segment),
        "the hint carries no body; b promotes from its own segment"
    );
}
