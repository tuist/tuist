// Copyright 2026 Tuist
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

use std::collections::{BTreeMap, HashMap, HashSet};
use std::time::{Duration, Instant};

use common_meta::datanode::{DatanodeStatKey, DatanodeStatValue};
use common_meta::ddl::DetectingRegion;
use common_meta::key::runtime_switch::RuntimeSwitchManagerRef;
use common_meta::peer::{Peer, PeerDiscovery};
use common_runtime::JoinHandle;
use common_telemetry::{info, warn};
use common_time::util::current_time_millis;
use snafu::ResultExt;
use store_api::region_engine::RegionRole;
use store_api::storage::RegionId;

use super::RegionSupervisor;
use crate::cluster::MetaPeerClientRef;
use crate::discovery::utils::accept_ingest_workload;
use crate::error::{self, Result};
use crate::procedure::region_migration::manager::{
    RegionMigrationManagerRef, RegionMigrationTriggerReason,
};
use crate::procedure::region_migration::utils::RegionMigrationTaskBatch;
use crate::state::StateRef;

pub(super) struct Rebalance {
    client: MetaPeerClientRef,
    replicas: usize,
    next: Instant,
    pending: Option<JoinHandle<()>>,
}

impl Rebalance {
    pub(super) fn reset(&mut self) {
        // A new leader has no history of manual drains on the old leader.
        self.next = Instant::now() + Duration::from_secs(1800);
        if let Some(handle) = self.pending.take() {
            handle.abort();
        }
    }
}

impl RegionSupervisor {
    pub(crate) fn with_rebalance(mut self, remote_wal: bool, client: MetaPeerClientRef) -> Self {
        if remote_wal && let Ok(value) = std::env::var("PULSE_REBALANCE_DATANODES") {
            if let Ok(replicas @ 2..) = value.parse::<usize>() {
                self.rebalance = Some(Rebalance {
                    client,
                    replicas,
                    next: Instant::now(),
                    pending: None,
                });
            } else {
                warn!("Ignoring invalid PULSE_REBALANCE_DATANODES: {value}");
            }
        }
        self
    }

    pub(super) fn tick_rebalance(&mut self) {
        let (Some(schedule), Some(state)) = (&mut self.rebalance, &self.state) else {
            return;
        };
        if Instant::now() < schedule.next
            || schedule.pending.as_ref().is_some_and(|h| !h.is_finished())
        {
            return;
        }
        // Replan from fresh heartbeats after each move instead of executing a
        // stale batch. At most 30 moves/hour, outside the :05 Symptoms refresh.
        schedule.next = Instant::now() + Duration::from_secs(120);
        if current_time_millis() / 60_000 % 60 < 10 {
            return;
        }
        let expected = self
            .failure_detector
            .iter()
            .map(|e| *e.region_ident())
            .collect();
        let client = schedule.client.clone();
        let replicas = schedule.replicas;
        let manager = self.region_migration_manager.clone();
        let switches = self.runtime_switch_manager.clone();
        let state = state.clone();
        // Never block failure detection or heartbeat processing on metadata I/O.
        schedule.pending = Some(common_runtime::spawn_global(async move {
            if let Err(err) = reconcile(client, replicas, expected, manager, switches, state).await
            {
                warn!(err; "Failed to rebalance Pulse regions");
            }
        }));
    }
}

async fn reconcile(
    client: MetaPeerClientRef,
    replicas: usize,
    expected: HashSet<DetectingRegion>,
    manager: RegionMigrationManagerRef,
    switches: RuntimeSwitchManagerRef,
    state: StateRef,
) -> Result<()> {
    let mut peers: Vec<_> = client
        .active_datanodes(Some(accept_ingest_workload))
        .await
        .context(error::ListActiveDatanodesSnafu)?
        .into_iter()
        .map(|node| node.peer)
        .collect();
    peers.sort_by_key(|peer| peer.id);
    let stats = client.get_all_dn_stat_kvs().await?;
    let Some(regions) = snapshot(&peers, replicas, expected, &stats, current_time_millis()) else {
        return Ok(());
    };
    let Some((region, to)) = next_move(&regions, replicas) else {
        return Ok(());
    };
    if switches
        .maintenance_mode()
        .await
        .context(error::RuntimeSwitchManagerSnafu)?
        || switches
            .is_procedure_paused()
            .await
            .context(error::RuntimeSwitchManagerSnafu)?
        || !state.read().unwrap().is_leader()
    {
        return Ok(());
    }
    let result = manager
        .submit_region_migration_task(RegionMigrationTaskBatch {
            region_ids: vec![region.id],
            from_peer: peers[region.peer].clone(),
            to_peer: peers[to].clone(),
            timeout: Duration::from_secs(120),
            trigger_reason: RegionMigrationTriggerReason::AutoRebalance,
        })
        .await?;
    if let Some(pid) = result.procedure_id {
        info!(
            "Rebalancing Pulse region {} from {} to {to}, procedure {pid}",
            region.id, region.peer
        );
    }
    Ok(())
}

#[derive(Debug, PartialEq)]
struct Region {
    id: RegionId,
    peer: usize,
    bytes: u128,
}

// Only the physical regions are reported by the datanodes. Require an exact
// match with the supervisor, including nodes that came back with no leaders.
fn snapshot(
    peers: &[Peer],
    replicas: usize,
    mut expected: HashSet<DetectingRegion>,
    stats: &HashMap<DatanodeStatKey, DatanodeStatValue>,
    now: i64,
) -> Option<Vec<Region>> {
    if peers.len() != replicas {
        return None;
    }
    let mut regions = Vec::with_capacity(expected.len());
    let mut seen = HashSet::new();
    for (index, peer) in peers.iter().enumerate() {
        let stat = stats
            .get(&DatanodeStatKey { node_id: peer.id })?
            .stats
            .last()?;
        if peer.id != index as u64
            || stat.id != peer.id
            || stat.addr != peer.addr
            || now.abs_diff(stat.timestamp_millis) > 30_000
            || stat.node_epoch.saturating_add(120_000) > now as u64
        {
            return None;
        }
        for region in &stat.region_stats {
            if region.role != RegionRole::Leader
                || !expected.remove(&(peer.id, region.id))
                || !seen.insert(region.id)
            {
                return None;
            }
            regions.push(Region {
                id: region.id,
                peer: index,
                bytes: region.sst_size as u128 + region.memtable_size as u128,
            });
        }
    }
    expected.is_empty().then_some(regions)
}

fn next_move(regions: &[Region], replicas: usize) -> Option<(&Region, usize)> {
    let mut counts = BTreeMap::new();
    let mut loads = vec![0; replicas];
    for r in regions {
        counts
            .entry(r.id.table_id())
            .or_insert_with(|| vec![0usize; replicas])[r.peer] += 1;
        loads[r.peer] += r.bytes;
    }
    let total: u128 = loads.iter().sum();
    if total == 0 {
        return None;
    }
    // Query load follows each table's leaders. Move its smallest region first.
    for (&table, peers) in &counts {
        let from = (0..replicas).max_by_key(|&i| peers[i])?;
        let to = (0..replicas).min_by_key(|&i| peers[i])?;
        if peers[from] > peers[to] + 1 {
            let region = regions
                .iter()
                .filter(|r| r.id.table_id() == table && r.peer == from)
                .min_by_key(|r| (r.bytes, r.id))?;
            return Some((region, to));
        }
    }
    let from = (0..replicas).max_by_key(|&i| loads[i])?;
    let to = (0..replicas).min_by_key(|&i| loads[i])?;
    let gap = loads[from] - loads[to];
    if gap <= total / replicas as u128 / 4 {
        return None;
    }
    // Only improve the byte gap if the table stays evenly distributed.
    regions
        .iter()
        .filter(|r| {
            let peers = &counts[&r.id.table_id()];
            r.peer == from && r.bytes > 0 && r.bytes < gap && peers[from] > peers[to]
        })
        .min_by_key(|r| (gap.abs_diff(2 * r.bytes), r.id))
        .map(|r| (r, to))
}

#[cfg(test)]
mod tests {
    use std::sync::{Arc, RwLock};

    use common_meta::datanode::{RegionStat, Stat};
    use common_meta::key::runtime_switch::RuntimeSwitchManager;
    use common_meta::key::test_utils::new_test_table_info;
    use common_meta::rpc::router::RegionRoute;
    use common_meta::rpc::store::PutRequest;

    use super::*;
    use crate::procedure::region_migration::manager::RegionMigrationManager;
    use crate::procedure::region_migration::test_util::TestingEnv;
    use crate::state::State;
    use crate::test_util::{create_meta_peer_client, put_datanodes};

    fn after_failover(
        peers: &[Peer],
        now: i64,
    ) -> (
        HashMap<DatanodeStatKey, DatanodeStatValue>,
        HashSet<DetectingRegion>,
    ) {
        let mut stats = HashMap::new();
        let mut expected = HashSet::new();
        for peer in peers {
            let mut stat = Stat {
                id: peer.id,
                timestamp_millis: now,
                ..Default::default()
            };
            if peer.id == 0 {
                for i in 0..3 {
                    let mut region = RegionStat::from(&api::v1::meta::RegionStat::default());
                    region.id = RegionId::new(1024, i);
                    region.role = RegionRole::Leader;
                    region.sst_size = 7;
                    region.memtable_size = 3;
                    expected.insert((peer.id, region.id));
                    stat.region_stats.push(region);
                }
            }
            stats.insert(stat.stat_key(), DatanodeStatValue { stats: vec![stat] });
        }
        (stats, expected)
    }

    #[tokio::test]
    async fn only_an_active_leader_submits_a_migration() {
        let env = TestingEnv::new();
        let client = create_meta_peer_client();
        let peers = vec![Peer::empty(0), Peer::empty(1)];
        let (stats, expected) = after_failover(&peers, current_time_millis());
        put_datanodes(&client, peers).await;
        for (key, value) in stats {
            client
                .memory_backend()
                .put(PutRequest {
                    key: key.into(),
                    value: value.try_into().unwrap(),
                    ..Default::default()
                })
                .await
                .unwrap();
        }
        let routes = expected
            .iter()
            .map(|&(id, region)| RegionRoute {
                region: common_meta::rpc::router::Region::new_test(region),
                leader_peer: Some(Peer::empty(id)),
                ..Default::default()
            })
            .collect();
        env.create_physical_table_metadata(new_test_table_info(1024), routes)
            .await;
        let manager = Arc::new(RegionMigrationManager::new(
            env.procedure_manager().clone(),
            env.context_factory(),
        ));
        let switches = Arc::new(RuntimeSwitchManager::new(env.kv_backend()));
        let state = Arc::new(RwLock::new(State::follower(String::new())));
        let check = || {
            reconcile(
                client.clone(),
                2,
                expected.clone(),
                manager.clone(),
                switches.clone(),
                state.clone(),
            )
        };
        env.procedure_manager().start().await.unwrap();
        check().await.unwrap();
        *state.write().unwrap() = State::leader(String::new(), true);
        switches.set_maintenance_mode().await.unwrap();
        check().await.unwrap();
        assert!(
            env.procedure_manager()
                .list_procedures()
                .await
                .unwrap()
                .is_empty()
        );
        switches.unset_maintenance_mode().await.unwrap();
        check().await.unwrap();
        assert_eq!(
            env.procedure_manager()
                .list_procedures()
                .await
                .unwrap()
                .len(),
            1
        );
        env.procedure_manager().stop().await.unwrap();
    }

    #[test]
    fn recovered_empty_peer_needs_fresh_stats_and_matching_leaders() {
        let peers = [Peer::empty(0), Peer::empty(1)];
        let now = 1_000_000;
        let (mut stats, expected) = after_failover(&peers, now);
        let rows = snapshot(&peers, 2, expected.clone(), &stats, now).unwrap();
        assert_eq!(rows[0].bytes, 10);
        assert_eq!(next_move(&rows, 2), Some((&rows[0], 1)));
        assert!(snapshot(&peers[..1], 2, expected.clone(), &stats, now).is_none());
        assert!(snapshot(&peers, 2, expected.clone(), &stats, now + 30_001).is_none());
        assert!(snapshot(&peers, 2, HashSet::new(), &stats, now).is_none());
        stats
            .get_mut(&DatanodeStatKey { node_id: 1 })
            .unwrap()
            .stats[0]
            .node_epoch = now as u64;
        assert!(snapshot(&peers, 2, expected, &stats, now).is_none());
    }

    fn regions(rows: &[(u32, usize, u128)]) -> Vec<Region> {
        rows.iter()
            .enumerate()
            .map(|(i, &(table, peer, bytes))| Region {
                id: RegionId::new(table, i as u32),
                peer,
                bytes,
            })
            .collect()
    }

    #[test]
    fn spread_before_bytes_including_an_empty_node() {
        let rows = regions(&[(1, 0, 8), (1, 0, 3), (1, 1, 100), (2, 1, 200)]);
        assert_eq!(next_move(&rows, 3), Some((&rows[1], 2)));
        assert_eq!(next_move(&regions(&[(1, 0, 0), (1, 0, 0)]), 2), None);
    }

    #[test]
    fn closest_to_half_gap_without_undoing_spread() {
        let rows = regions(&[(1, 0, 60), (1, 1, 10), (2, 0, 40), (3, 0, 20)]);
        assert_eq!(next_move(&rows, 2), Some((&rows[2], 1)));
        assert_eq!(next_move(&rows[..2], 2), None);
    }

    #[test]
    fn quarter_mean_is_inclusive_and_a_move_must_improve_the_gap() {
        let mut rows = regions(&[(1, 0, 8), (1, 1, 7), (2, 0, 1)]);
        assert_eq!(next_move(&rows, 2), None);
        rows[1].bytes = 6;
        assert_eq!(next_move(&rows, 2), Some((&rows[2], 1)));
        assert_eq!(next_move(&regions(&[(1, 0, 100)]), 2), None);
    }
}
