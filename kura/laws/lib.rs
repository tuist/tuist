// Use the same module that MemoryController calls, without compiling RocksDB
// or linking the node into the verification project.
#[allow(dead_code)]
#[path = "../crates/kura-core/src/memory/pressure.rs"]
mod pressure;

#[allow(dead_code)]
mod splice_progress;

#[allow(dead_code)]
#[path = "../crates/kura-core/src/artifact/range.rs"]
mod range;

#[allow(dead_code)]
#[path = "../crates/kura-core/src/memory/reservation/charges.rs"]
mod charges;

#[allow(dead_code)]
#[path = "../crates/kura-reapi/src/service/staging_plan.rs"]
mod staging_plan;

#[allow(dead_code)]
#[path = "../crates/kura-node/src/backfill/window/policy.rs"]
mod backfill;

#[allow(dead_code)]
#[path = "../crates/kura-core/src/utils/backfill_cursor.rs"]
mod backfill_cursor;

#[allow(dead_code)]
#[path = "../src/accelerated_file_serving/file_range.rs"]
mod file_range;

#[allow(dead_code)]
#[path = "../crates/kura-core/src/action_cache_cascade.rs"]
mod action_cache_cascade;
