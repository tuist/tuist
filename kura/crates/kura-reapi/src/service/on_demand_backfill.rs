//! On-demand backfill of action-cache entries another region wrote.
//!
//! Only module-cache lookups (`x-tuist-artifact-kind: module`) use it. Those
//! clients only read: a miss makes them build locally without uploading, so
//! nothing republishes the blob. A Bazel client rebuilds and uploads on a
//! miss, so for every other lookup the entry is deleted as before.
//!
//! A region keeps a blob alive only while its own clients read it, so a
//! replicated blob ages out of a region that reads it rarely even while the
//! region that wrote it keeps it warm. That region's writer then sees the blob
//! present and never re-uploads it, and the region link does not resend a
//! record older than this region's next evictee, so without this the entry
//! misses here until its key changes. When the presence gate finds such an
//! entry's blob missing, the lookup answers `NOT_FOUND` at once and a
//! background task pulls the missing blobs from the other regions, the writer's
//! first. The entry is kept while the pull is pending; it is deleted only when
//! no region holds a blob it needs, and that verdict is remembered for
//! [`BACKFILL_FAILURE_TTL`] so a pool that keeps missing does not refetch each time.
//!
//! A chunked blob is a recipe and its chunks. A new recipe reuses chunks first
//! uploaded long ago, so this region can hold the recipe without a chunk; the
//! recipe (when missing too) and each missing chunk are pulled.

use std::{
    collections::{HashMap, HashSet},
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use prost::Message;
use tokio::sync::Semaphore;
use tracing::Instrument;

use super::{
    MaterializationBudget, SNAPSHOT_CASCADE_GRACE_MS, blob_key, digest_key, first_evicted_output,
    reapi,
};
use crate::{
    artifact::{manifest::ArtifactManifest, producer::ArtifactProducer},
    chunking::{fetch_recipe, recipe_key},
    state::SharedState,
    utils::artifact_storage_id,
};

/// How long a failed backfill is remembered, during which the entry is
/// deleted on read as it was before on-demand backfill existed.
pub(super) const BACKFILL_FAILURE_TTL: Duration = Duration::from_secs(10 * 60);
/// Entries backfilling at once; the rest wait for a slot.
const BACKFILL_CONCURRENCY: usize = 4;
/// Entries pending at once. A lookup past this answers `NOT_FOUND` without
/// queuing or deleting, and the next lookup tries again.
const BACKFILL_PENDING_CAPACITY: usize = 4096;
/// Blobs pulled for one entry before it is given up, bounding a tree output.
const BACKFILL_MAX_BLOBS_PER_ENTRY: usize = 4096;

/// What the presence gate does with an entry whose blob is missing.
#[derive(Debug, PartialEq, Eq)]
pub(super) enum MissingBlob {
    /// Keep the entry: a pull is pending or was just queued.
    Pending,
    /// Not backfilled here (not a module lookup, backfill off, written in
    /// this region, no other region in view, or a backfill failed recently):
    /// delete it as before.
    Delete,
}

#[derive(Default)]
struct BackfillState {
    pending: HashSet<String>,
    failed: HashMap<String, Instant>,
}

pub(super) struct OnDemandBackfill {
    state: Mutex<BackfillState>,
    slots: Arc<Semaphore>,
}

impl OnDemandBackfill {
    pub(super) fn new() -> Self {
        Self {
            state: Mutex::new(BackfillState::default()),
            slots: Arc::new(Semaphore::new(BACKFILL_CONCURRENCY)),
        }
    }

    /// Decides what the presence gate does with `entry`, whose output blob
    /// is missing, and queues its pull when it can be backfilled.
    pub(super) fn on_missing_blob(
        self: &Arc<Self>,
        app: &SharedState,
        entry: &ArtifactManifest,
        module_lookup: bool,
    ) -> MissingBlob {
        let metrics = &app.metrics;
        if !module_lookup || !app.config.action_cache_on_demand_backfill_enabled {
            metrics.record_action_cache_on_demand_backfill("not_module_lookup");
            return MissingBlob::Delete;
        }
        let Some(origin) = entry
            .origin_region
            .as_deref()
            .filter(|origin| !origin.is_empty() && *origin != app.config.region)
        else {
            metrics.record_action_cache_on_demand_backfill("local_origin");
            return MissingBlob::Delete;
        };
        if remote_peers(app, origin).is_empty() {
            metrics.record_action_cache_on_demand_backfill("no_remote_region");
            return MissingBlob::Delete;
        }
        {
            let mut state = self.state.lock().expect("on-demand backfill state lock");
            let now = Instant::now();
            state
                .failed
                .retain(|_, failed_at| now.duration_since(*failed_at) < BACKFILL_FAILURE_TTL);
            if state.failed.contains_key(&entry.artifact_id) {
                metrics.record_action_cache_on_demand_backfill("recently_failed");
                return MissingBlob::Delete;
            }
            if state.pending.contains(&entry.artifact_id) {
                metrics.record_action_cache_on_demand_backfill("already_pending");
                return MissingBlob::Pending;
            }
            if state.pending.len() >= BACKFILL_PENDING_CAPACITY {
                metrics.record_action_cache_on_demand_backfill("queue_full");
                return MissingBlob::Pending;
            }
            state.pending.insert(entry.artifact_id.clone());
        }
        metrics.record_action_cache_on_demand_backfill("queued");
        let queue = Arc::clone(self);
        let app = app.clone();
        let entry = entry.clone();
        tokio::spawn(
            async move {
                let _slot = queue.slots.acquire().await;
                let backfilled = backfill_entry(&app, &entry).await;
                queue.finish(&app, &entry, backfilled);
            }
            .in_current_span(),
        );
        MissingBlob::Pending
    }

    fn finish(
        &self,
        app: &SharedState,
        entry: &ArtifactManifest,
        backfilled: Result<usize, String>,
    ) {
        let mut state = self.state.lock().expect("on-demand backfill state lock");
        state.pending.remove(&entry.artifact_id);
        match backfilled {
            Ok(blobs) => {
                drop(state);
                app.metrics
                    .record_action_cache_on_demand_backfill("backfilled");
                if let Err(error) = app.store.clear_action_cache_kept(&entry.artifact_id) {
                    tracing::warn!("failed to clear a backfilled entry's kept mark: {error}");
                }
                tracing::info!(
                    namespace_id = entry.namespace_id,
                    key = entry.key,
                    blobs,
                    "backfilled an action-cache entry with blobs from another region"
                )
            }
            Err(reason) => {
                app.metrics.record_action_cache_on_demand_backfill("failed");
                state
                    .failed
                    .insert(entry.artifact_id.clone(), Instant::now());
                drop(state);
                tracing::info!(
                    namespace_id = entry.namespace_id,
                    key = entry.key,
                    reason,
                    "could not backfill an action-cache entry from another region"
                );
                delete_dead_entry(app, entry);
            }
        }
    }
}

/// Deletes an entry no region can complete, past the replication grace window,
/// exactly as the presence gate did before on-demand backfill existed.
/// Re-reads the manifest so a newer publish since the backfill started is
/// left alone.
fn delete_dead_entry(app: &SharedState, entry: &ArtifactManifest) {
    let Ok(Some(current)) = app.store.manifest(&entry.artifact_id) else {
        return;
    };
    if current.version_ms != entry.version_ms
        || crate::utils::now_ms().saturating_sub(current.version_ms) <= SNAPSHOT_CASCADE_GRACE_MS
    {
        return;
    }
    if let Err(error) = app.store.delete_artifact_metadata(&[current]) {
        tracing::warn!("dead action-cache entry delete failed: {error}");
    }
}

/// Serving peers of other regions, the entry's writer region first.
fn remote_peers(app: &SharedState, origin: &str) -> Vec<String> {
    let mut peers: Vec<(bool, String)> = app
        .peer_views
        .load()
        .iter()
        .filter(|view| view.region != app.config.region && view.serving && !view.draining)
        .map(|view| (view.region != origin, view.url.clone()))
        .collect();
    peers.sort();
    peers.into_iter().map(|(_, url)| url).collect()
}

/// Pulls the entry's missing blobs one at a time until the presence gate
/// passes. `Ok` carries how many blobs were pulled; `Err` says why it stopped.
async fn backfill_entry(app: &SharedState, entry: &ArtifactManifest) -> Result<usize, String> {
    let origin = entry.origin_region.as_deref().unwrap_or_default();
    let mut pulled = 0;
    while pulled <= BACKFILL_MAX_BLOBS_PER_ENTRY {
        let Some(bytes) = app.store.inline_bytes(&entry.artifact_id)? else {
            return Err("the entry was removed while backfilling".to_owned());
        };
        let action_result = reapi::ActionResult::decode(bytes.as_slice())
            .map_err(|error| format!("undecodable action result: {error}"))?;
        let mut budget = MaterializationBudget::new(app);
        let presence = first_evicted_output(
            app,
            &entry.namespace_id,
            &action_result,
            false,
            false,
            &mut budget,
        )
        .await?;
        drop(budget);
        let Some(digest) = presence.evicted_digest else {
            return Ok(pulled);
        };
        let blob_pulls = pull_blob(app, &entry.namespace_id, origin, &digest).await?;
        if blob_pulls == 0 {
            return Err(format!(
                "blob {} is incomplete here, yet nothing it needs is missing",
                digest.hash
            ));
        }
        pulled += blob_pulls;
    }
    Err("too many blobs to backfill".to_owned())
}

/// Pulls what this node lacks of one blob and returns how many records it
/// pulled. A chunked blob is a recipe and its chunks: a new recipe reuses
/// chunks first uploaded long ago, which the region link never resends, so the
/// recipe (when absent here too) and every chunk this node lacks are pulled.
async fn pull_blob(
    app: &SharedState,
    namespace_id: &str,
    origin: &str,
    digest: &reapi::Digest,
) -> Result<usize, String> {
    let blob_digest_key = digest_key(digest).map_err(|status| status.message().to_owned())?;
    let mut pulled = 0;
    let recipe = match fetch_recipe(app, namespace_id, digest).await? {
        Some((_, recipe)) => recipe,
        None => {
            if pull_record(app, namespace_id, origin, &blob_key(&blob_digest_key)).await? {
                return Ok(1);
            }
            if !pull_record(app, namespace_id, origin, &recipe_key(&blob_digest_key)).await? {
                return Err(format!("no region holds blob {}", digest.hash));
            }
            pulled += 1;
            fetch_recipe(app, namespace_id, digest)
                .await?
                .ok_or_else(|| format!("the pulled recipe of blob {} is gone", digest.hash))?
                .1
        }
    };
    for chunk in recipe.chunks() {
        let key = blob_key(&digest_key(chunk).map_err(|status| status.message().to_owned())?);
        if app
            .store
            .artifact_manifest_exists(ArtifactProducer::Reapi, namespace_id, &key)?
        {
            continue;
        }
        if !pull_record(app, namespace_id, origin, &key).await? {
            return Err(format!(
                "no region holds chunk {} of blob {}",
                chunk.hash, digest.hash
            ));
        }
        pulled += 1;
    }
    Ok(pulled)
}

/// Pulls one record from the serving peers of other regions, the writer's
/// region first. `Ok(false)` when none of them holds it.
async fn pull_record(
    app: &SharedState,
    namespace_id: &str,
    origin: &str,
    key: &str,
) -> Result<bool, String> {
    let id = artifact_storage_id(
        ArtifactProducer::Reapi,
        &app.config.tenant_id,
        namespace_id,
        key,
    );
    for peer in remote_peers(app, origin) {
        match kura_node::backfill::pass::fetch_peer_artifact(app, &peer, &id).await {
            Ok(true) => return Ok(true),
            Ok(false) => {}
            Err(error) => tracing::debug!(peer, error, "on-demand backfill fetch failed"),
        }
    }
    Ok(false)
}
