//! The `BatchReadBlobs` route.
//!
//! The generated service answers with a message that owns every blob, so
//! each one was copied out of the page cache into a vector, then into the
//! encoded message, and again whenever that message outgrew its buffer. For
//! an uncompressed answer this route sizes the encoded message first and
//! reads resident blobs straight into it. Everything else (zstd, prefetched
//! action inputs, blobs that have to wait for disk) is read as before. What
//! reaches the wire is the same `BatchReadBlobsResponse` either way.
//!
//! Where the transport hands response bytes to the kernel unread (see
//! `kura_core::segment::mapping::MappedWrites`), a resident blob is not read
//! at all: it goes on the wire as a slice of its mapped segment, and the
//! message comes in the parts around such slices.

use std::{
    collections::VecDeque,
    convert::Infallible,
    task::{Context, Poll},
    time::{Duration, Instant},
};

use axum::http;
use bazel_remote_apis::build::bazel::remote::execution::v2::{
    self as reapi, content_addressable_storage_server::ContentAddressableStorage as _,
};
use bytes::{Bytes, BytesMut};
use futures_util::future::BoxFuture;
use prost::{
    Message as _,
    encoding::{WireType, encode_key, encode_varint, encoded_len_varint},
};
use tonic::{
    Request, Response, Status,
    codec::{Codec, EncodeBuf, Encoder},
    server::{Grpc, UnaryService},
};
use tonic_prost::{ProstCodec, ProstDecoder};

use super::bytestream_read::{EncodedMessage, EncodedMessageBody, GRPC_HEADER_BYTES};
use super::{
    BlobRead, GrpcRequestSpec, Plan, REAPI_MAX_DECODING_MESSAGE_SIZE, ReapiService,
    action_inputs_limits, batch_read_response_item, namespace_from_instance, plan_batch_read,
    read_planned_blobs, require_sha256,
};
use crate::{
    artifact::{manifest::ArtifactManifest, producer::ArtifactProducer},
    memory::MemoryHold,
    state::SharedState,
};

/// `BatchReadBlobsResponse.responses`, `Response.data` and `Response.status`.
const RESPONSES_FIELD: u32 = 1;
const DATA_FIELD: u32 = 2;
const STATUS_FIELD: u32 = 3;
/// An OK `google.rpc.Status` is all defaults: a key and a zero length.
const OK_STATUS_BYTES: usize = 2;

#[derive(Clone)]
pub(super) struct BatchReadRoute(ReapiService);

impl BatchReadRoute {
    pub(super) fn new(service: ReapiService) -> Self {
        Self(service)
    }
}

impl tower::Service<http::Request<axum::body::Body>> for BatchReadRoute {
    type Response = http::Response<tonic::body::Body>;
    type Error = Infallible;
    type Future = BoxFuture<'static, Result<Self::Response, Infallible>>;

    fn poll_ready(&mut self, _: &mut Context<'_>) -> Poll<Result<(), Infallible>> {
        Poll::Ready(Ok(()))
    }

    fn call(&mut self, request: http::Request<axum::body::Body>) -> Self::Future {
        let method = BatchReadMethod(self.0.clone());
        Box::pin(async move {
            // The limits the generated services are built with in
            // `reapi_servers`.
            let mut response = Grpc::new(BatchReadCodec)
                .apply_max_message_size_config(Some(REAPI_MAX_DECODING_MESSAGE_SIZE), None)
                .unary(method, request)
                .await;
            // tonic can only copy a message into its own buffer, so one that
            // is already encoded replaces the body instead.
            if let Some(EncodedMessage(message)) = response.extensions_mut().remove() {
                *response.body_mut() = tonic::body::Body::new(EncodedMessageBody::Message(message));
            }
            Ok(response)
        })
    }
}

struct BatchReadMethod(ReapiService);

impl UnaryService<reapi::BatchReadBlobsRequest> for BatchReadMethod {
    type Response = reapi::BatchReadBlobsResponse;
    type Future = BoxFuture<'static, Result<Response<Self::Response>, Status>>;

    fn call(&mut self, request: Request<reapi::BatchReadBlobsRequest>) -> Self::Future {
        let service = self.0.clone();
        Box::pin(async move { service.batch_read_encoded(request).await })
    }
}

/// The generated codec, except that the message's buffer is sized up front.
struct BatchReadCodec;

impl Codec for BatchReadCodec {
    type Encode = reapi::BatchReadBlobsResponse;
    type Decode = reapi::BatchReadBlobsRequest;
    type Encoder = SizedEncoder;
    type Decoder = ProstDecoder<reapi::BatchReadBlobsRequest>;

    fn encoder(&mut self) -> Self::Encoder {
        SizedEncoder
    }

    fn decoder(&mut self) -> Self::Decoder {
        ProstCodec::<reapi::BatchReadBlobsResponse, reapi::BatchReadBlobsRequest>::default()
            .decoder()
    }
}

struct SizedEncoder;

impl Encoder for SizedEncoder {
    type Item = reapi::BatchReadBlobsResponse;
    type Error = Status;

    fn encode(&mut self, item: Self::Item, dst: &mut EncodeBuf<'_>) -> Result<(), Status> {
        dst.reserve(item.encoded_len());
        item.encode(dst)
            .map_err(|error| Status::internal(format!("failed to encode batch read: {error}")))
    }
}

impl ReapiService {
    /// Answers like `batch_read_blobs`, with the message already encoded in
    /// the response's extensions when nothing but blob bytes goes into it.
    async fn batch_read_encoded(
        &self,
        request: Request<reapi::BatchReadBlobsRequest>,
    ) -> Result<Response<reapi::BatchReadBlobsResponse>, Status> {
        let message = request.get_ref();
        let compresses = message
            .acceptable_compressors
            .contains(&(reapi::compressor::Value::Zstd as i32));
        let prefetches = message.digests.len() == 1
            && action_inputs_limits(
                request.metadata(),
                self.state.memory.reapi_response_budget_bytes() as u64,
            )
            .is_some();
        if compresses || prefetches {
            return self.batch_read_blobs(request).await;
        }

        require_sha256(message.digest_function)?;
        let namespace_id = namespace_from_instance(&message.instance_name);
        self.authorize_request(
            &request,
            GrpcRequestSpec {
                operation: "artifact.read",
                namespace_id: Some(namespace_id),
            },
        )
        .await?;
        let metadata = request.metadata();
        let analytics_context = self.reapi_cache_event_context(metadata, namespace_id);
        let maps_blobs = request
            .extensions()
            .get::<kura_core::segment::mapping::MappedWrites>()
            .is_some();
        let (plans, durations, mut budget) =
            plan_batch_read(&self.state, namespace_id, &message.digests).await?;
        let batch = MemoryHold::during(
            budget.hold(),
            encode_batch(
                &self.state,
                namespace_id,
                &message.digests,
                plans,
                durations,
                maps_blobs,
            ),
        )
        .await?;

        for (digest, (code, duration)) in message.digests.iter().zip(&batch.items) {
            self.record_batch_read_item(
                metadata,
                namespace_id,
                analytics_context.as_ref(),
                digest,
                *code,
                *duration,
            );
        }
        if batch.items.iter().any(|(code, _)| *code == 0) {
            self.record_reapi_download(metadata, namespace_id, batch.served_bytes);
        }
        let mut response = Response::new(reapi::BatchReadBlobsResponse::default());
        response
            .extensions_mut()
            .insert(EncodedMessage(batch.message));
        // The reservation rides with the response, as in `batch_read_blobs`.
        if let Some(permit) = budget.take_permit() {
            response.extensions_mut().insert(
                crate::memory::ResponseTransportGuard::from_materialization_permits(vec![permit]),
            );
        }
        Ok(response)
    }
}

/// Blobs from this size may be sent from their mapped segment. A shorter one
/// is copied, which at that size saves nothing once the residency probe is
/// paid.
pub(super) const MIN_MAPPED_BYTES: u64 = 16 * 1024;

fn is_mappable(manifest: &ArtifactManifest) -> bool {
    manifest.segment_id.is_some() && manifest.size >= MIN_MAPPED_BYTES
}

enum Chunk {
    Owned(BytesMut),
    Mapped(Bytes),
}

impl Chunk {
    fn len(&self) -> usize {
        match self {
            Self::Owned(bytes) => bytes.len(),
            Self::Mapped(bytes) => bytes.len(),
        }
    }

    fn freeze(self) -> Bytes {
        match self {
            Self::Owned(bytes) => bytes.freeze(),
            Self::Mapped(bytes) => bytes,
        }
    }
}

struct EncodedBatch {
    message: VecDeque<Bytes>,
    /// Status code and time spent, per digest.
    items: Vec<(i32, Duration)>,
    served_bytes: u64,
}

/// Encodes the planned answers in request order. Resident blobs are read
/// into the message one after another; from the first one that is not on,
/// [`read_planned_blobs`] reads the rest of the batch concurrently, so a cold
/// batch keeps as many reads in flight as it did.
async fn encode_batch(
    state: &SharedState,
    namespace_id: &str,
    digests: &[reapi::Digest],
    mut plans: Vec<Plan>,
    mut durations: Vec<Duration>,
    maps_blobs: bool,
) -> Result<EncodedBatch, Status> {
    let capacity = digests
        .iter()
        .zip(&plans)
        .map(|(digest, plan)| {
            // Room for a refused item's message, so that only a long one
            // grows the buffer.
            const ITEM_OVERHEAD_BYTES: usize = 64;
            let blob = match plan {
                Plan::Read(manifest) if maps_blobs && is_mappable(manifest) => 0,
                Plan::Read(manifest) => manifest.size as usize,
                Plan::Recipe(recipe) => recipe.blob_size() as usize,
                Plan::Done(_) | Plan::Missing => 0,
            };
            digest.hash.len() + ITEM_OVERHEAD_BYTES + blob
        })
        .sum::<usize>()
        + GRPC_HEADER_BYTES;
    let mut dst = BytesMut::with_capacity(capacity);
    dst.extend_from_slice(&[0; GRPC_HEADER_BYTES]);
    let mut items = Vec::with_capacity(digests.len());
    let mut served_bytes = 0_u64;
    let mut chunks: VecDeque<Chunk> = VecDeque::new();

    let mut answered = 0;
    for ((digest, plan), duration) in digests.iter().zip(&plans).zip(&durations) {
        let manifest = match plan {
            Plan::Read(manifest) if manifest.size > 0 => manifest,
            Plan::Read(_) | Plan::Recipe(_) => break,
            Plan::Missing | Plan::Done(_) => {
                let read = match plan {
                    Plan::Done(read) => read.clone(),
                    _ => {
                        state
                            .metrics
                            .record_artifact_read(ArtifactProducer::Reapi, "not_found", 0);
                        Ok(None)
                    }
                };
                items.push((encode_read(&mut dst, digest, read), *duration));
                answered += 1;
                continue;
            }
        };
        // A blob sent from its mapping copies nothing, so nothing else here
        // makes a long batch give way to other tasks.
        tokio::task::consume_budget().await;
        let started_at = Instant::now();
        let start = dst.len();
        let size = manifest.size as usize;
        begin_blob_item(&mut dst, digest, size);
        let data = dst.len();
        if maps_blobs && is_mappable(manifest) {
            let Some(slice) = state
                .store
                .resident_artifact_slice(manifest, 0, manifest.size)
                .await
            else {
                // Most likely part of it is not resident, so copying it would
                // only stop at the first missing page and start over.
                dst.truncate(start);
                break;
            };
            state.metrics.record_artifact_serving_path("mmap");
            chunks.push_back(Chunk::Owned(dst.split()));
            chunks.push_back(Chunk::Mapped(slice));
        } else if !state
            .store
            .append_resident_artifact_bytes(manifest, &mut dst)
            .await
            || dst.len() - data != size
        {
            dst.truncate(start);
            break;
        }
        finish_blob_item(&mut dst);
        state
            .metrics
            .record_artifact_read(ArtifactProducer::Reapi, "ok", manifest.size);
        served_bytes += manifest.size;
        items.push((0, *duration + started_at.elapsed()));
        answered += 1;
    }

    if answered < digests.len() {
        let rest = read_planned_blobs(
            state,
            namespace_id,
            plans.split_off(answered),
            durations.split_off(answered),
        )
        .await;
        for (digest, (read, duration)) in digests[answered..].iter().zip(rest) {
            if let Ok(Some(data)) = &read {
                served_bytes += data.len() as u64;
            }
            items.push((encode_read(&mut dst, digest, read), duration));
        }
    }

    chunks.push_back(Chunk::Owned(dst));
    let encoded: usize = chunks.iter().map(Chunk::len).sum();
    let length = u32::try_from(encoded - GRPC_HEADER_BYTES)
        .map_err(|_| Status::resource_exhausted("batch read response exceeds 4 GiB"))?;
    if let Some(Chunk::Owned(first)) = chunks.front_mut() {
        first[1..GRPC_HEADER_BYTES].copy_from_slice(&length.to_be_bytes());
    }
    Ok(EncodedBatch {
        message: chunks.into_iter().map(Chunk::freeze).collect(),
        items,
        served_bytes,
    })
}

/// Appends an OK item up to its data, whose `size` bytes the caller appends
/// before [`finish_blob_item`]. An empty blob has no data field, so it goes
/// through [`encode_item`].
fn begin_blob_item(dst: &mut BytesMut, digest: &reapi::Digest, size: usize) {
    let digest_bytes = digest.encoded_len();
    let item_bytes = 1
        + encoded_len_varint(digest_bytes as u64)
        + digest_bytes
        + 1
        + encoded_len_varint(size as u64)
        + size
        + OK_STATUS_BYTES;
    encode_key(RESPONSES_FIELD, WireType::LengthDelimited, dst);
    encode_varint(item_bytes as u64, dst);
    prost::encoding::message::encode(1, digest, dst);
    encode_key(DATA_FIELD, WireType::LengthDelimited, dst);
    encode_varint(size as u64, dst);
}

fn finish_blob_item(dst: &mut BytesMut) {
    encode_key(STATUS_FIELD, WireType::LengthDelimited, dst);
    encode_varint(0, dst);
}

/// Appends the item answering `digest` with `read` and returns its status.
fn encode_read(dst: &mut BytesMut, digest: &reapi::Digest, read: BlobRead) -> i32 {
    match read {
        Ok(Some(data)) if !data.is_empty() => {
            begin_blob_item(dst, digest, data.len());
            dst.extend_from_slice(&data);
            finish_blob_item(dst);
            0
        }
        read => {
            let item = batch_read_response_item(digest.clone(), read, 0);
            prost::encoding::message::encode(RESPONSES_FIELD, &item, dst);
            item.status.map_or(0, |status| status.code)
        }
    }
}

#[cfg(test)]
mod tests {
    use http_body_util::BodyExt as _;
    use sha2::{Digest as _, Sha256};
    use tower::ServiceExt as _;

    use super::*;
    use crate::{
        service::{
            CAS_BATCH_READ_PATH, ChunkedBlobRecipe, EMPTY_BLOB_SHA256, digest_key, recipe_key,
        },
        utils::blob_key,
    };

    fn digest_of(bytes: &[u8]) -> reapi::Digest {
        reapi::Digest {
            hash: hex::encode(Sha256::digest(bytes)),
            size_bytes: bytes.len() as i64,
        }
    }

    // Whatever a batch mixes, and whether or not the transport may carry a
    // blob from its mapped segment, the route has to send the message the
    // generated codec encodes for the same request.
    #[tokio::test]
    async fn the_route_sends_the_encoding_of_the_generated_message() {
        use kura_core::segment::mapping::{MappedWrites, mapped_source};

        let context = crate::test_support::test_context(|_| {}).await;
        let store = &context.state.store;
        let persist = async |key: String, bytes: &[u8]| {
            store
                .persist_artifact_from_bytes(
                    ArtifactProducer::Reapi,
                    "ios",
                    &key,
                    "application/octet-stream",
                    bytes,
                )
                .await
                .expect("artifact should persist");
        };
        // One-, two- and three-byte length prefixes, and a blob longer than
        // one resident read.
        let blobs: Vec<Vec<u8>> = [1, 100, 300, 20_000, 200_000]
            .into_iter()
            .map(|len| {
                (0..len)
                    .map(|index| (index % 251) as u8 ^ len as u8)
                    .collect()
            })
            .collect();
        for blob in &blobs {
            persist(blob_key(&digest_key(&digest_of(blob)).unwrap()), blob).await;
        }
        let present: Vec<_> = blobs.iter().map(|blob| digest_of(blob)).collect();
        let composite = digest_of(&[blobs[4].clone(), blobs[2].clone()].concat());
        let recipe = ChunkedBlobRecipe::new(
            &composite,
            vec![present[4].clone(), present[2].clone()],
            reapi::chunking_function::Value::FastCdc2020 as i32,
        )
        .expect("recipe should be valid");
        // A recipe is read only from an inline record, which is how every
        // store path writes it.
        store
            .persist_inline_artifact_from_bytes(
                ArtifactProducer::Reapi,
                "ios",
                &recipe_key(&digest_key(&composite).unwrap()),
                "application/x-protobuf",
                &recipe.encode(),
            )
            .await
            .expect("recipe should persist");
        let absent = digest_of(b"absent");
        let empty = reapi::Digest {
            hash: EMPTY_BLOB_SHA256.into(),
            size_bytes: 0,
        };
        let malformed = reapi::Digest {
            hash: "not-a-hash".into(),
            size_bytes: 3,
        };

        let mut resident = present.clone();
        resident.extend([absent.clone(), empty, malformed, present[1].clone()]);
        // The chunked blob sends the rest of the batch down the other path.
        let mut mixed = resident.clone();
        mixed.extend([
            composite.clone(),
            present[4].clone(),
            absent,
            present[0].clone(),
        ]);

        let service = ReapiService::new(context.state.clone());
        for maps_blobs in [false, true] {
            let store_maps = if maps_blobs {
                let key = blob_key(&digest_key(&present[4]).unwrap());
                let manifest = store
                    .manifest_for_key(ArtifactProducer::Reapi, "ios", &key)
                    .ok()
                    .flatten();
                match manifest {
                    #[cfg(target_os = "linux")]
                    Some(manifest) => store
                        .resident_artifact_slice(&manifest, 0, manifest.size)
                        .await
                        .is_some(),
                    _ => false,
                }
            } else {
                false
            };
            for digests in [Vec::new(), resident.clone(), mixed.clone()] {
                let request = reapi::BatchReadBlobsRequest {
                    instance_name: "ios".into(),
                    digests: digests.clone(),
                    ..Default::default()
                };
                let expected = service
                    .batch_read_blobs(Request::new(request.clone()))
                    .await
                    .expect("batch read should succeed")
                    .into_inner();
                assert_eq!(expected.responses.len(), request.digests.len());
                if digests.contains(&composite) {
                    assert_eq!(
                        expected.responses[9]
                            .status
                            .as_ref()
                            .map(|status| status.code),
                        Some(0),
                        "the chunked blob is served, and sends the rest of the batch the other way"
                    );
                }

                let message = request.encode_to_vec();
                let mut framed = vec![0];
                framed.extend((message.len() as u32).to_be_bytes());
                framed.extend(message);
                let mut http_request = http::Request::post(CAS_BATCH_READ_PATH)
                    .header("content-type", "application/grpc")
                    .body(axum::body::Body::from(framed))
                    .unwrap();
                if maps_blobs {
                    http_request.extensions_mut().insert(MappedWrites);
                }
                let response = BatchReadRoute::new(service.clone())
                    .oneshot(http_request)
                    .await
                    .unwrap();
                let mut body = response.into_body();
                let mut sent = Vec::new();
                let mut mapped = 0;
                let mut trailers = None;
                while let Some(frame) = body.frame().await {
                    let frame = frame.expect("body frame");
                    if let Some(data) = frame.data_ref() {
                        mapped += mapped_source(data).iter().count();
                        sent.extend_from_slice(data);
                    } else if let Some(frame_trailers) = frame.trailers_ref() {
                        trailers = Some(frame_trailers.clone());
                    }
                }
                assert_eq!(
                    trailers
                        .as_ref()
                        .and_then(|trailers| trailers.get("grpc-status")),
                    Some(&http::HeaderValue::from_static("0"))
                );
                let expected = expected.encode_to_vec();
                assert_eq!(
                    sent[..GRPC_HEADER_BYTES],
                    [&[0][..], &(expected.len() as u32).to_be_bytes()].concat()
                );
                assert!(
                    sent[GRPC_HEADER_BYTES..] == expected,
                    "the encodings differ"
                );
                // Every blob from `MIN_MAPPED_BYTES` up that this route
                // encodes itself is sent from its mapped segment. The store
                // alone decides that, withholding mapping under memory
                // pressure a test host may be under, so it is asked the same
                // way first.
                let expected_mapped = if store_maps && !digests.is_empty() {
                    present
                        .iter()
                        .filter(|digest| digest.size_bytes >= MIN_MAPPED_BYTES as i64)
                        .count()
                } else {
                    0
                };
                assert_eq!(mapped, expected_mapped, "digests: {}", digests.len());
            }
        }
    }
}
