use std::{
    net::{Ipv4Addr, SocketAddr},
    sync::Arc,
    time::Duration,
};

use axum::response::IntoResponse;
use axum_server::Handle;
use hyper_util::{
    rt::{TokioExecutor, TokioTimer},
    server::conn::auto::Builder as HttpBuilder,
};
use tokio::sync::{oneshot, watch};
use tokio::{
    task::JoinHandle,
    time::{Instant, sleep},
};
use tower::ServiceExt;
use tracing::{Instrument, info, warn};

use crate::reapi::SnapshotCacheExt;
use crate::{
    accelerated_file_serving,
    analytics::Analytics,
    auth::AuthEngine,
    bandwidth::BandwidthLimiter,
    bazel_test_artifacts::BazelTestArtifactDelivery,
    config::Config,
    http,
    io::IoController,
    memory::{MemoryController, MemoryPressure},
    metrics::Metrics,
    node_location::resolve_node_location,
    peer_tls::{build_internal_rustls_config, build_public_rustls_config},
    reapi,
    replication::{spawn_membership_task, spawn_supervised},
    runtime::{DataDirLock, RuntimeState},
    startup::{Bootstrap, Phase, RecoveryError},
    state::{AppState, ReadinessState, SharedState},
    store::Store,
    telemetry::{init_tracing, log_context_span},
    usage::Usage,
    utils::directory_size_bytes,
};

// Bound request and header state per connection independently of the response
// memory pools. Additional cache traffic can use another connection.
const HTTP2_MAX_CONCURRENT_STREAMS: u32 = 128;
// The co-hosted listener carries large Bazel REAPI uploads, so it advertises a
// 4 MiB stream window (a single ByteStream write is otherwise capped at
// ~window/RTT) over a 16 MiB connection window sized for several concurrent
// streams.
const HTTP2_STREAM_WINDOW_BYTES: u32 = 4 * 1024 * 1024;
const HTTP2_CONNECTION_WINDOW_BYTES: u32 = 16 * 1024 * 1024;
const HTTP2_MAX_FRAME_SIZE: u32 = 64 * 1024;
const HTTP_MAX_SEND_BUFFER_BYTES: usize = crate::constants::RESPONSE_STREAM_SEND_BUFFER_BYTES;
const HTTP2_KEEP_ALIVE_INTERVAL: Duration = Duration::from_secs(30);
const HTTP2_KEEP_ALIVE_TIMEOUT: Duration = Duration::from_secs(20);
const MEMORY_SAMPLE_INTERVAL: Duration = Duration::from_millis(200);
// The kubelet writes memory.min/memory.low once at container creation, so this
// gauge only has to notice a change across a kubelet restart or upgrade. It
// rides the pressure loop rather than owning one, and samples far slower than
// it: two sysfs reads five times a second would add I/O to the loop the
// watchdog supervises for a value scraped every 15-60s.
const MEMORY_PROTECTION_SAMPLE_INTERVAL: Duration = Duration::from_secs(60);
#[cfg(target_os = "linux")]
const INITIAL_MEMORY_SAMPLE_ATTEMPTS: u8 = 5;

#[derive(Clone, Copy, Debug)]
struct ShutdownBudget {
    deadline: Instant,
}

impl ShutdownBudget {
    fn new(duration: Duration) -> Self {
        Self {
            deadline: Instant::now() + duration,
        }
    }

    fn remaining(self) -> Duration {
        self.deadline.saturating_duration_since(Instant::now())
    }
}

/// A node that stopped serving but whose background tasks may still be
/// writing. It keeps the store and its writer lock until they have stopped.
pub struct StoppedNode {
    state: SharedState,
}

impl std::fmt::Debug for StoppedNode {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("StoppedNode")
            .finish_non_exhaustive()
    }
}

impl StoppedNode {
    /// Stops the runtime, then renews the clean-shutdown stamp over whatever
    /// the last tasks wrote. Dropping the runtime cancels its tasks and waits
    /// for the blocking ones, so afterwards only queued commits can write.
    pub fn finish(self, runtime: tokio::runtime::Runtime) {
        drop(runtime);
        self.state.store.wait_for_queued_commits();
        if let Err(error) = self
            .state
            .store
            .stamp_backfill_maintained_seq_clean_shutdown()
        {
            warn!("failed to renew backfill clean-shutdown stamp: {error}");
        }
    }
}

/// Serves until shutdown. Returns no node when shutdown interrupted startup.
pub async fn run() -> Result<Option<StoppedNode>, String> {
    let _diagnostics = crate::connectivity::start_from_env();
    let nofile_raise_error = raise_nofile_soft_to_hard().err();

    let enrollment = crate::enrollment::enroll_on_boot().await?;

    let config = Config::from_env().map_err(|error| format!("invalid configuration: {error}"))?;
    let node_location = resolve_node_location(
        config.node_country_override.as_deref(),
        config.node_subdivision_override.as_deref(),
        &config.region,
    );
    let telemetry = init_tracing(&config, &node_location);
    if let Some(error) = nofile_raise_error {
        warn!(
            event.name = "kura.runtime.file_descriptor_limit_raise_failed",
            error = %error,
            "failed to raise file descriptor soft limit"
        );
    }
    if let Some(enrollment) = enrollment.as_ref() {
        info!(
            event.name = "kura.enrollment.completed",
            kura.node_url = %enrollment.node_url,
            kura.tenant_id = %enrollment.tenant_id,
            kura.peer.count = enrollment.peers.len(),
            "node enrollment completed"
        );
    }
    let log_context = log_context_span(&config, &node_location);
    let result = run_with_config(config, node_location, enrollment)
        .instrument(log_context)
        .await;

    telemetry.shutdown();
    result
}

async fn run_with_config(
    config: Config,
    node_location: crate::node_location::NodeLocation,
    enrollment: Option<crate::enrollment::EnrollmentOutcome>,
) -> Result<Option<StoppedNode>, String> {
    let metrics = Metrics::new(config.region.clone(), config.tenant_id.clone());
    metrics.record_node_geo(&node_location);
    let runtime = RuntimeState::new();
    let mut bootstrap = Bootstrap::start(
        SocketAddr::from((Ipv4Addr::UNSPECIFIED, config.port)),
        metrics.clone(),
        runtime.clone(),
    )
    .await?;
    run_with_bootstrap(config, enrollment, metrics, runtime, &mut bootstrap).await
}

async fn run_with_bootstrap(
    config: Config,
    enrollment: Option<crate::enrollment::EnrollmentOutcome>,
    metrics: Metrics,
    runtime: Arc<RuntimeState>,
    bootstrap: &mut Bootstrap,
) -> Result<Option<StoppedNode>, String> {
    match initialize_and_serve(config, enrollment, metrics, runtime, bootstrap).await {
        Ok(stopped) => Ok(Some(stopped)),
        Err(RecoveryError::Interrupted) => {
            info!(
                event.name = "kura.startup.interrupted",
                "startup recovery stopped after a shutdown request"
            );
            Ok(None)
        }
        Err(RecoveryError::Failed(error)) => {
            bootstrap.recovery.set_phase(Phase::Failed);
            Err(error)
        }
    }
}

async fn initialize_and_serve(
    config: Config,
    enrollment: Option<crate::enrollment::EnrollmentOutcome>,
    metrics: Metrics,
    runtime: Arc<RuntimeState>,
    bootstrap: &mut Bootstrap,
) -> Result<StoppedNode, RecoveryError> {
    config
        .ensure_data_dir_for_lock()
        .await
        .map_err(|error| format!("failed to create data directory: {error}"))?;

    let data_dir_lock = DataDirLock::acquire(&config.data_dir).inspect_err(|_| {
        metrics.record_writer_lock_acquire_failure();
    })?;
    config
        .ensure_directories(&data_dir_lock)
        .await
        .map_err(|error| format!("failed to create directories: {error}"))?;
    let auth = AuthEngine::from_env(metrics.clone())
        .map_err(|error| format!("failed to initialize the authorization engine: {error}"))?;
    let usage = Usage::from_config(config.usage.as_ref(), &config.node_url, metrics.clone())
        .map_err(|error| format!("failed to initialize usage metering: {error}"))?;
    let io = IoController::new(
        metrics.clone(),
        config.file_descriptor_pool_size,
        Duration::from_millis(config.file_descriptor_acquire_timeout_ms),
        vec![config.tmp_dir.clone(), config.data_dir.clone()],
    )?;
    // Report the anon budget once tracing exists. Config parsing derives it, but
    // that runs before any subscriber does, and a budget that came out smaller
    // than the caches asked for is the difference between a node that serves and
    // one that is Ready and rejects everything.
    if let Some(fit) = config.anon_cache_fit {
        tracing::warn!(
            requested_bytes = fit.requested_bytes,
            fitted_bytes = fit.fitted_bytes,
            allowance_bytes = fit.allowance_bytes,
            memory_floor_bytes = config.memory_floor_bytes,
            "shrank the metadata-store, manifest and snapshot caches to fit the memory floor"
        );
    }
    let anon_admission_budget_bytes = config.anon_admission_budget_bytes();
    tracing::info!(
        memory_floor_bytes = config.memory_floor_bytes,
        memory_limit_bytes = config.memory_limit_bytes,
        anon_admission_budget_bytes,
        rocksdb_block_cache_bytes = config.rocksdb_block_cache_bytes,
        rocksdb_write_buffer_manager_bytes = config.rocksdb_write_buffer_manager_bytes,
        manifest_cache_max_bytes = config.manifest_cache_max_bytes,
        snapshot_cache_max_bytes = config.snapshot_cache_max_bytes,
        "resolved anonymous memory budget"
    );
    let memory = MemoryController::with_anon_budget(
        metrics.clone(),
        config.memory_limit_bytes,
        config.memory_soft_limit_bytes,
        config.memory_hard_limit_bytes,
        anon_admission_budget_bytes,
    );
    bootstrap.recovery.check_running()?;
    bootstrap.recovery.set_phase(Phase::OpeningStore);
    // Keep the writer lock with the blocking operation even if its waiter
    // is cancelled. A second process must never open a still-writing store.
    let (mut store, config, data_dir_lock) = tokio::task::spawn_blocking({
        let io = io.clone();
        let memory = memory.clone();
        let span = tracing::Span::current();
        move || {
            span.in_scope(|| {
                Store::open(&config, io, memory).map(|store| (store, config, data_dir_lock))
            })
        }
    })
    .await
    .map_err(|error| format!("store open task failed: {error}"))??;
    bootstrap.recovery.check_running()?;
    store.set_startup_recovery(bootstrap.recovery.clone());
    // Publish the analytics outbox depth once at startup. The column
    // family exists from this release forward but has no producer yet, so
    // the initial count is 0. Setting it here makes the gauge appear in
    // Prometheus scrape output from day one, so operators watching the
    // rollout of the follow-up producer PR see the metric go from 0 to a
    // non-zero value instead of the gauge appearing for the first time
    // under load.
    match store.analytics_outbox_entry_count() {
        Ok(count) => metrics.update_analytics_outbox_depth(count),
        Err(error) => tracing::warn!(%error, "failed to read analytics outbox depth at startup"),
    }
    let store = Arc::new(store);
    let analytics = Analytics::from_config(
        config.analytics.as_ref(),
        &config.node_url,
        metrics.clone(),
        Some(Arc::clone(&store)),
    )
    .map_err(|error| format!("failed to initialize analytics: {error}"))?;
    let bazel_test_artifacts = BazelTestArtifactDelivery::from_config(
        config.analytics.as_ref(),
        &config.node_url,
        store.clone(),
        memory.clone(),
        metrics.clone(),
    )
    .map_err(|error| format!("failed to initialize Bazel test-artifact delivery: {error}"))?;
    let tmp_staging_budget = store.tmp_staging_budget();
    bootstrap.recovery.set_phase(Phase::CleaningSegments);
    let swept = store
        .sweep_orphaned_segments()
        .await
        .map_err(|error| error.context("failed to sweep orphaned segments"))?;
    tracing::info!(swept, "removed orphaned segment files");
    #[cfg(test)]
    if let Some(gate) = tests::AFTER_CLEANUP.get() {
        gate.notified().await;
    }
    bootstrap.recovery.check_running()?;
    bootstrap.recovery.set_phase(Phase::Configuring);
    establish_initial_memory_baseline(&memory).await?;
    let peer_client_factory = crate::peer_tls::PeerClientFactory::from_config(&config)
        .await?
        .with_dial_policy(config.peer_dial_policy.clone(), metrics.clone());
    let client = peer_client_factory.build()?;
    let internal_tls = match &config.peer_tls {
        Some(peer_tls) => Some(build_internal_rustls_config(peer_tls).await?),
        None => None,
    };
    let replication_bandwidth_limiter = BandwidthLimiter::new(
        config.replication_bandwidth_limit_bytes_per_second,
        config.replication_public_latency_target_ms,
        runtime.clone(),
    )
    .map(Arc::new);

    let peer_staging_budget = crate::utils::TmpBudget::new(
        config
            .tmp_dir_max_bytes
            .min(memory.peer_staging_budget_bytes()),
    );
    let backfill_bodies_peer_slots = Arc::new(crate::state::BackfillBodiesPeerSlots::new(
        config.sync_peer_bodies_slots_per_peer,
        config.sync_peer_serving_max_inflight,
    ));
    let state = Arc::new(AppState {
        account_identity: arc_swap::ArcSwap::from_pointee(crate::state::AccountIdentity::new(
            config.tenant_id.clone(),
        )),
        config,
        _data_dir_lock: data_dir_lock,
        store,
        io,
        memory,
        snapshot_cache: Default::default(),
        metrics,
        runtime,
        auth,
        open_on_purpose: crate::auth::config::open_on_purpose(),
        analytics,
        bazel_test_artifacts,
        usage,
        client: arc_swap::ArcSwap::from_pointee(client),
        peer_client_factory,
        internal_tls,
        dynamic_peers: arc_swap::ArcSwap::from_pointee(Vec::new()),
        replication_bandwidth_limiter,
        readiness: tokio::sync::Mutex::new(ReadinessState::new(Instant::now())),
        tmp_staging_budget,
        peer_staging_budget,
        backfill_bodies_peer_slots,
        backfill_claims: crate::backfill::claims::ClaimSet::new(),
        peer_views: arc_swap::ArcSwap::from_pointee(Vec::new()),
        published_roles: arc_swap::ArcSwap::from_pointee(Vec::new()),
        sync: Arc::new(crate::sync::coordinator::SyncCoordinator::new()),
    });
    bootstrap.attach_state(&state);
    state.sync_runtime_metrics().await;
    let drain_completion_timeout = Duration::from_millis(state.config.drain_completion_timeout_ms);
    info!(
        event.name = "kura.request_observability.configured",
        kura.request_log.sample_rate = state.config.request_log_sample_rate,
        kura.slow_request.threshold_ms = state.config.slow_request_threshold_ms,
        kura.warning_log.interval_ms = state.config.warning_log_interval_ms,
        "request observability configured"
    );

    bootstrap.recovery.check_running()?;
    spawn_membership_task(state.clone());
    let usage_tasks = Usage::spawn_tasks(state.clone());
    // The analytics outbox forwarder drains the shared column family into
    // the server's webhook endpoints. In this release the pipeline is
    // empty because no producer routes through it yet, so the tasks idle
    // on the depth gauge; landing them ahead of the producer switch keeps
    // activation independent from the code change that starts filling
    // the outbox.
    crate::analytics_forwarder::spawn_tasks(&state);

    if let Some(registration) =
        crate::registration::RegistrationConfig::from_env(&state.config.node_url)
    {
        crate::registration::spawn(state.clone(), registration);
    }

    spawn_snapshot_task(state.clone());
    spawn_memory_pressure_tasks(state.clone());
    spawn_runtime_metrics_task(state.clone());
    spawn_multipart_janitor_task(state.clone());
    spawn_cache_reverse_refs_backfill_task(state.clone());
    spawn_action_cache_expiry_task(state.clone());
    spawn_backfill_index_task(state.clone());
    spawn_disk_usage_metrics_task(state.clone());
    spawn_segment_promotion_task(state.clone());
    spawn_supervised("segment_reclamation", state.clone(), |state| async move {
        state.store.run_segment_reclamation_worker().await;
    });
    spawn_supervised("index_budget", state.clone(), |state| async move {
        run_index_budget_worker(state).await;
    });
    spawn_supervised("relaxed_durability", state.clone(), |state| async move {
        state.store.run_relaxed_durability_worker().await;
    });

    // When the node enrolled on boot, keep its peer certificate fresh in-process
    // so a short leaf does not require a restart, and prove mesh-membership
    // liveness to the control plane (which also refreshes the peer list at
    // heartbeat cadence instead of at certificate renewal). Managed pods don't
    // enroll; they sync the peer view read-only, with serving gated on the
    // first successful fetch so a pod booting blind never accepts writes
    // before it knows the peers it pulls from.
    if let Some(enrollment) = enrollment
        && state.config.peer_tls.is_some()
    {
        state
            .dynamic_peers
            .store(std::sync::Arc::new(enrollment.peers.clone()));
        state.update_account_identity(
            enrollment.account_handle.as_deref(),
            enrollment.account_aliases.as_deref(),
            enrollment.endpoint_redirects.as_ref(),
        );
        spawn_cert_renewal_task(state.clone(), enrollment.renew_after_seconds);
        crate::mesh_heartbeat::spawn(
            state.clone(),
            crate::mesh_heartbeat::MeshHeartbeatConfig::from_enrollment(&enrollment),
        );
    } else if state.config.peer_tls.is_some()
        && let Some(config) = crate::mesh_heartbeat::MeshPeersSyncConfig::from_config(&state.config)
    {
        state.runtime.require_peer_view();
        crate::mesh_heartbeat::spawn_peers_sync(state.clone(), config);
    }

    let address = SocketAddr::from((Ipv4Addr::UNSPECIFIED, state.config.port));
    let https_address = SocketAddr::from((Ipv4Addr::UNSPECIFIED, state.config.https_port));
    info!("Kura HTTP+gRPC service listening on {address}");
    if state.config.public_tls.is_some() {
        info!("Kura HTTP+gRPC service listening on {https_address} (TLS)");
    }
    if let Some(port) = state.config.gateway_grpc_port {
        info!(
            "Kura gRPC gateway service listening on {}",
            SocketAddr::from((Ipv4Addr::UNSPECIFIED, port))
        );
    }
    let internal_address = SocketAddr::from((Ipv4Addr::UNSPECIFIED, state.config.internal_port));
    if state.config.peer_tls.is_some() {
        info!("Kura internal mTLS service listening on {internal_address}");
    } else {
        info!("Kura internal HTTP service listening on {internal_address}");
    }

    let (shutdown_tx, shutdown_rx) = tokio::sync::watch::channel(None::<ShutdownBudget>);
    let (shutdown_budget_tx, shutdown_budget_rx) = oneshot::channel::<ShutdownBudget>();

    let internal_router = http::internal_router(state.clone());
    let internal_service = tower::service_fn(move |_: SocketAddr| {
        let router = internal_router.clone();
        std::future::ready(Ok::<_, std::convert::Infallible>(tower::service_fn(
            move |request| {
                router
                    .clone()
                    .oneshot(crate::utils::guard_incoming_request(request))
            },
        )))
    });

    let internal_handle = if state.config.peer_tls.is_some() {
        let tls_config = state
            .internal_tls
            .clone()
            .expect("internal_tls is present whenever peer_tls is configured");
        let handle = Handle::new();
        spawn_internal_shutdown(handle.clone(), shutdown_rx.clone());
        Some(tokio::spawn(
            async move {
                // The identity acceptor wraps the plain rustls acceptor to
                // stamp each request with the handshake-verified client-cert
                // identity, which the backfill bodies endpoint uses for its
                // per-peer concurrency cap.
                if let Err(error) = axum_server::bind(internal_address)
                    .acceptor(crate::peer_tls::InternalPeerIdentityAcceptor::new(
                        tls_config,
                    ))
                    .handle(handle)
                    .serve(internal_service)
                    .await
                {
                    tracing::error!("internal mTLS server failed: {error}");
                }
            }
            .in_current_span(),
        ))
    } else {
        let handle = Handle::new();
        spawn_internal_shutdown(handle.clone(), shutdown_rx.clone());
        Some(tokio::spawn(
            async move {
                if let Err(error) = axum_server::bind(internal_address)
                    .handle(handle)
                    .serve(internal_service)
                    .await
                {
                    tracing::error!("internal server failed: {error}");
                }
            }
            .in_current_span(),
        ))
    };

    let reapi_routes = reapi::routes(state.clone());
    let router = cohosted_router(state.clone(), reapi_routes.clone());
    let public_shutdown_state = state.clone();
    let (public_shutdown_tx, public_shutdown_rx) = watch::channel(false);
    let public_drain_rx = public_drain_signal(state.runtime.clone());
    let mut termination = bootstrap.termination();
    tokio::spawn(
        async move {
            if !*termination.borrow() {
                let _ = termination.wait_for(|terminated| *terminated).await;
            }
            let budget = ShutdownBudget::new(drain_completion_timeout);
            let _ = shutdown_budget_tx.send(budget);
            let _ = public_shutdown_state.enter_draining();
            public_shutdown_state.sync_runtime_metrics().await;
            let _ = public_shutdown_tx.send(true);
        }
        .in_current_span(),
    );

    // The co-hosted HTTP + h2c gRPC surface, also served over TLS when a public
    // cert is configured, ALPN-negotiated (`h2` for gRPC, `http/1.1` for HTTP).
    // Both listeners share the per-connection hyper serving path (TCP_NODELAY,
    // connection aging, drain GOAWAY); TLS is incompatible with the sendfile
    // accelerator, so its connections take the hyper path directly.
    let https_task = if let Some(public_tls) = state.config.public_tls.clone() {
        let tls_config = build_public_rustls_config(&public_tls).await?.get_inner();
        let https_router = cohosted_router(state.clone(), reapi_routes.clone());
        let https_listener = accelerated_file_serving::bind_public_listener(https_address)
            .map_err(|error| format!("failed to bind public HTTPS listener: {error}"))?;
        let https_shutdown_rx = public_shutdown_rx.clone();
        let https_drain_rx = public_drain_rx.clone();
        let https_runtime = state.runtime.clone();
        Some(tokio::spawn(
            async move {
                if let Err(error) = accelerated_file_serving::serve_public_tls(
                    https_listener,
                    https_router,
                    tls_config,
                    https_runtime,
                    https_shutdown_rx,
                    https_drain_rx,
                    configure_http_builder,
                )
                .await
                {
                    tracing::error!("HTTPS server failed: {error}");
                }
            }
            .in_current_span(),
        ))
    } else {
        None
    };

    // A reverse proxy that pools upstream connections by address sends gRPC
    // here, so its h2c connections never share a pool with the HTTP/1.1
    // connections it opens to the co-hosted port.
    let gateway_grpc_task = if let Some(port) = state.config.gateway_grpc_port {
        let grpc_listener = accelerated_file_serving::bind_public_listener(SocketAddr::from((
            Ipv4Addr::UNSPECIFIED,
            port,
        )))
        .map_err(|error| format!("failed to bind gateway gRPC listener: {error}"))?;
        let grpc_router = gateway_grpc_router(reapi_routes.clone());
        let grpc_state = state.clone();
        let grpc_serving_config = gateway_grpc_serving_config(&state.config);
        let grpc_shutdown_rx = public_shutdown_rx.clone();
        let grpc_drain_rx = public_drain_rx.clone();
        Some(tokio::spawn(
            async move {
                if let Err(error) = accelerated_file_serving::serve_public_http(
                    grpc_listener,
                    grpc_router,
                    grpc_state,
                    grpc_serving_config,
                    grpc_shutdown_rx,
                    grpc_drain_rx,
                    configure_http_builder,
                    accelerated_file_serving::ConnectionErrorLog::Warn,
                )
                .await
                {
                    tracing::error!("gateway gRPC server failed: {error}");
                }
            }
            .in_current_span(),
        ))
    } else {
        None
    };

    // The main plaintext listener co-hosts HTTP and h2c gRPC on one port. It
    // runs through the accelerated server, so HTTP/1 artifact GETs get the
    // sendfile/splice fast path while gRPC (h2c) and other non-accelerable
    // requests fall through to hyper — with the fixed gRPC-sized HTTP/2 windows
    // so co-hosted REAPI uploads run at full speed. When acceleration is
    // disabled every connection takes the hyper path of the same loop.
    let public_listener = bootstrap.take_listener().await?;
    bootstrap.recovery.check_running()?;
    bootstrap.recovery.set_phase(Phase::Complete);
    accelerated_file_serving::serve_public_http(
        public_listener,
        router,
        state.clone(),
        state.config.accelerated_file_serving.clone(),
        public_shutdown_rx,
        public_drain_rx,
        configure_http_builder,
        accelerated_file_serving::ConnectionErrorLog::Debug,
    )
    .await
    .map_err(|error| format!("server error: {error}"))?;
    let shutdown_budget = shutdown_budget_rx.await.unwrap_or_else(|_| {
        warn!("shutdown budget channel closed before graceful shutdown completed");
        ShutdownBudget::new(drain_completion_timeout)
    });
    // Leave local checkpoint time after producers stop; never spend the whole
    // grace period waiting for a sibling or an unavailable control plane.
    let checkpoint_reserve = if usage_tasks.is_some() {
        Duration::from_secs(5).min(shutdown_budget.remaining())
    } else {
        Duration::ZERO
    };
    let producer_budget = ShutdownBudget {
        deadline: shutdown_budget.deadline - checkpoint_reserve,
    };
    if let Some(tasks) = usage_tasks {
        tasks.stop().await;
    }
    // The departing node waits to be pulled (design §3.5): the sibling's
    // cursor reaching the head, bounded by what is left of the budget less
    // a margin for the process exit. It runs BEFORE the internal listener is
    // told to stop accepting, because the cursor arrives on the sibling's
    // next forward request; and it is normally nothing, since the sibling
    // long-polls continuously and draining wakes its poll at once.
    // A feed can remain enabled on disk while a rolling pull-to-push rollback
    // replaces this node. An older sibling may still be consuming it, so the
    // feed itself, rather than this process's current mode, owns the drain.
    if state.store.sync_feed().enabled() {
        let stale = Duration::from_secs(state.config.sync_feed_stale_peer_secs);
        let margin = Duration::from_millis(state.config.sync_drain_margin_ms);
        let deadline = Instant::now() + producer_budget.remaining().saturating_sub(margin);
        let mut caught_up = state.store.sync_feed().consumers_caught_up(stale);
        while !caught_up && Instant::now() < deadline {
            tokio::time::sleep(Duration::from_millis(100)).await;
            caught_up = state.store.sync_feed().consumers_caught_up(stale);
        }
        if caught_up {
            info!("sibling cursor reached the head before exit");
        } else {
            state.metrics.record_sync_forward_drain_timeout();
            warn!(
                head = state.store.sync_feed().head(),
                "exiting before the sibling's cursor reached the head; recent writes lag for the restart"
            );
        }
    }
    state.sync.shutdown();
    let _ = shutdown_tx.send(Some(producer_budget));
    let drained = wait_for_inflight_drain(state.clone(), producer_budget).await;
    if !drained {
        warn!(
            http_inflight = state.runtime.http_inflight(),
            grpc_inflight = state.runtime.grpc_inflight(),
            drain_timeout_ms = state.config.drain_completion_timeout_ms,
            "timed out waiting for inflight requests to drain during shutdown"
        );
    }
    if let Some(internal_handle) = internal_handle {
        wait_for_task_shutdown(internal_handle, "internal", producer_budget).await;
    }
    if let Some(https_task) = https_task {
        wait_for_task_shutdown(https_task, "HTTPS", producer_budget).await;
    }
    if let Some(gateway_grpc_task) = gateway_grpc_task {
        wait_for_task_shutdown(gateway_grpc_task, "gateway gRPC", producer_budget).await;
    }
    if state.usage.is_some() {
        let checkpoint_state = state.clone();
        match tokio::task::spawn_blocking(move || {
            checkpoint_state
                .usage
                .as_ref()
                .expect("usage should exist")
                .checkpoint(&checkpoint_state.store, true)
        })
        .await
        {
            Ok(Ok(())) => {}
            result => warn!("failed to checkpoint usage during shutdown: {result:?}"),
        }
    }
    if !state
        .store
        .quiesce_segment_reclamation(producer_budget.remaining())
        .await
    {
        warn!("segment eviction did not stop before the shutdown deadline");
    }
    if state.store.relaxed_durability_enabled()
        && let Err(error) = state.store.sync_relaxed_durability().await
    {
        warn!("failed to sync relaxed durability writes during shutdown: {error}");
    }
    // Synchronous clean-shutdown stamp for backfill index staleness detection:
    // after it, any sequence gap the next boot observes means an index-unaware
    // binary wrote in between (the drain/roll-back/roll-forward shape) and the
    // index is rebuilt. Tasks still running can write after it, so
    // `StoppedNode::finish` renews it; this one covers a kill before then.
    if let Err(error) = state.store.stamp_backfill_maintained_seq_clean_shutdown() {
        warn!("failed to write backfill clean-shutdown stamp: {error}");
    }

    Ok(StoppedNode { state })
}

// The co-hosted HTTP + gRPC router served on the plaintext and TLS listeners.
// tonic's `Routes` router carries a fallback that answers ANY unmatched path
// with HTTP 200 + `grpc-status: Unimplemented`, which `merge` adopts and which
// would leak onto the plain-HTTP surface (e.g. `/_internal/status` probing must
// 404). Override it with a protocol-aware fallback: gRPC requests keep the
// Unimplemented status their clients expect, everything else gets a plain 404.
fn cohosted_router(state: SharedState, reapi_routes: axum::Router) -> axum::Router {
    http::public_router(state)
        .merge(reapi_routes)
        .fallback(cohosted_fallback)
}

// Only the REAPI routes: plain HTTP requests get the co-hosted fallback's 404.
fn gateway_grpc_router(reapi_routes: axum::Router) -> axum::Router {
    reapi_routes.fallback(cohosted_fallback)
}

// gRPC never takes the sendfile fast path, so connections go straight to hyper.
fn gateway_grpc_serving_config(config: &Config) -> crate::config::AcceleratedFileServingConfig {
    crate::config::AcceleratedFileServingConfig {
        enabled: false,
        ..config.accelerated_file_serving.clone()
    }
}

async fn cohosted_fallback(request: axum::extract::Request) -> axum::response::Response {
    let is_grpc = request
        .headers()
        .get(axum::http::header::CONTENT_TYPE)
        .and_then(|value| value.to_str().ok())
        .is_some_and(|value| value.starts_with("application/grpc"));
    if is_grpc {
        tonic::Status::unimplemented("").into_http()
    } else {
        axum::http::StatusCode::NOT_FOUND.into_response()
    }
}

// HTTP/1 + HTTP/2 tuning for the co-hosted HTTP+gRPC listeners (plaintext and
// TLS). The window is FIXED, never adaptive: hyper's `adaptive_window(true)`
// would override `initial_stream_window_size` and ramp a single stream up from
// hyper's ~64KB default, which under WAN latency halves single-stream REAPI
// upload throughput (measured 9.84 vs 20.65 MB/s at 100ms RTT). The auto builder
// serves both HTTP/1.1 and HTTP/2 (incl. h2c prior-knowledge), so one listener
// handles cache + gRPC.
fn configure_http_builder(builder: &mut HttpBuilder<TokioExecutor>) {
    // `max_buf_size` is what bounds hyper's HTTP/1.1 write queue. Without it
    // hyper keeps pulling response chunks for a stalled client until it holds
    // 16 buffers or ~408 KiB, far past the `RESPONSE_STREAM_SEND_BUFFER_BYTES`
    // every response stream is charged. The public Ingress proxies to kura over
    // HTTP/1.1, so this is the common cache-serving transport, not an edge case.
    builder
        .http1()
        .keep_alive(true)
        .timer(TokioTimer::new())
        .header_read_timeout(Some(Duration::from_secs(30)))
        .max_buf_size(HTTP_MAX_SEND_BUFFER_BYTES);
    builder
        .http2()
        .initial_stream_window_size(Some(HTTP2_STREAM_WINDOW_BYTES))
        .initial_connection_window_size(Some(HTTP2_CONNECTION_WINDOW_BYTES))
        .max_concurrent_streams(Some(HTTP2_MAX_CONCURRENT_STREAMS))
        .max_frame_size(Some(HTTP2_MAX_FRAME_SIZE))
        .max_send_buf_size(HTTP_MAX_SEND_BUFFER_BYTES)
        .keep_alive_interval(Some(HTTP2_KEEP_ALIVE_INTERVAL))
        .keep_alive_timeout(HTTP2_KEEP_ALIVE_TIMEOUT)
        .timer(TokioTimer::new());
}

// Drains the store's read-path promotion queue: artifacts served from an
// Old-generation segment are rewritten into the current segment here instead
// of inline on the read path (see Store::run_promotion_worker).
//
// Unlike the other background tasks, this one has a producer queue behind it:
// if the worker dies, enqueue_promotion keeps filling the queue and promotion
// silently stops for the life of the process, so Old-segment artifacts age out
// wholesale with hit-rate decay as the only symptom. The worker itself only
// returns by panicking (invariant `expect`s deep in the refresh path that
// pre-dated backgrounding killed a single request when they ran inline), so
// supervise it: respawn on panic instead of losing the subsystem.
fn spawn_segment_promotion_task(state: Arc<AppState>) {
    tokio::spawn(
        async move {
            loop {
                let worker_state = state.clone();
                let worker = tokio::spawn(
                    async move {
                        worker_state.store.run_promotion_worker().await;
                    }
                    .in_current_span(),
                );
                if worker.await.is_ok() {
                    // run_promotion_worker loops forever; a clean return means
                    // the runtime is shutting down.
                    return;
                }
                state.metrics.record_promotion_failure();
                tracing::warn!("segment promotion worker panicked; respawning");
                tokio::time::sleep(Duration::from_secs(1)).await;
            }
        }
        .in_current_span(),
    );
}

fn spawn_snapshot_task(state: Arc<AppState>) {
    tokio::spawn(
        async move {
            loop {
                let worker_state = state.clone();
                match tokio::task::spawn_blocking(move || {
                    let snapshot = worker_state.store.snapshot();
                    let jemalloc = jemalloc_stats_snapshot();
                    (snapshot, jemalloc)
                })
                .await
                {
                    Ok((Ok(snapshot), jemalloc)) => {
                        state.metrics.update_multipart_uploads(
                            snapshot.multipart_uploads,
                            snapshot.multipart_upload_capacity,
                        );
                        state
                            .metrics
                            .update_promotion_queue_depth(snapshot.promotion_queue_depth);
                        state
                            .metrics
                            .update_segment_fsyncs(snapshot.segment_fsync_count);
                        for (generation, count) in snapshot.segment_counts {
                            state
                                .metrics
                                .update_segment_generation_count(generation, count);
                        }
                        state.metrics.update_rocksdb_memory(
                            snapshot.rocksdb_block_cache_usage_bytes,
                            snapshot.rocksdb_block_cache_pinned_usage_bytes,
                            snapshot.rocksdb_block_cache_capacity_bytes,
                            snapshot.rocksdb_write_buffer_usage_bytes,
                            snapshot.rocksdb_write_buffer_capacity_bytes,
                        );
                        if let Some(jemalloc) = jemalloc {
                            state.metrics.update_jemalloc_stats(
                                jemalloc.allocated_bytes,
                                jemalloc.resident_bytes,
                                jemalloc.retained_bytes,
                            );
                        }
                    }
                    Ok((Err(error), _)) => {
                        tracing::warn!("failed to collect store snapshot metrics: {error}");
                    }
                    Err(error) => {
                        tracing::warn!("snapshot metrics task failed: {error}");
                    }
                }

                tokio::time::sleep(Duration::from_secs(5)).await;
            }
        }
        .in_current_span(),
    );
}

fn spawn_memory_pressure_tasks(state: Arc<AppState>) {
    let sensor_state = state.clone();
    let watchdog_memory = state.memory.clone();
    let mut sensor = tokio::spawn(
        async move {
            // Zero-valued so the first pass through the loop publishes the gauge
            // immediately rather than leaving it unset for the first minute.
            let mut next_protection_sample_at = tokio::time::Instant::now();
            loop {
                if let Some(sample) = crate::memory::container_memory_pressure_sample() {
                    if let Err(error) =
                        validate_container_memory_limit(&sensor_state.memory, sample)
                    {
                        tracing::error!("{error}; terminating Kura");
                        eprintln!("{error}; terminating Kura");
                        std::process::exit(1);
                    }
                    let previous = sensor_state.memory.pressure();
                    let pressure = sensor_state.memory.observe_container(sample);
                    if pressure != previous {
                        tracing::warn!(
                            from = previous.as_str(),
                            to = pressure.as_str(),
                            raw_bytes = sample.current_bytes,
                            pressure_bytes = sample.pressure_bytes,
                            working_set_bytes = sample.working_set_bytes,
                            runtime_limit_bytes = sensor_state.memory.runtime_limit_bytes(),
                            transient_reserved_bytes =
                                sensor_state.memory.transient_reserved_bytes(),
                            "Kura memory pressure changed"
                        );
                    }
                } else {
                    #[cfg(not(target_os = "linux"))]
                    if let Some(snapshot) = process_memory_snapshot() {
                        sensor_state.memory.observe(snapshot.resident_bytes);
                    }
                }
                let now = tokio::time::Instant::now();
                if now >= next_protection_sample_at
                    && let Some((min_bytes, low_bytes)) =
                        crate::memory::container_memory_protection()
                {
                    next_protection_sample_at = now + MEMORY_PROTECTION_SAMPLE_INTERVAL;
                    sensor_state
                        .metrics
                        .update_memory_protection(min_bytes, low_bytes);
                }
                tokio::time::sleep(MEMORY_SAMPLE_INTERVAL).await;
            }
        }
        .in_current_span(),
    );
    tokio::spawn(
        async move {
            let mut last_sequence = watchdog_memory.observation_sequence();
            let mut stale_checks = 0_u8;
            loop {
                tokio::select! {
                    result = &mut sensor => {
                        tracing::error!(?result, "memory pressure sensor exited; terminating Kura");
                        eprintln!("memory pressure sensor exited; terminating Kura: {result:?}");
                        std::process::exit(1);
                    }
                    _ = tokio::time::sleep(Duration::from_secs(1)) => {
                        let sequence = watchdog_memory.observation_sequence();
                        if !cfg!(target_os = "linux")
                            && !watchdog_memory.uses_container_accounting()
                        {
                            continue;
                        }
                        if sequence == last_sequence {
                            stale_checks = stale_checks.saturating_add(1);
                            if stale_checks >= 5 {
                                tracing::error!("memory pressure sensor has not produced a sample for five seconds; terminating Kura");
                                eprintln!("memory pressure sensor has not produced a sample for five seconds; terminating Kura");
                                std::process::exit(1);
                            }
                        } else {
                            last_sequence = sequence;
                            stale_checks = 0;
                        }
                    }
                }
            }
        }
        .in_current_span(),
    );

    tokio::spawn(
        async move {
            loop {
                let process = process_memory_snapshot();
                if let Some(process) = process {
                    state
                        .metrics
                        .update_process_memory(process.resident_bytes, process.virtual_bytes);
                    if let (Some(anon_bytes), Some(file_bytes)) =
                        (process.resident_anon_bytes, process.resident_file_bytes)
                    {
                        state
                            .metrics
                            .update_process_resident_breakdown(anon_bytes, file_bytes);
                    }
                }

                let container = crate::memory::container_memory_snapshot();
                if let Some(container) = container {
                    state
                        .metrics
                        .update_container_memory(container, state.memory.runtime_limit_bytes());
                }
                state
                    .metrics
                    .update_transient_memory_reserved(state.memory.transient_reserved_bytes());
                state.metrics.update_elastic_transient_reserved(
                    state.memory.elastic_transient_reserved_bytes(),
                );

                let pressure = state.memory.pressure();
                let snapshot_target = state
                    .memory
                    .snapshot_cache_target_bytes(state.config.snapshot_cache_max_bytes);
                let snapshot_cache = state.snapshot_cache();
                snapshot_cache.trim_to(snapshot_target, pressure.as_str(), &state.metrics);
                snapshot_cache.update_metrics(&state.metrics);
                let target_bytes = state
                    .memory
                    .manifest_cache_target_bytes(state.config.manifest_cache_max_bytes);
                let evicted = state.store.trim_manifest_cache_to(target_bytes, "pressure");
                if evicted > 0 {
                    state.metrics.record_memory_action("manifest_cache_trim");
                }
                let existence_evicted = state.store.trim_existence_cache_to(
                    state
                        .memory
                        .bounded_cache_target_entries(crate::store::EXISTENCE_CACHE_CAPACITY),
                );
                if existence_evicted > 0 {
                    state.metrics.record_memory_action("existence_cache_trim");
                }
                let segment_handle_evicted = state
                    .store
                    .trim_segment_handle_cache_to(
                        state
                            .memory
                            .bounded_cache_target_entries(state.config.segment_handle_cache_size),
                        "pressure",
                    )
                    .await;
                if segment_handle_evicted > 0 {
                    state
                        .metrics
                        .record_memory_action("segment_handle_cache_trim");
                }
                if pressure == MemoryPressure::Critical
                    && let Some(auth) = &state.auth
                {
                    let evicted = auth.clear_caches().await;
                    if evicted > 0 {
                        state.metrics.record_memory_action("auth_cache_trim");
                    }
                }
                state.metrics.update_background_work_paused(
                    "backfill",
                    !state.memory.allow_background_admission(),
                );
                state.metrics.update_background_work_paused(
                    "snapshot_build",
                    !state.memory.allow_background_admission(),
                );
                state.metrics.update_background_work_paused(
                    "segment_refresh",
                    !state.memory.allow_segment_refresh(),
                );

                tokio::time::sleep(Duration::from_secs(1)).await;
            }
        }
        .in_current_span(),
    );
}

async fn establish_initial_memory_baseline(memory: &MemoryController) -> Result<(), String> {
    #[cfg(target_os = "linux")]
    {
        for attempt in 1..=INITIAL_MEMORY_SAMPLE_ATTEMPTS {
            if let Some(sample) = crate::memory::container_memory_pressure_sample() {
                validate_container_memory_limit(memory, sample)?;
                memory.observe_container(sample);
                return Ok(());
            }
            if attempt < INITIAL_MEMORY_SAMPLE_ATTEMPTS {
                tokio::time::sleep(MEMORY_SAMPLE_INTERVAL).await;
            }
        }
        Err(format!(
            "failed to read Linux control-group memory accounting after {INITIAL_MEMORY_SAMPLE_ATTEMPTS} attempts; refusing to serve without bounded memory accounting"
        ))
    }

    #[cfg(not(target_os = "linux"))]
    {
        if let Some(snapshot) = process_memory_snapshot() {
            memory.observe(snapshot.resident_bytes);
        }
        Ok(())
    }
}

fn validate_container_memory_limit(
    memory: &MemoryController,
    sample: crate::memory::ContainerMemoryPressureSample,
) -> Result<(), String> {
    let Some(enforced_limit_bytes) = sample.limit_bytes else {
        return Ok(());
    };
    if enforced_limit_bytes == 0 {
        return Err("the Linux control-group memory limit is zero".into());
    }
    if memory.runtime_limit_bytes() > enforced_limit_bytes {
        return Err(format!(
            "the detected runtime memory limit of {} bytes exceeds the enforced Linux control-group limit of {enforced_limit_bytes} bytes",
            memory.runtime_limit_bytes()
        ));
    }
    if memory.hard_limit_bytes() >= enforced_limit_bytes {
        return Err(format!(
            "the hard memory watermark of {} bytes must stay below the enforced Linux control-group limit of {enforced_limit_bytes} bytes",
            memory.hard_limit_bytes()
        ));
    }
    Ok(())
}

fn spawn_runtime_metrics_task(state: Arc<AppState>) {
    tokio::spawn(
        async move {
            loop {
                state.sync_runtime_metrics().await;
                tokio::time::sleep(Duration::from_secs(1)).await;
            }
        }
        .in_current_span(),
    );
}

/// One-shot startup migration: rebuild the action-cache and chunk-recipe
/// reverse maps from the entries already on disk. Runs on the blocking pool
/// because it scans the manifest keyspace. Each map is independently
/// idempotent and cursor-resumable, so a restart after completion is cheap.
fn spawn_cache_reverse_refs_backfill_task(state: Arc<AppState>) {
    tokio::spawn(
        async move {
            let mut action_rows = 0_usize;
            let mut recipe_rows = 0_usize;
            let mut action_complete = !state.config.action_cache_eviction_cascade_enabled;
            let mut recipes_complete = false;
            loop {
                state.memory.wait_for_background_headroom().await;
                let backfill_state = state.clone();
                let result = tokio::task::spawn_blocking(move || -> Result<_, String> {
                    let action = (!action_complete)
                        .then(|| backfill_state.store.backfill_action_cache_blob_refs_step())
                        .transpose()?;
                    let recipes = (!recipes_complete)
                        .then(|| backfill_state.store.backfill_chunk_recipe_refs_step())
                        .transpose()?;
                    Ok((action, recipes))
                })
                .await;
                match result {
                    Ok(Ok((action, recipes))) => {
                        if let Some(step) = action {
                            action_rows += step.rows;
                            action_complete = step.complete;
                        }
                        if let Some(step) = recipes {
                            recipe_rows += step.rows;
                            recipes_complete = step.complete;
                        }
                        if action_complete && recipes_complete {
                            if action_rows > 0 || recipe_rows > 0 {
                                info!(
                                    action_rows,
                                    recipe_rows, "cache reverse-reference backfill complete"
                                );
                            }
                            break;
                        }
                    }
                    Ok(Err(error)) => {
                        warn!("action-cache blob-refs backfill failed: {error}");
                        break;
                    }
                    Err(error) => {
                        warn!("action-cache blob-refs backfill task panicked: {error}");
                        break;
                    }
                }
                // Rate-limit historical index writes between persisted cursor
                // checkpoints. The next step is admitted only while the shared
                // memory controller stays normal.
                sleep(Duration::from_millis(200)).await;
            }
        }
        .in_current_span(),
    );
}

/// Backfill index startup task: builds the `backfill/idx/` keyspace over the
/// pre-existing dataset when `backfill/meta/build_complete` is absent (on the
/// blocking pool — the build scans the manifest keyspace in cursor-resumed
/// chunks), retrying on failure so the listing endpoint's "index building"
/// response cannot persist for the process lifetime, then keeps the periodic
/// maintenance stamp fresh for rollback-window staleness detection. Serving is
/// never gated on any of this.
fn spawn_backfill_index_task(state: Arc<AppState>) {
    // Supervised like the membership loop: a panic in the maintenance
    // loop restarts the task (counted as background_panic_backfill_index)
    // instead of silently stopping stamping and watermark GC. A restart
    // re-enters the build loop, which is idempotent (a completed build is a
    // no-op).
    spawn_supervised("backfill_index", state, backfill_index_task_loop);
}

async fn backfill_index_task_loop(state: SharedState) {
    const BUILD_RETRY_DELAY: Duration = Duration::from_secs(60);
    let stamp_interval = Duration::from_millis(crate::constants::BACKFILL_SEQ_STAMP_INTERVAL_MS);
    // Watermark GC piggybacks on the stamping loop: once at startup, then at
    // its own (much longer) cadence expressed in stamp intervals.
    let gc_every_stamps = (crate::constants::BACKFILL_WATERMARK_GC_INTERVAL_MS
        / crate::constants::BACKFILL_SEQ_STAMP_INTERVAL_MS)
        .max(1);
    loop {
        let build_state = state.clone();
        match tokio::task::spawn_blocking(move || build_state.store.run_backfill_index_build())
            .await
        {
            Ok(Ok(_)) if state.store.backfill_index_built() => break,
            Ok(Ok(_)) => {
                info!("backfill index build stopped for shutdown; the next boot rebuilds it");
                return;
            }
            Ok(Err(error)) => warn!("backfill index build failed: {error}"),
            Err(error) => warn!("backfill index build task panicked: {error}"),
        }
        tokio::time::sleep(BUILD_RETRY_DELAY).await;
    }
    let mut stamps_until_gc = 0_u64;
    loop {
        if stamps_until_gc == 0 {
            stamps_until_gc = gc_every_stamps;
            match state.store.gc_backfill_watermarks(
                crate::utils::now_ms(),
                crate::constants::BACKFILL_WATERMARK_RETENTION_MS,
            ) {
                Ok(removed) if removed > 0 => {
                    info!(removed, "backfill watermark gc removed expired rows");
                }
                Ok(_) => {}
                Err(error) => warn!("backfill watermark gc failed: {error}"),
            }
        }
        stamps_until_gc -= 1;
        tokio::time::sleep(stamp_interval).await;
        if let Err(error) = state.store.stamp_backfill_maintained_seq() {
            warn!("failed to stamp backfill maintenance sequence: {error}");
        }
    }
}

/// Expires REAPI action-cache entries and chunk recipes whose write time
/// predates the TTL. Both are inline records outside segment-capacity
/// eviction, so this recency sweep bounds their metadata even when shared
/// chunks remain hot forever. An expired record that is still genuinely used
/// costs its next cold reader one recompile and republish. Node-local by
/// design: peers apply the same rule over the replicated version_ms and
/// converge on their own. The manifest-keyspace walk is a full scan, so it
/// runs on the blocking pool at a long interval.
fn spawn_action_cache_expiry_task(state: Arc<AppState>) {
    use crate::constants::{
        REAPI_ACTION_CACHE_EXPIRY_INTERVAL_MS, REAPI_ACTION_CACHE_EXPIRY_MAX_DELETES,
        REAPI_ACTION_CACHE_TTL_MS,
    };
    let interval = Duration::from_millis(REAPI_ACTION_CACHE_EXPIRY_INTERVAL_MS);
    tokio::spawn(
        async move {
            loop {
                tokio::time::sleep(interval).await;
                let sweep_state = state.clone();
                let cutoff_ms = crate::utils::now_ms().saturating_sub(REAPI_ACTION_CACHE_TTL_MS);
                let expired = tokio::task::spawn_blocking(move || {
                    sweep_state.store.expire_stale_action_cache_entries(
                        cutoff_ms,
                        REAPI_ACTION_CACHE_EXPIRY_MAX_DELETES,
                    )
                })
                .await;
                match expired {
                    Ok(Ok(0)) => {}
                    Ok(Ok(expired)) => {
                        info!(expired, cutoff_ms, "expired stale cache metadata records");
                    }
                    Ok(Err(error)) => warn!("cache metadata expiry sweep failed: {error}"),
                    Err(error) => warn!("cache metadata expiry task panicked: {error}"),
                }
            }
        }
        .in_current_span(),
    );
}

/// Rounds compact the index, so each is followed by a pause of its own length,
/// and one that found nothing to delete by the longest pause. Write admission
/// is still decided every second: it protects the volume from filling between
/// rounds.
async fn run_index_budget_worker(state: Arc<AppState>) {
    const TICK: Duration = Duration::from_secs(1);
    const MAX_PAUSE: Duration = Duration::from_secs(60);

    let mut next_round = tokio::time::Instant::now();
    loop {
        tokio::time::sleep(TICK).await;
        match state.store.refresh_index_admission() {
            Ok(true) if tokio::time::Instant::now() >= next_round => {}
            Ok(true) => continue,
            Ok(false) => {
                // Pauses only separate rounds of one overrun.
                next_round = tokio::time::Instant::now();
                continue;
            }
            Err(error) => {
                warn!("index admission check failed: {error}");
                continue;
            }
        }
        let started = tokio::time::Instant::now();
        let round_state = state.clone();
        let round =
            tokio::task::spawn_blocking(move || round_state.store.enforce_index_budget()).await;
        let pause = match round {
            Ok(Ok(deleted)) if deleted > 0 => started.elapsed().clamp(TICK, MAX_PAUSE),
            Ok(Ok(_)) => MAX_PAUSE,
            Ok(Err(error)) => {
                warn!("index budget round failed: {error}");
                MAX_PAUSE
            }
            Err(error) => {
                warn!("index budget round panicked: {error}");
                MAX_PAUSE
            }
        };
        next_round = tokio::time::Instant::now() + pause;
    }
}

fn spawn_multipart_janitor_task(state: Arc<AppState>) {
    const SCAN_BATCH: usize = 256;

    let interval = Duration::from_millis(state.config.multipart_janitor_interval_ms);
    let ttl_ms = state.config.multipart_upload_ttl_ms;
    tokio::spawn(
        async move {
            let mut cursor = None;
            loop {
                tokio::time::sleep(interval).await;
                let now = crate::utils::now_ms();
                let cutoff_ms = now.saturating_sub(ttl_ms);
                let scan_state = state.clone();
                let scan_cursor = cursor.clone();
                let page = tokio::task::spawn_blocking(move || {
                    scan_state.store.multipart_uploads_older_than_bounded(
                        cutoff_ms,
                        scan_cursor.as_deref(),
                        SCAN_BATCH,
                    )
                })
                .await;
                let (stale, next_cursor) = match page {
                    Ok(Ok(page)) => page,
                    Ok(Err(error)) => {
                        warn!("multipart janitor scan failed: {error}");
                        continue;
                    }
                    Err(error) => {
                        warn!("multipart janitor scan task failed: {error}");
                        continue;
                    }
                };
                cursor = next_cursor;
                if stale.is_empty() {
                    continue;
                }
                for upload_id in &stale {
                    if let Err(error) = state.store.abort_multipart_upload(upload_id).await {
                        warn!("multipart janitor failed to expire {upload_id}: {error}");
                    }
                }
                state
                    .metrics
                    .record_memory_action("multipart_janitor_pruned");
                info!(
                    ttl_ms,
                    expired = stale.len(),
                    "multipart janitor pruned stale uploads"
                );
            }
        }
        .in_current_span(),
    );
}

fn spawn_disk_usage_metrics_task(state: Arc<AppState>) {
    tokio::spawn(
        async move {
            loop {
                tokio::time::sleep(Duration::from_secs(30)).await;
                let tmp_dir = state.config.tmp_dir.clone();
                let bytes = tokio::task::spawn_blocking(move || directory_size_bytes(&tmp_dir))
                    .await
                    .unwrap_or(0);
                state.metrics.update_tmp_dir_bytes(bytes);
                let store = state.store.clone();
                if let Ok(usage) =
                    tokio::task::spawn_blocking(move || store.data_dir_usage_bytes()).await
                {
                    for (component, bytes) in usage {
                        state.metrics.update_data_dir_bytes(component, bytes);
                    }
                }
            }
        }
        .in_current_span(),
    );
}

// Re-enrolls before the peer certificate's leaf expires and hot-reloads the new
// material into both the inbound mTLS server and the outbound peer client, so a
// short leaf never requires a restart.
fn spawn_cert_renewal_task(state: Arc<AppState>, initial_renew_after_seconds: u64) {
    tokio::spawn(
        async move {
            let mut renew_after = initial_renew_after_seconds.max(60);
            loop {
                tokio::time::sleep(Duration::from_secs(renew_after)).await;
                match crate::enrollment::renew().await {
                    Ok(outcome) => match apply_renewed_enrollment(&state, &outcome).await {
                        Ok(()) => {
                            info!("renewed peer certificate");
                            renew_after = outcome.renew_after_seconds.max(60);
                        }
                        Err(error) => {
                            warn!("cert renewal: failed to apply new certificate: {error}");
                            renew_after = 60;
                        }
                    },
                    Err(error) => {
                        warn!("cert renewal failed: {error}; retrying in 60s");
                        renew_after = 60;
                    }
                }
            }
        }
        .in_current_span(),
    );
}

pub(crate) async fn apply_renewed_enrollment(
    state: &Arc<AppState>,
    outcome: &crate::enrollment::EnrollmentOutcome,
) -> Result<(), String> {
    // Outbound: reload the peer identity and rebuild the cached client so new
    // dials use the renewed certificate.
    state
        .peer_client_factory
        .reload_from_config(&state.config)
        .await?;
    let new_client = state.peer_client_factory.build()?;
    state.client.store(Arc::new(new_client));
    // Inbound: rebuild the internal mTLS server config (preserving the client
    // verifier) and hot-swap the leaf.
    if let (Some(peer_tls), Some(rustls)) = (&state.config.peer_tls, &state.internal_tls) {
        let server_config = crate::peer_tls::build_internal_server_config(peer_tls).await?;
        rustls.reload_from_config(server_config);
    }

    // Pick up any newly-learned peers for discovery.
    state.update_account_identity(
        outcome.account_handle.as_deref(),
        outcome.account_aliases.as_deref(),
        outcome.endpoint_redirects.as_ref(),
    );
    state.dynamic_peers.store(Arc::new(outcome.peers.clone()));
    Ok(())
}

#[cfg(unix)]
fn raise_nofile_soft_to_hard() -> Result<(), String> {
    let mut limit = libc::rlimit {
        rlim_cur: 0,
        rlim_max: 0,
    };
    let read = unsafe { libc::getrlimit(libc::RLIMIT_NOFILE, &mut limit) };
    if read != 0 {
        return Err(format!(
            "getrlimit failed: {}",
            std::io::Error::last_os_error()
        ));
    }
    if limit.rlim_cur >= limit.rlim_max {
        return Ok(());
    }
    let target = libc::rlimit {
        rlim_cur: limit.rlim_max,
        rlim_max: limit.rlim_max,
    };
    let set = unsafe { libc::setrlimit(libc::RLIMIT_NOFILE, &target) };
    if set != 0 {
        return Err(format!(
            "setrlimit failed: {}",
            std::io::Error::last_os_error()
        ));
    }
    info!(
        previous_soft = limit.rlim_cur,
        new_soft = target.rlim_cur,
        "raised RLIMIT_NOFILE soft limit to hard limit"
    );
    Ok(())
}

#[cfg(not(unix))]
fn raise_nofile_soft_to_hard() -> Result<(), String> {
    Ok(())
}

#[derive(Clone, Copy, Debug)]
struct ProcessMemorySnapshot {
    resident_bytes: u64,
    virtual_bytes: u64,
    // Best-effort breakdown of resident memory into RssAnon (private pages:
    // heap and stacks) and RssFile (pages backed by mapped files: mmap'd
    // segments and the executable); these plus RssShmem sum to VmRSS. `None`
    // on kernels < 4.5 that omit the lines, so it never fails the required
    // resident/virtual sampling that drives memory-pressure control.
    resident_anon_bytes: Option<u64>,
    resident_file_bytes: Option<u64>,
}

#[cfg(target_os = "linux")]
fn process_memory_snapshot() -> Option<ProcessMemorySnapshot> {
    let status = std::fs::read_to_string("/proc/self/status").ok()?;
    let resident_bytes = parse_status_memory_bytes(&status, "VmRSS:")?;
    let virtual_bytes = parse_status_memory_bytes(&status, "VmSize:")?;
    let resident_anon_bytes = parse_status_memory_bytes(&status, "RssAnon:");
    let resident_file_bytes = parse_status_memory_bytes(&status, "RssFile:");
    Some(ProcessMemorySnapshot {
        resident_bytes,
        virtual_bytes,
        resident_anon_bytes,
        resident_file_bytes,
    })
}

#[cfg(not(target_os = "linux"))]
fn process_memory_snapshot() -> Option<ProcessMemorySnapshot> {
    None
}

/// jemalloc's own accounting via mallctl. It sees only jemalloc-managed memory
/// — not mmap'd segment files or non-Rust (RocksDB/C++) allocations — so it
/// complements the RssAnon/RssFile split rather than replacing it. `allocated`
/// is live application bytes; `resident` the physical pages jemalloc holds
/// (allocations plus metadata, fragmentation, and dirty pages); `retained` the
/// virtual address space kept back from the OS. Together they can hint at — but
/// do not prove — a leak (a steadily rising `allocated`) as opposed to
/// fragmentation or allocator retention (`resident` well above `allocated`).
struct JemallocStats {
    allocated_bytes: u64,
    resident_bytes: u64,
    retained_bytes: u64,
}

#[cfg(not(target_env = "msvc"))]
fn jemalloc_stats_snapshot() -> Option<JemallocStats> {
    use tikv_jemalloc_ctl::{epoch, stats};
    // jemalloc caches these values and only recomputes them when the epoch is
    // advanced, so refresh first or every read returns a stale, previously
    // cached snapshot.
    epoch::advance().ok()?;
    Some(JemallocStats {
        allocated_bytes: stats::allocated::read().ok()? as u64,
        resident_bytes: stats::resident::read().ok()? as u64,
        retained_bytes: stats::retained::read().ok()? as u64,
    })
}

#[cfg(target_env = "msvc")]
fn jemalloc_stats_snapshot() -> Option<JemallocStats> {
    None
}

#[cfg(target_os = "linux")]
fn parse_status_memory_bytes(status: &str, field: &str) -> Option<u64> {
    parse_status_memory_kib(status, field).map(|kib| kib.saturating_mul(1024))
}

#[cfg(target_os = "linux")]
fn parse_status_memory_kib(status: &str, field: &str) -> Option<u64> {
    status
        .lines()
        .find_map(|line| line.strip_prefix(field))
        .and_then(|value| value.split_whitespace().next())
        .and_then(|value| value.parse::<u64>().ok())
}

// Flips when the runtime starts draining. preStop drains the pod (SIGUSR1) a
// full delay before SIGTERM, and the public listeners recycle the connections
// open at that moment so clients stop sending work a draining node refuses.
fn public_drain_signal(runtime: Arc<RuntimeState>) -> watch::Receiver<bool> {
    let (drain_tx, drain_rx) = watch::channel(runtime.is_draining());
    tokio::spawn(
        async move {
            runtime.wait_for_drain().await;
            drain_tx.send_replace(true);
        }
        .in_current_span(),
    );
    drain_rx
}

async fn wait_for_inflight_drain(state: Arc<AppState>, budget: ShutdownBudget) -> bool {
    loop {
        let inflight_changed = state.runtime.inflight_changed();
        if state.runtime.total_inflight() == 0 {
            return true;
        }

        let remaining = budget.remaining();
        if remaining.is_zero() {
            return false;
        }

        if tokio::time::timeout(remaining, inflight_changed)
            .await
            .is_err()
        {
            return false;
        }
    }
}

fn spawn_internal_shutdown(
    handle: Handle<SocketAddr>,
    shutdown_rx: watch::Receiver<Option<ShutdownBudget>>,
) {
    spawn_internal_shutdown_within(
        handle,
        shutdown_rx,
        Duration::from_secs(crate::constants::INTERNAL_SHUTDOWN_GRACE_SECS),
    );
}

// Stops the internal listener when shutdown starts and gives its open
// connections `grace`, never more than what is left of the budget.
fn spawn_internal_shutdown_within(
    handle: Handle<SocketAddr>,
    mut shutdown_rx: watch::Receiver<Option<ShutdownBudget>>,
    grace: Duration,
) {
    tokio::spawn(
        async move {
            let budget = loop {
                if let Some(budget) = *shutdown_rx.borrow_and_update() {
                    break budget;
                }
                if shutdown_rx.changed().await.is_err() {
                    return;
                }
            };
            let grace = grace.min(budget.remaining());
            handle.graceful_shutdown(Some(grace));
            sleep(grace).await;
            let open = handle.connection_count();
            if open > 0 {
                warn!(
                    connections = open,
                    grace_ms = grace.as_millis(),
                    "closing internal connections still open after the shutdown grace"
                );
            }
        }
        .in_current_span(),
    );
}

async fn wait_for_task_shutdown<T>(
    mut handle: JoinHandle<T>,
    server: &str,
    budget: ShutdownBudget,
) {
    let remaining = budget.remaining();
    match tokio::time::timeout(remaining, &mut handle).await {
        Ok(Ok(_)) => {}
        Ok(Err(error)) => {
            warn!("{server} server task ended unexpectedly: {error}");
        }
        Err(_) => {
            warn!(
                timeout_ms = remaining.as_millis(),
                "timed out waiting for {server} server to shut down; aborting task"
            );
            handle.abort();
            let _ = handle.await;
        }
    }
}

#[cfg(test)]
mod tests {
    use std::{pin::Pin, task::Poll};

    use super::*;
    use crate::{
        constants::{RESPONSE_STREAM_MIN_CHUNK_BYTES, RESPONSE_STREAM_SEND_BUFFER_BYTES},
        test_support::test_context,
    };

    /// Holds startup after the orphan sweep, still in the cleanup phase, until
    /// notified. Only `startup_drain_process_child` arms it, in its own process.
    pub(super) static AFTER_CLEANUP: std::sync::OnceLock<tokio::sync::Notify> =
        std::sync::OnceLock::new();

    #[tokio::test]
    async fn internal_shutdown_closes_a_stream_no_peer_reads_after_the_grace() {
        let router = axum::Router::new().route(
            "/stream",
            axum::routing::get(|| async {
                axum::body::Body::from_stream(futures_util::stream::repeat_with(|| {
                    Ok::<_, std::convert::Infallible>(bytes::Bytes::from(vec![0u8; 64 * 1024]))
                }))
            }),
        );
        let handle = Handle::new();
        let (shutdown_tx, shutdown_rx) = watch::channel(None::<ShutdownBudget>);
        let grace = Duration::from_millis(200);
        spawn_internal_shutdown_within(handle.clone(), shutdown_rx, grace);
        let server_handle = handle.clone();
        let server = tokio::spawn(async move {
            axum_server::bind(SocketAddr::from((Ipv4Addr::LOCALHOST, 0)))
                .handle(server_handle)
                .serve(router.into_make_service())
                .await
        });
        let address = handle.listening().await.expect("internal listener bound");
        let client = reqwest::Client::builder()
            .http2_prior_knowledge()
            .build()
            .unwrap();
        let unread = client
            .get(format!("http://{address}/stream"))
            .send()
            .await
            .unwrap();

        let started = Instant::now();
        shutdown_tx
            .send(Some(ShutdownBudget::new(Duration::from_secs(240))))
            .unwrap();
        tokio::time::timeout(Duration::from_secs(5), server)
            .await
            .expect("the unread stream held the internal listener past its grace")
            .unwrap()
            .unwrap();
        assert!(
            started.elapsed() >= grace,
            "the unread stream should hold the listener until the grace runs out"
        );
        drop(unread);
    }

    #[tokio::test]
    async fn startup_cleanup_failure_does_not_activate_the_service() {
        let context = test_context(|_| {}).await;
        let crate::test_support::TestContext { _temp_dir, state } = context;
        let config = state.config.clone();
        drop(state);
        // An orphan which cannot be unlinked used to be silently ignored,
        // allowing the service to activate with unfinished recovery.
        std::fs::create_dir(config.data_dir.join("segments/unremovable.seg")).unwrap();
        let error = tokio::time::timeout(
            Duration::from_secs(10),
            run_with_config(config, crate::node_location::NodeLocation::default(), None),
        )
        .await
        .unwrap()
        .unwrap_err();
        assert!(
            error.contains("failed to sweep orphaned segments"),
            "{error}"
        );
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn startup_drain_process_child() {
        let Ok(signal) = std::env::var("KURA_TEST_APP_STARTUP_SIGNAL") else {
            return;
        };
        tracing_subscriber::fmt().with_ansi(false).init();
        AFTER_CLEANUP.set(tokio::sync::Notify::new()).unwrap();
        let context = test_context(|_| {}).await;
        let crate::test_support::TestContext { _temp_dir, state } = context;
        let config = state.config.clone();
        drop(state);
        std::fs::write(config.data_dir.join("segments/orphan.seg"), b"orphan").unwrap();
        let metrics = Metrics::new(config.region.clone(), config.tenant_id.clone());
        let runtime = RuntimeState::new();
        let mut bootstrap = Bootstrap::start(
            "127.0.0.1:0".parse().unwrap(),
            metrics.clone(),
            runtime.clone(),
        )
        .await
        .unwrap();
        let mut running = Box::pin(run_with_bootstrap(
            config.clone(),
            None,
            metrics.clone(),
            runtime.clone(),
            &mut bootstrap,
        ));
        // Stop polling the application at the real cleanup phase, while the
        // bootstrap signal task continues to run. Startup waits on
        // AFTER_CLEANUP there: a sweep that finished within one poll used to
        // run on into the memory baseline, which fails in a guest whose
        // /sys/fs/cgroup is the root cgroup.
        tokio::time::timeout(
            Duration::from_secs(10),
            std::future::poll_fn(|cx| {
                if let Poll::Ready(result) = running.as_mut().poll(cx) {
                    panic!("application exited before recovery: {result:?}");
                }
                if metrics
                    .render()
                    .lines()
                    .any(|line| line == "kura_startup_recovery_phase 2")
                {
                    Poll::Ready(())
                } else {
                    Poll::Pending
                }
            }),
        )
        .await
        .unwrap();
        assert_eq!(
            unsafe { libc::kill(std::process::id() as libc::pid_t, signal.parse().unwrap()) },
            0
        );
        tokio::time::timeout(Duration::from_secs(10), async {
            while !runtime.is_draining() {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        AFTER_CLEANUP.get().unwrap().notify_one();
        tokio::time::timeout(Duration::from_secs(10), &mut running)
            .await
            .unwrap()
            .unwrap();
        drop(running);
        assert!(
            metrics
                .render()
                .lines()
                .any(|line| line == "kura_startup_recovery_phase 2")
        );
        // Successful interruption must close the store and release its writer lock.
        let _lock = DataDirLock::acquire(&config.data_dir).unwrap();
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn startup_drain_exits_cleanly_without_reporting_a_failure() {
        for signal in [libc::SIGUSR1, libc::SIGTERM, libc::SIGINT] {
            let log = tempfile::NamedTempFile::new().unwrap();
            let mut child = std::process::Command::new(std::env::current_exe().unwrap())
                .args([
                    "--exact",
                    "app::tests::startup_drain_process_child",
                    "--nocapture",
                ])
                .env("KURA_TEST_APP_STARTUP_SIGNAL", signal.to_string())
                .stdout(log.as_file().try_clone().unwrap())
                .stderr(log.as_file().try_clone().unwrap())
                .spawn()
                .unwrap();
            let deadline = Instant::now() + Duration::from_secs(30);
            let status = loop {
                if let Some(status) = child.try_wait().unwrap() {
                    break status;
                }
                if Instant::now() >= deadline {
                    let _ = child.kill();
                    let _ = child.wait();
                    panic!(
                        "startup drain child timed out for signal {signal}: {}",
                        std::fs::read_to_string(log.path()).unwrap()
                    );
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            };
            let logs = std::fs::read_to_string(log.path()).unwrap();
            assert!(status.success(), "signal {signal}: {logs}");
            assert!(logs.contains("kura.startup.interrupted"), "{logs}");
            assert!(!logs.contains("kura.runtime.failed"), "{logs}");
            assert!(!logs.contains("phase=Failed"), "{logs}");
        }
    }

    #[test]
    fn a_write_that_outlives_the_drain_does_not_force_an_index_rebuild() {
        let runtime = tokio::runtime::Runtime::new().unwrap();
        let (_temp_dir, state) = runtime.block_on(async {
            let crate::test_support::TestContext { _temp_dir, state } = test_context(|_| {}).await;
            (_temp_dir, state)
        });
        let config = state.config.clone();
        assert!(state.store.run_backfill_index_build().unwrap());
        state
            .store
            .stamp_backfill_maintained_seq_clean_shutdown()
            .unwrap();

        let (started_tx, started) = std::sync::mpsc::channel();
        let (wrote_tx, wrote) = std::sync::mpsc::channel();
        let store = state.store.clone();
        runtime.spawn_blocking(move || {
            started_tx.send(()).unwrap();
            std::thread::sleep(Duration::from_millis(100));
            wrote_tx
                .send(store.clear_sync_cursor("http://peer"))
                .unwrap();
        });
        started.recv().unwrap();
        StoppedNode { state }.finish(runtime);
        wrote
            .try_recv()
            .expect("the late write should finish before the node does")
            .expect("the late write should succeed");

        let runtime = tokio::runtime::Runtime::new().unwrap();
        let _entered = runtime.enter();
        let metrics = Metrics::new(config.region.clone(), config.tenant_id.clone());
        let io = IoController::new(
            metrics.clone(),
            config.file_descriptor_pool_size,
            Duration::from_secs(5),
            vec![config.tmp_dir.clone(), config.data_dir.clone()],
        )
        .unwrap();
        let memory = MemoryController::with_anon_budget(
            metrics,
            config.memory_limit_bytes,
            config.memory_soft_limit_bytes,
            config.memory_hard_limit_bytes,
            config.anon_admission_budget_bytes(),
        );
        let store = Store::open(&config, io, memory).unwrap();
        assert!(store.backfill_index_built());
    }

    #[tokio::test]
    async fn startup_failure_is_not_hidden_by_a_pending_drain() {
        let context = test_context(|_| {}).await;
        // Retain the first writer's lock so startup really fails even though a
        // shutdown is also pending. Only an explicit interruption is successful.
        let config = context.state.config.clone();
        let metrics = Metrics::new(config.region.clone(), config.tenant_id.clone());
        let runtime = RuntimeState::new();
        let mut bootstrap = Bootstrap::start(
            "127.0.0.1:0".parse().unwrap(),
            metrics.clone(),
            runtime.clone(),
        )
        .await
        .unwrap();
        runtime.request_drain();
        let error = run_with_bootstrap(config, None, metrics.clone(), runtime, &mut bootstrap)
            .await
            .unwrap_err();
        assert!(error.contains("writer"), "{error}");
        assert!(
            metrics
                .render()
                .lines()
                .any(|line| line == "kura_startup_recovery_phase 5")
        );
    }

    #[test]
    fn http_builder_accepts_http1_and_http2() {
        let mut builder = HttpBuilder::new(TokioExecutor::new());

        configure_http_builder(&mut builder);

        // The co-hosted listener must accept HTTP/1.1 (HTTP cache clients) and
        // HTTP/2 (h2c REAPI gRPC) on the same socket.
        assert!(builder.is_http1_available());
        assert!(builder.is_http2_available());
    }

    /// In-memory transport that behaves like the production socket: it reports
    /// vectored-write support, so hyper's HTTP/1.1 connection picks the same
    /// queued write strategy it uses for `TcpStream` and TLS streams.
    struct VectoredDuplex(tokio::io::DuplexStream);

    impl tokio::io::AsyncRead for VectoredDuplex {
        fn poll_read(
            mut self: Pin<&mut Self>,
            cx: &mut std::task::Context<'_>,
            buf: &mut tokio::io::ReadBuf<'_>,
        ) -> Poll<std::io::Result<()>> {
            Pin::new(&mut self.0).poll_read(cx, buf)
        }
    }

    impl tokio::io::AsyncWrite for VectoredDuplex {
        fn poll_write(
            mut self: Pin<&mut Self>,
            cx: &mut std::task::Context<'_>,
            buf: &[u8],
        ) -> Poll<std::io::Result<usize>> {
            Pin::new(&mut self.0).poll_write(cx, buf)
        }

        fn poll_write_vectored(
            mut self: Pin<&mut Self>,
            cx: &mut std::task::Context<'_>,
            bufs: &[std::io::IoSlice<'_>],
        ) -> Poll<std::io::Result<usize>> {
            let Some(buf) = bufs.iter().find(|buf| !buf.is_empty()) else {
                return Poll::Ready(Ok(0));
            };
            Pin::new(&mut self.0).poll_write(cx, buf)
        }

        fn is_write_vectored(&self) -> bool {
            true
        }

        fn poll_flush(
            mut self: Pin<&mut Self>,
            cx: &mut std::task::Context<'_>,
        ) -> Poll<std::io::Result<()>> {
            Pin::new(&mut self.0).poll_flush(cx)
        }

        fn poll_shutdown(
            mut self: Pin<&mut Self>,
            cx: &mut std::task::Context<'_>,
        ) -> Poll<std::io::Result<()>> {
            Pin::new(&mut self.0).poll_shutdown(cx)
        }
    }

    const STALLED_CLIENT_TRANSPORT_BYTES: usize = 1024;

    /// Bytes hyper pulls from a response body over HTTP/1.1, configured the
    /// way the production listener is, for a client that never reads. The
    /// transport holds exactly `STALLED_CLIENT_TRANSPORT_BYTES`, so everything
    /// past that sits in hyper's own write queue.
    async fn http1_body_bytes_pulled_for_a_stalled_client() -> usize {
        use std::{
            convert::Infallible,
            sync::atomic::{AtomicUsize, Ordering},
        };
        use tokio::io::AsyncWriteExt as _;

        let (mut client, server) = tokio::io::duplex(STALLED_CLIENT_TRANSPORT_BYTES);
        let pulled = Arc::new(AtomicUsize::new(0));
        let counted = Arc::clone(&pulled);
        let service =
            hyper::service::service_fn(move |_request: hyper::Request<hyper::body::Incoming>| {
                let counted = Arc::clone(&counted);
                async move {
                    let body = futures_util::stream::unfold((), move |()| {
                        let counted = Arc::clone(&counted);
                        async move {
                            counted.fetch_add(RESPONSE_STREAM_MIN_CHUNK_BYTES, Ordering::SeqCst);
                            let chunk =
                                bytes::Bytes::from(vec![b'x'; RESPONSE_STREAM_MIN_CHUNK_BYTES]);
                            Some((Ok::<_, Infallible>(hyper::body::Frame::data(chunk)), ()))
                        }
                    });
                    Ok::<_, Infallible>(hyper::Response::new(http_body_util::StreamBody::new(body)))
                }
            });
        let mut builder = HttpBuilder::new(TokioExecutor::new());
        configure_http_builder(&mut builder);
        tokio::spawn(async move {
            let _ = builder
                .serve_connection(
                    hyper_util::rt::TokioIo::new(VectoredDuplex(server)),
                    service,
                )
                .await;
        });
        client
            .write_all(b"GET /artifact HTTP/1.1\r\nHost: kura\r\n\r\n")
            .await
            .expect("send request");
        sleep(Duration::from_millis(500)).await;
        drop(client);
        pulled.load(Ordering::SeqCst)
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn http1_send_queue_stays_within_the_charged_send_buffer() {
        let pulled = http1_body_bytes_pulled_for_a_stalled_client().await;
        let queued = pulled.saturating_sub(STALLED_CLIENT_TRANSPORT_BYTES);

        // Response streams charge `RESPONSE_STREAM_SEND_BUFFER_BYTES` for the
        // transport buffer plus their live reader chunks; hyper may hold one
        // more chunk in flight past the cap.
        let charged = RESPONSE_STREAM_SEND_BUFFER_BYTES + RESPONSE_STREAM_MIN_CHUNK_BYTES * 2;
        assert!(
            queued <= charged,
            "hyper queued {queued} bytes for a stalled HTTP/1.1 client, more than the \
             {charged} bytes a response stream is charged"
        );
    }

    #[test]
    fn container_limit_validation_rejects_an_oversized_runtime_budget() {
        let memory = MemoryController::with_runtime_limit(
            Metrics::new("eu-west".into(), "tenant".into()),
            256,
            179,
            217,
        );
        let error = validate_container_memory_limit(
            &memory,
            crate::memory::ContainerMemoryPressureSample {
                current_bytes: 100,
                pressure_bytes: 100,
                working_set_bytes: 100,
                reclaimable_inactive_file_bytes: 0,
                limit_bytes: Some(200),
            },
        )
        .expect_err("the runtime budget must fit the enforced limit");

        assert!(error.contains("runtime memory limit"));
    }

    #[test]
    fn container_limit_validation_accepts_bounded_and_unlimited_groups() {
        let memory = MemoryController::with_runtime_limit(
            Metrics::new("eu-west".into(), "tenant".into()),
            256,
            179,
            217,
        );
        for limit_bytes in [Some(256), None] {
            validate_container_memory_limit(
                &memory,
                crate::memory::ContainerMemoryPressureSample {
                    current_bytes: 100,
                    pressure_bytes: 100,
                    working_set_bytes: 100,
                    reclaimable_inactive_file_bytes: 0,
                    limit_bytes,
                },
            )
            .expect("the runtime budget should fit the container limit");
        }
    }

    #[cfg(not(target_env = "msvc"))]
    #[test]
    fn jemalloc_stats_snapshot_reads_live_allocator_stats() {
        // Hold a sizeable allocation so `allocated` is unambiguously non-zero
        // when we sample, exercising the real mallctl path (epoch refresh +
        // typed stat reads) rather than the hardcoded render-test values.
        let ballast: Vec<u8> = vec![7u8; 8 * 1024 * 1024];
        let stats = jemalloc_stats_snapshot().expect("jemalloc stats available under jemalloc");
        assert!(stats.allocated_bytes > 0);
        assert!(stats.resident_bytes >= stats.allocated_bytes);
        drop(ballast);
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn resident_rss_splits_into_anon_and_file() {
        let status = "VmSize:\t 4194304 kB\n\
             VmRSS:\t 1048576 kB\n\
             RssAnon:\t  786432 kB\n\
             RssFile:\t  262144 kB\n\
             RssShmem:\t       0 kB\n";
        assert_eq!(parse_status_memory_kib(status, "RssAnon:"), Some(786_432));
        assert_eq!(parse_status_memory_kib(status, "RssFile:"), Some(262_144));

        // The live process snapshot must also carry the split, and the two
        // resident classes can never exceed total VmRSS (VmRSS = anon + file +
        // shmem), which is the invariant a dashboard subtracting them relies on.
        let snapshot = process_memory_snapshot().expect("linux process snapshot");
        let anon = snapshot
            .resident_anon_bytes
            .expect("RssAnon present on kernels >= 4.5");
        let file = snapshot
            .resident_file_bytes
            .expect("RssFile present on kernels >= 4.5");
        assert!(anon > 0);
        assert!(anon + file <= snapshot.resident_bytes);
    }

    // End-to-end proof that the co-hosted listener dispatches by path: an HTTP
    // cache probe and a REAPI gRPC call both succeed against the same port. This
    // is the behavior the co-hosted port exists to provide — a client that
    // derives its gRPC target from the single cache URL reaches REAPI, not the
    // plain-HTTP listener.
    #[tokio::test]
    async fn cohosted_listener_serves_http_and_grpc() {
        use bazel_remote_apis::build::bazel::remote::execution::v2::{
            GetCapabilitiesRequest, capabilities_client::CapabilitiesClient,
        };

        let context = test_context(|_| {}).await;
        let state = context.state.clone();

        // The production serving path: the accelerated per-connection loop
        // (nodelay, aging, drain), with non-accelerable requests on hyper.
        let listener = tokio::net::TcpListener::bind(SocketAddr::from((Ipv4Addr::LOCALHOST, 0)))
            .await
            .expect("bind co-hosted test listener");
        let addr = listener.local_addr().expect("co-hosted listener address");
        let (shutdown_tx, shutdown_rx) = watch::channel(false);
        let server = tokio::spawn(accelerated_file_serving::serve_public_http(
            listener,
            cohosted_router(state.clone(), crate::reapi::routes(state.clone())),
            state.clone(),
            state.config.accelerated_file_serving.clone(),
            shutdown_rx,
            public_drain_signal(state.runtime.clone()),
            configure_http_builder,
            accelerated_file_serving::ConnectionErrorLog::Debug,
        ));

        // HTTP cache surface answers on the co-hosted port.
        let http = reqwest::Client::new()
            .get(format!("http://{addr}/up"))
            .send()
            .await
            .expect("co-hosted port should answer the HTTP /up probe");
        assert_eq!(http.status(), reqwest::StatusCode::OK);

        // Unmatched plain-HTTP paths must 404, not fall into tonic's
        // grpc-Unimplemented fallback (internal routes only exist on the
        // internal listener).
        let internal = reqwest::Client::new()
            .get(format!("http://{addr}/_internal/status"))
            .send()
            .await
            .expect("co-hosted port should answer unmatched HTTP paths");
        assert_eq!(internal.status(), reqwest::StatusCode::NOT_FOUND);

        // gRPC requests to unknown services keep the tonic semantics:
        // HTTP 200 with grpc-status Unimplemented.
        let unknown_grpc = reqwest::Client::builder()
            .http2_prior_knowledge()
            .build()
            .expect("build h2c client")
            .post(format!("http://{addr}/unknown.Service/Method"))
            .header("content-type", "application/grpc")
            .send()
            .await
            .expect("co-hosted port should answer unknown gRPC services");
        assert_eq!(unknown_grpc.status(), reqwest::StatusCode::OK);
        assert_eq!(
            unknown_grpc
                .headers()
                .get("grpc-status")
                .and_then(|value| value.to_str().ok()),
            Some("12"),
            "unknown gRPC service should map to grpc-status Unimplemented"
        );

        // REAPI gRPC (h2c) answers on the same port.
        let mut grpc_client = None;
        for _ in 0..50 {
            match tonic::transport::Endpoint::from_shared(format!("http://{addr}"))
                .expect("valid gRPC endpoint")
                .connect()
                .await
            {
                Ok(channel) => {
                    // Warm the page cache before checking the resident path.
                    let eligible = assert_blob_reads_are_byte_exact(channel.clone()).await;
                    let before = mapped_serves(&state.metrics);
                    assert_blob_reads_are_byte_exact(channel.clone()).await;
                    assert_eq!(
                        mapped_serves(&state.metrics) - before,
                        if cfg!(target_os = "linux") {
                            eligible
                        } else {
                            0
                        }
                    );
                    grpc_client = Some(CapabilitiesClient::new(channel));
                    break;
                }
                Err(_) => tokio::time::sleep(Duration::from_millis(20)).await,
            }
        }
        let mut grpc_client =
            grpc_client.expect("co-hosted port should accept gRPC (h2c) connections");
        let capabilities = grpc_client
            .get_capabilities(GetCapabilitiesRequest {
                instance_name: String::new(),
            })
            .await
            .expect("co-hosted port should answer REAPI GetCapabilities")
            .into_inner();
        assert!(
            capabilities.cache_capabilities.is_some(),
            "REAPI GetCapabilities over the co-hosted port should return cache capabilities"
        );

        shutdown_tx.send(true).expect("signal shutdown");
        let _ = server.await;
    }

    #[tokio::test]
    async fn planned_retirement_finishes_http1_response_before_closing() {
        use http_body_util::{BodyExt, Empty};
        use hyper_util::rt::TokioIo;
        let context = test_context(|_| {}).await;
        let state = context.state.clone();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let (shutdown, shutdown_rx) = watch::channel(false);
        let server = tokio::spawn(accelerated_file_serving::serve_public_http(
            listener,
            crate::http::public_router(state.clone()),
            state.clone(),
            state.config.accelerated_file_serving.clone(),
            shutdown_rx,
            public_drain_signal(state.runtime.clone()),
            configure_http_builder,
            accelerated_file_serving::ConnectionErrorLog::Debug,
        ));
        let stream = tokio::net::TcpStream::connect(address).await.unwrap();
        let (mut sender, connection) = hyper::client::conn::http1::handshake(TokioIo::new(stream))
            .await
            .unwrap();
        let connection = tokio::spawn(connection);
        let request = || {
            hyper::Request::builder()
                .uri("/up")
                .header("host", "localhost")
                .body(Empty::<bytes::Bytes>::new())
                .unwrap()
        };
        let response = sender.send_request(request()).await.unwrap();
        assert_eq!(response.status(), 200);
        response.into_body().collect().await.unwrap();
        assert_eq!(state.runtime.retire_public_connections(), 1);
        let response = sender
            .send_request(request())
            .await
            .expect("retirement must finish the next response, not reset it");
        assert_eq!(response.status(), 200);
        assert_eq!(response.headers()["connection"], "close");
        response.into_body().collect().await.unwrap();
        tokio::time::timeout(Duration::from_secs(2), connection)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        assert_eq!(state.runtime.retire_public_connections(), 0);
        assert!(!state.runtime.is_draining());
        shutdown.send(true).unwrap();
        server.await.unwrap().unwrap();
    }

    // Retirement must not wait for the five-minute connection age: an h2c
    // connection in the retired cohort gets a GOAWAY, finishes the stream it
    // is serving, and closes, on the co-hosted and gateway gRPC listeners.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn planned_retirement_recycles_http2_connections_after_in_flight_streams() {
        use axum::{body::Body, http::Request, routing::get};
        use hyper_util::rt::{TokioExecutor, TokioIo};

        for gateway in [false, true] {
            let context = test_context(|_| {}).await;
            let state = context.state.clone();
            let serving_config = if gateway {
                gateway_grpc_serving_config(&state.config)
            } else {
                state.config.accelerated_file_serving.clone()
            };
            let (release_tx, release_rx) = watch::channel(false);
            let router = axum::Router::new().route(
                "/slow",
                get(move || {
                    let mut release = release_rx.clone();
                    async move {
                        let _ = release.wait_for(|released| *released).await;
                        "done"
                    }
                }),
            );
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let address = listener.local_addr().unwrap();
            let (shutdown, shutdown_rx) = watch::channel(false);
            let server = tokio::spawn(accelerated_file_serving::serve_public_http(
                listener,
                router,
                state.clone(),
                serving_config,
                shutdown_rx,
                public_drain_signal(state.runtime.clone()),
                configure_http_builder,
                accelerated_file_serving::ConnectionErrorLog::Debug,
            ));
            let stream = tokio::net::TcpStream::connect(address).await.unwrap();
            let (mut sender, connection) =
                hyper::client::conn::http2::handshake(TokioExecutor::new(), TokioIo::new(stream))
                    .await
                    .unwrap();
            let connection = tokio::spawn(connection);
            let in_flight = tokio::spawn(
                sender.send_request(
                    Request::builder()
                        .uri(format!("http://{address}/slow"))
                        .body(Body::empty())
                        .unwrap(),
                ),
            );
            tokio::time::sleep(Duration::from_millis(100)).await;
            assert!(!in_flight.is_finished());

            assert_eq!(state.runtime.retire_public_connections(), 1);
            tokio::time::sleep(Duration::from_millis(100)).await;
            assert_eq!(
                state.runtime.retire_public_connections(),
                1,
                "the in-flight stream keeps its connection open"
            );
            release_tx.send_replace(true);
            let response = in_flight
                .await
                .unwrap()
                .expect("the in-flight stream completes after the GOAWAY");
            assert_eq!(response.status(), 200);
            let body = http_body_util::BodyExt::collect(response.into_body())
                .await
                .unwrap()
                .to_bytes();
            assert_eq!(&body[..], b"done");
            tokio::time::timeout(Duration::from_secs(5), async {
                while state.runtime.retire_public_connections() != 0 {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            })
            .await
            .expect("the retired HTTP/2 cohort reaches zero before the connection age limit");
            let closed = tokio::time::timeout(Duration::from_secs(5), connection)
                .await
                .expect("the client sees the connection close")
                .unwrap();
            assert!(closed.is_ok(), "clean GOAWAY close: {closed:?}");
            assert!(!state.runtime.is_draining());
            shutdown.send(true).unwrap();
            server.await.unwrap().unwrap();
        }
    }

    // A Kura pod drains (preStop's SIGUSR1) well before it terminates, and
    // refuses every request in between. An HTTP/2 connection that was open
    // when the drain began must get a GOAWAY right then, so the gRPC channel
    // on it reconnects to a serving replica instead of spending the whole
    // drain on refusals, while the listener keeps accepting until termination.
    #[tokio::test]
    async fn draining_recycles_open_connections_before_termination() {
        use axum::{body::Body, http::Request};
        use hyper_util::rt::{TokioExecutor, TokioIo};

        let context = test_context(|_| {}).await;
        let state = context.state.clone();

        let listener = tokio::net::TcpListener::bind(SocketAddr::from((Ipv4Addr::LOCALHOST, 0)))
            .await
            .expect("bind co-hosted test listener");
        let addr = listener.local_addr().expect("co-hosted listener address");
        let (shutdown_tx, shutdown_rx) = watch::channel(false);
        let server = tokio::spawn(accelerated_file_serving::serve_public_http(
            listener,
            cohosted_router(state.clone(), crate::reapi::routes(state.clone())),
            state.clone(),
            state.config.accelerated_file_serving.clone(),
            shutdown_rx,
            public_drain_signal(state.runtime.clone()),
            configure_http_builder,
            accelerated_file_serving::ConnectionErrorLog::Debug,
        ));

        let h2c = |addr: SocketAddr| async move {
            let stream = tokio::net::TcpStream::connect(addr)
                .await
                .expect("connect to the co-hosted listener");
            hyper::client::conn::http2::handshake(TokioExecutor::new(), TokioIo::new(stream))
                .await
                .expect("h2c handshake")
        };
        let up = |addr: SocketAddr| {
            Request::builder()
                .uri(format!("http://{addr}/up"))
                .body(Body::empty())
                .expect("build /up request")
        };

        let (mut open_before_drain, connection) = h2c(addr).await;
        let open_before_drain_connection = tokio::spawn(connection);
        let response = open_before_drain
            .send_request(up(addr))
            .await
            .expect("request before the drain succeeds");
        assert_eq!(response.status(), axum::http::StatusCode::OK);

        assert!(state.runtime.request_drain());

        let closed = tokio::time::timeout(Duration::from_secs(5), open_before_drain_connection)
            .await
            .expect("a connection open when the drain began should get a GOAWAY")
            .expect("client connection task");
        assert!(
            closed.is_ok(),
            "the connection should close cleanly through GOAWAY: {closed:?}"
        );

        // A stale endpoint list can still route a new connection here during
        // the drain. It is accepted and kept, so its requests are refused with
        // a status rather than failing on a closed connection.
        let (mut opened_during_drain, connection) = h2c(addr).await;
        let opened_during_drain_connection = tokio::spawn(connection);
        let response = opened_during_drain
            .send_request(up(addr))
            .await
            .expect("a connection opened during the drain is still served");
        assert_eq!(response.status(), axum::http::StatusCode::OK);
        assert!(!opened_during_drain_connection.is_finished());

        shutdown_tx.send(true).expect("signal termination");
        let closed = tokio::time::timeout(Duration::from_secs(5), opened_during_drain_connection)
            .await
            .expect("termination should recycle connections opened during the drain")
            .expect("client connection task");
        assert!(closed.is_ok(), "clean GOAWAY at termination: {closed:?}");
        let _ = server.await;
    }

    #[tokio::test]
    async fn gateway_grpc_listener_serves_grpc_and_refuses_http() {
        use bazel_remote_apis::build::bazel::remote::execution::v2::{
            GetCapabilitiesRequest, capabilities_client::CapabilitiesClient,
        };

        let context = test_context(|_| {}).await;
        let state = context.state.clone();

        let listener = tokio::net::TcpListener::bind(SocketAddr::from((Ipv4Addr::LOCALHOST, 0)))
            .await
            .expect("bind gateway gRPC test listener");
        let addr = listener
            .local_addr()
            .expect("gateway gRPC listener address");
        let (shutdown_tx, shutdown_rx) = watch::channel(false);
        let server = tokio::spawn(accelerated_file_serving::serve_public_http(
            listener,
            gateway_grpc_router(crate::reapi::routes(state.clone())),
            state.clone(),
            gateway_grpc_serving_config(&state.config),
            shutdown_rx,
            public_drain_signal(state.runtime.clone()),
            configure_http_builder,
            accelerated_file_serving::ConnectionErrorLog::Debug,
        ));

        let http = reqwest::Client::new()
            .get(format!("http://{addr}/up"))
            .send()
            .await
            .expect("gateway gRPC port should answer plain HTTP");
        assert_eq!(http.status(), reqwest::StatusCode::NOT_FOUND);

        let mut grpc_client = None;
        for _ in 0..50 {
            match tonic::transport::Endpoint::from_shared(format!("http://{addr}"))
                .expect("valid gRPC endpoint")
                .connect()
                .await
            {
                Ok(channel) => {
                    grpc_client = Some(CapabilitiesClient::new(channel));
                    break;
                }
                Err(_) => tokio::time::sleep(Duration::from_millis(20)).await,
            }
        }
        let mut grpc_client =
            grpc_client.expect("gateway gRPC port should accept gRPC (h2c) connections");
        let capabilities = grpc_client
            .get_capabilities(GetCapabilitiesRequest {
                instance_name: String::new(),
            })
            .await
            .expect("gateway gRPC port should answer REAPI GetCapabilities")
            .into_inner();
        assert!(
            capabilities.cache_capabilities.is_some(),
            "REAPI GetCapabilities over the gateway gRPC port should return cache capabilities"
        );

        shutdown_tx.send(true).expect("signal shutdown");
        let _ = server.await;
    }

    #[derive(Clone, Copy)]
    struct ConnectionShardingSample {
        requests_per_second: f64,
        p50_us: u64,
        p95_us: u64,
        p99_us: u64,
    }

    async fn run_connection_sharding_sample(
        channels: &[tonic::transport::Channel],
        resource_name: Arc<str>,
        request_count: usize,
        concurrency: usize,
        expected_bytes: usize,
    ) -> ConnectionShardingSample {
        use bazel_remote_apis::google::bytestream::{
            ReadRequest, byte_stream_client::ByteStreamClient,
        };
        use futures_util::StreamExt as _;

        let started_at = Instant::now();
        let mut latencies = futures_util::stream::iter(0..request_count)
            .map(|index| {
                let channel = channels[index % channels.len()].clone();
                let resource_name = resource_name.clone();
                async move {
                    let request_started_at = Instant::now();
                    let mut responses = ByteStreamClient::new(channel)
                        .read(ReadRequest {
                            resource_name: resource_name.as_ref().to_owned(),
                            read_offset: 0,
                            read_limit: 0,
                        })
                        .await
                        .expect("benchmark read should start")
                        .into_inner();
                    let mut received_bytes = 0_usize;
                    while let Some(response) = responses
                        .message()
                        .await
                        .expect("benchmark response should decode")
                    {
                        received_bytes = received_bytes.saturating_add(response.data.len());
                    }
                    assert_eq!(received_bytes, expected_bytes);
                    request_started_at.elapsed().as_micros() as u64
                }
            })
            .buffer_unordered(concurrency)
            .collect::<Vec<_>>()
            .await;
        let elapsed = started_at.elapsed();
        latencies.sort_unstable();
        let percentile = |percent: usize| {
            let index = latencies
                .len()
                .saturating_mul(percent)
                .div_ceil(100)
                .saturating_sub(1)
                .min(latencies.len().saturating_sub(1));
            latencies[index]
        };
        ConnectionShardingSample {
            requests_per_second: request_count as f64 / elapsed.as_secs_f64(),
            p50_us: percentile(50),
            p95_us: percentile(95),
            p99_us: percentile(99),
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 8)]
    #[ignore = "performance benchmark run manually"]
    async fn bytestream_connection_sharding_benchmark() {
        use sha2::{Digest as _, Sha256};

        use crate::{artifact::producer::ArtifactProducer, utils::blob_key};

        const BLOB_BYTES: usize = 256 * 1024;
        const CONCURRENCY: usize = 512;
        const CONNECTION_COUNTS: [usize; 4] = [1, 2, 4, 8];
        const REQUESTS_PER_SAMPLE: usize = 10_000;
        const SAMPLE_COUNT: usize = 3;
        const GIBIBYTE: u64 = 1024 * 1024 * 1024;

        let context = test_context(|config| {
            config.memory_limit_bytes = 4 * GIBIBYTE;
            config.memory_soft_limit_bytes = 2 * GIBIBYTE;
            config.memory_hard_limit_bytes = 3 * GIBIBYTE;
        })
        .await;
        let blob = vec![0x5a; BLOB_BYTES];
        let hash = hex::encode(Sha256::digest(&blob));
        context
            .state
            .store
            .persist_artifact_from_bytes(
                ArtifactProducer::Reapi,
                "default",
                &blob_key(&format!("{hash}/{BLOB_BYTES}")),
                "application/octet-stream",
                &blob,
            )
            .await
            .expect("benchmark blob should persist");

        let listener = tokio::net::TcpListener::bind(SocketAddr::from((Ipv4Addr::LOCALHOST, 0)))
            .await
            .expect("bind benchmark listener");
        let addr = listener.local_addr().expect("benchmark listener address");
        let (shutdown_tx, shutdown_rx) = watch::channel(false);
        let state = context.state.clone();
        let server = tokio::spawn(accelerated_file_serving::serve_public_http(
            listener,
            cohosted_router(state.clone(), crate::reapi::routes(state.clone())),
            state.clone(),
            state.config.accelerated_file_serving.clone(),
            shutdown_rx,
            public_drain_signal(state.runtime.clone()),
            configure_http_builder,
            accelerated_file_serving::ConnectionErrorLog::Debug,
        ));

        let endpoint = format!("http://{addr}");
        let max_connections = *CONNECTION_COUNTS.last().expect("connection counts");
        let mut channels = Vec::with_capacity(max_connections);
        for _ in 0..max_connections {
            channels.push(
                tonic::transport::Endpoint::from_shared(endpoint.clone())
                    .expect("benchmark endpoint should be valid")
                    .connect()
                    .await
                    .expect("benchmark connection should open"),
            );
        }
        let resource_name: Arc<str> = Arc::from(format!("default/blobs/{hash}/{BLOB_BYTES}"));

        for channel in &channels {
            run_connection_sharding_sample(
                std::slice::from_ref(channel),
                resource_name.clone(),
                1,
                1,
                BLOB_BYTES,
            )
            .await;
        }

        let mut samples = [Vec::new(), Vec::new(), Vec::new(), Vec::new()];
        for sample_index in 0..SAMPLE_COUNT {
            let order: &[usize] = if sample_index % 2 == 0 {
                &[0, 1, 2, 3]
            } else {
                &[3, 2, 1, 0]
            };
            for &connection_index in order {
                let connection_count = CONNECTION_COUNTS[connection_index];
                samples[connection_index].push(
                    run_connection_sharding_sample(
                        &channels[..connection_count],
                        resource_name.clone(),
                        REQUESTS_PER_SAMPLE,
                        CONCURRENCY,
                        BLOB_BYTES,
                    )
                    .await,
                );
            }
        }

        let median = |values: &mut [f64]| {
            values.sort_unstable_by(f64::total_cmp);
            values[values.len() / 2]
        };
        let median_integer = |values: &mut [u64]| {
            values.sort_unstable();
            values[values.len() / 2]
        };
        let mut medians = Vec::with_capacity(CONNECTION_COUNTS.len());
        for (connection_count, connection_samples) in CONNECTION_COUNTS.into_iter().zip(samples) {
            let requests_per_second = median(
                &mut connection_samples
                    .iter()
                    .map(|sample| sample.requests_per_second)
                    .collect::<Vec<_>>(),
            );
            let p50_us = median_integer(
                &mut connection_samples
                    .iter()
                    .map(|sample| sample.p50_us)
                    .collect::<Vec<_>>(),
            );
            let p95_us = median_integer(
                &mut connection_samples
                    .iter()
                    .map(|sample| sample.p95_us)
                    .collect::<Vec<_>>(),
            );
            let p99_us = median_integer(
                &mut connection_samples
                    .iter()
                    .map(|sample| sample.p99_us)
                    .collect::<Vec<_>>(),
            );
            println!(
                "connection sharding benchmark: connections={connection_count} requests_per_second={requests_per_second:.3} p50_us={p50_us} p95_us={p95_us} p99_us={p99_us}"
            );
            medians.push(ConnectionShardingSample {
                requests_per_second,
                p50_us,
                p95_us,
                p99_us,
            });
        }

        let one_connection = medians[0].requests_per_second;
        let best_sharded = medians[1..]
            .iter()
            .map(|sample| sample.requests_per_second)
            .max_by(f64::total_cmp)
            .expect("at least one sharded sample");
        println!(
            "METRIC connection_sharding_speedup_ratio={:.6}",
            best_sharded / one_connection
        );
        for (connection_count, sample) in CONNECTION_COUNTS.into_iter().zip(medians) {
            println!(
                "METRIC connections_{connection_count}_requests_per_second={:.3}",
                sample.requests_per_second
            );
            println!(
                "METRIC connections_{connection_count}_p50_us={}",
                sample.p50_us
            );
            println!(
                "METRIC connections_{connection_count}_p95_us={}",
                sample.p95_us
            );
            println!(
                "METRIC connections_{connection_count}_p99_us={}",
                sample.p99_us
            );
        }

        shutdown_tx.send(true).expect("signal benchmark shutdown");
        server
            .await
            .expect("benchmark server task should finish")
            .expect("benchmark server should shut down cleanly");
    }

    // Same as above but over TLS (reusing the public cert): both HTTPS and REAPI
    // gRPC ride one TLS port, ALPN-negotiated (http/1.1 for HTTP, h2 for gRPC).
    #[tokio::test]
    async fn cohosted_listener_serves_http_and_grpc_over_tls() {
        use bazel_remote_apis::build::bazel::remote::execution::v2::{
            GetCapabilitiesRequest, capabilities_client::CapabilitiesClient,
        };

        let context = test_context(|_| {}).await;
        let state = context.state.clone();

        // Self-signed cert for "localhost", loaded through PublicTlsConfig so the
        // test exercises the real build_public_rustls_config path (ALPN + all).
        let cert = rcgen::generate_simple_self_signed(vec!["localhost".to_string()])
            .expect("generate self-signed cert");
        let cert_pem = cert.cert.pem();
        let key_pem = cert.signing_key.serialize_pem();
        let dir = tempfile::tempdir().expect("temp dir");
        let cert_path = dir.path().join("tls.crt");
        let key_path = dir.path().join("tls.key");
        std::fs::write(&cert_path, &cert_pem).expect("write cert");
        std::fs::write(&key_path, &key_pem).expect("write key");
        let public_tls = crate::config::PublicTlsConfig {
            cert_path,
            key_path,
        };
        let tls_config = crate::peer_tls::build_public_rustls_config(&public_tls)
            .await
            .expect("build public rustls config")
            .get_inner();

        // The production TLS serving path: rustls handshake in front of the
        // same per-connection hyper loop.
        let listener = tokio::net::TcpListener::bind(SocketAddr::from((Ipv4Addr::LOCALHOST, 0)))
            .await
            .expect("bind co-hosted TLS test listener");
        let addr = listener
            .local_addr()
            .expect("co-hosted TLS listener address");
        let (shutdown_tx, shutdown_rx) = watch::channel(false);
        let server = tokio::spawn(accelerated_file_serving::serve_public_tls(
            listener,
            cohosted_router(state.clone(), crate::reapi::routes(state.clone())),
            tls_config,
            state.runtime.clone(),
            shutdown_rx,
            public_drain_signal(state.runtime.clone()),
            configure_http_builder,
        ));

        // HTTPS cache surface answers on the co-hosted port.
        let http = reqwest::Client::builder()
            .add_root_certificate(
                reqwest::Certificate::from_pem(cert_pem.as_bytes()).expect("trust test cert"),
            )
            .resolve("localhost", addr)
            .build()
            .expect("build https client")
            .get(format!("https://localhost:{}/up", addr.port()))
            .send()
            .await
            .expect("co-hosted TLS port should answer HTTPS /up");
        assert_eq!(http.status(), reqwest::StatusCode::OK);

        // REAPI gRPC answers over TLS (ALPN h2) on the same port. Dial the IP and
        // pin the cert domain so the test never depends on localhost resolution.
        let client_tls = tonic::transport::ClientTlsConfig::new()
            .ca_certificate(tonic::transport::Certificate::from_pem(cert_pem.as_bytes()))
            .domain_name("localhost");
        let mut grpc_client = None;
        for _ in 0..50 {
            let endpoint = tonic::transport::Endpoint::from_shared(format!("https://{addr}"))
                .expect("valid gRPC endpoint")
                .tls_config(client_tls.clone())
                .expect("apply client tls");
            match endpoint.connect().await {
                Ok(channel) => {
                    assert_blob_reads_are_byte_exact(channel.clone()).await;
                    assert_eq!(mapped_serves(&state.metrics), 0, "TLS must send copies");
                    grpc_client = Some(CapabilitiesClient::new(channel));
                    break;
                }
                Err(_) => tokio::time::sleep(Duration::from_millis(20)).await,
            }
        }
        let mut grpc_client =
            grpc_client.expect("co-hosted TLS port should accept gRPC (h2 over TLS) connections");
        let capabilities = grpc_client
            .get_capabilities(GetCapabilitiesRequest {
                instance_name: String::new(),
            })
            .await
            .expect("co-hosted TLS port should answer REAPI GetCapabilities")
            .into_inner();
        assert!(
            capabilities.cache_capabilities.is_some(),
            "REAPI GetCapabilities over the co-hosted TLS port should return cache capabilities"
        );

        shutdown_tx.send(true).expect("signal shutdown");
        let _ = server.await;
    }

    /// Uploads blobs around the size where the transport changes how it sends
    /// them, reads each back whole, as a range and in a batch, and checks every
    /// byte. One sits exactly on the size a read needs to be sent from the
    /// mapped segment, the next has a last HTTP/2 frame shorter than what the
    /// library copies into a frame header, and the last is longer than the
    /// transport's write queue. Returns how many of the reads were that large.
    async fn assert_blob_reads_are_byte_exact(channel: tonic::transport::Channel) -> u64 {
        use bazel_remote_apis::build::bazel::remote::execution::v2::{
            BatchReadBlobsRequest, BatchUpdateBlobsRequest, Digest,
            batch_update_blobs_request::Request as BatchUpdateBlobsItem,
            content_addressable_storage_client::ContentAddressableStorageClient,
        };
        use bazel_remote_apis::google::bytestream::{
            ReadRequest, byte_stream_client::ByteStreamClient,
        };
        use sha2::{Digest as _, Sha256};

        /// From this size up, a plaintext read is sent from the mapped segment.
        const MAPPED_MIN_BYTES: usize = 16 * 1024;
        // What each ranged read leaves out at both ends of its blob.
        let (prefix, suffix) = (100, 200);
        // Put the copy last: on filesystems without RWF_NOWAIT it sends the
        // rest of the batch to the blocking reader.
        let sizes = [
            MAPPED_MIN_BYTES,
            MAPPED_MIN_BYTES + 7,
            MAPPED_MIN_BYTES + prefix + suffix,
            200_000,
            1024 * 1024 + 3,
            MAPPED_MIN_BYTES - 1,
        ];
        let blobs: Vec<Vec<u8>> = sizes
            .iter()
            .enumerate()
            .map(|(index, &size)| (0..size).map(|byte| (byte * 31 + index) as u8).collect())
            .collect();
        let digests: Vec<Digest> = blobs
            .iter()
            .map(|blob| Digest {
                hash: hex::encode(Sha256::digest(blob)),
                size_bytes: blob.len() as i64,
            })
            .collect();

        let mut cas = ContentAddressableStorageClient::new(channel.clone());
        let updated = cas
            .batch_update_blobs(BatchUpdateBlobsRequest {
                instance_name: "default".into(),
                requests: blobs
                    .iter()
                    .zip(&digests)
                    .map(|(blob, digest)| BatchUpdateBlobsItem {
                        digest: Some(digest.clone()),
                        data: blob.clone(),
                        ..Default::default()
                    })
                    .collect(),
                ..Default::default()
            })
            .await
            .expect("BatchUpdateBlobs should answer")
            .into_inner();
        assert_eq!(updated.responses.len(), digests.len());
        for (response, digest) in updated.responses.iter().zip(&digests) {
            assert_eq!(
                response.digest.as_ref().map(|digest| digest.hash.as_str()),
                Some(digest.hash.as_str())
            );
            assert_eq!(response.status.as_ref().map_or(0, |status| status.code), 0);
        }

        let mut byte_stream = ByteStreamClient::new(channel);
        for ((blob, digest), &size) in blobs.iter().zip(&digests).zip(&sizes) {
            let whole = 0..blob.len();
            let ranged = prefix..blob.len() - suffix;
            for range in [whole, ranged] {
                let mut responses = byte_stream
                    .read(ReadRequest {
                        resource_name: format!(
                            "default/blobs/{}/{}",
                            digest.hash, digest.size_bytes
                        ),
                        read_offset: range.start as i64,
                        read_limit: if range.start == 0 {
                            0
                        } else {
                            range.len() as i64
                        },
                    })
                    .await
                    .expect("ByteStream.Read should start")
                    .into_inner();
                let mut received = Vec::with_capacity(range.len());
                while let Some(response) = responses
                    .message()
                    .await
                    .expect("a ByteStream.Read chunk should decode")
                {
                    received.extend_from_slice(&response.data);
                }
                assert_eq!(
                    received,
                    blob[range.clone()].to_vec(),
                    "a {size}-byte blob read from {} for {} bytes",
                    range.start,
                    range.len()
                );
            }
        }

        let batch = cas
            .batch_read_blobs(BatchReadBlobsRequest {
                instance_name: "default".into(),
                digests: digests.clone(),
                ..Default::default()
            })
            .await
            .expect("BatchReadBlobs should answer")
            .into_inner();
        assert_eq!(batch.responses.len(), digests.len());
        for (response, (blob, digest)) in batch.responses.iter().zip(blobs.iter().zip(&digests)) {
            assert_eq!(
                response.digest.as_ref().map(|digest| digest.hash.as_str()),
                Some(digest.hash.as_str())
            );
            assert_eq!(response.status.as_ref().map_or(0, |status| status.code), 0);
            assert_eq!(
                response.data, *blob,
                "the BatchReadBlobs item of {}",
                digest.hash
            );
        }

        sizes
            .iter()
            .map(|&size| {
                let mapped = |bytes: usize| u64::from(bytes >= MAPPED_MIN_BYTES);
                mapped(size) + mapped(size - prefix - suffix) + mapped(size)
            })
            .sum()
    }

    /// Reads sent from a mapped segment so far; nothing is recorded until one is.
    fn mapped_serves(metrics: &Metrics) -> u64 {
        metrics
            .render()
            .lines()
            .find(|line| {
                line.contains("kura_artifact_serving_paths_total")
                    && line.contains(r#"path="mmap""#)
            })
            .and_then(|line| line.rsplit(' ').next())
            .and_then(|count| count.parse().ok())
            .unwrap_or(0)
    }

    #[tokio::test]
    async fn wait_for_inflight_drain_returns_when_requests_finish() {
        let context = test_context(|_| {}).await;
        let guard = context
            .state
            .start_http_request(crate::runtime::HttpTrafficClass::Public);
        context.state.enter_draining();
        let waiter = tokio::spawn(wait_for_inflight_drain(
            context.state.clone(),
            ShutdownBudget::new(Duration::from_millis(250)),
        ));

        tokio::time::sleep(Duration::from_millis(20)).await;
        drop(guard);

        assert!(
            waiter
                .await
                .expect("wait task should finish after request completion")
        );
    }

    #[tokio::test]
    async fn wait_for_inflight_drain_times_out_when_requests_do_not_finish() {
        let context = test_context(|_| {}).await;
        let _guard = context.state.start_grpc_request();
        context.state.enter_draining();

        assert!(
            !wait_for_inflight_drain(
                context.state.clone(),
                ShutdownBudget::new(Duration::from_millis(25)),
            )
            .await
        );
    }
}
