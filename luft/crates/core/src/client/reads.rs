//! Prepare authenticated reads under the client lock, do HTTP without it, then
//! validate the session again before applying the answer. Token rotation and
//! SQLite writes stay serialized; navigation and local reads never wait on HTTP.
use super::*;

pub(crate) struct PrefetchBatch {
    pub job: crate::sync::Job,
    pub generation: u64,
    pub revision: u64,
}

pub(crate) struct Read {
    generation: u64,
    profile: Profile,
    account: String,
    server: Url,
    feature: std::sync::Arc<dyn crate::sync::Feature>,
    request: crate::sync::Request,
    ready: Option<Result<Value>>,
    version: Option<u64>,
}

impl Read {
    pub(crate) fn execute(&self, host: &mut dyn Host) -> Result<Value> {
        if let Some(result) = &self.ready {
            return result.clone();
        }
        let mut transport = Bearer {
            access: &self.profile.access,
            host,
        };
        self.feature.load(
            &self.server,
            &self.account,
            &self.request,
            now()?,
            &mut crate::sync::ReadOnly(&mut transport),
        )
    }
}

/// One use of a plugin. It may write, and may wait for the plugin's logic, so
/// like a read it leaves the lock: a slow plugin never holds up the app.
pub(crate) struct PluginCall {
    generation: u64,
    profile: Profile,
    account: String,
    server: Url,
    operation: String,
    args: Value,
}

impl PluginCall {
    pub(crate) fn execute(&self, host: &mut dyn Host) -> Result<Value> {
        crate::plugin_pages::call(
            &self.server,
            &self.account,
            &self.operation,
            &self.args,
            &mut Bearer {
                access: &self.profile.access,
                host,
            },
        )
    }
}

struct Bearer<'a> {
    access: &'a str,
    host: &'a mut dyn Host,
}

impl Transport for Bearer<'_> {
    fn send(&mut self, method: &str, url: Url, body: Option<Value>) -> Result<(u64, Value)> {
        http(
            self.host,
            method,
            url,
            json!({"Authorization":format!("Bearer {}", self.access)}),
            body.map(|body| body.to_string()),
        )
    }
}

impl MobileClient {
    pub(crate) fn prepare_prefetch(
        &mut self,
        input: &str,
        host: &mut dyn Host,
    ) -> Option<Result<PrefetchBatch>> {
        let request: Value = serde_json::from_str(input).ok()?;
        if request["operation"] != "prefetch_threads" && request["operation"] != "prefetch" {
            return None;
        }
        Some((|| {
            self.run(r#"{"operation":"snapshot","args":{}}"#, host)?;
            if request["args"]["if_generation"].as_u64() != Some(self.vault.generation) {
                return Err("The account changed. Load again.");
            }
            let index = self.active()?;
            let account = self.account(index).to_owned();
            if request["args"]
                .get("if_revision")
                .is_some_and(|v| v.as_u64() != Some(self.navigation.revision))
            {
                return Err("The navigation changed. Load again.");
            }
            self.store(index, host)?;
            let store = &mut self.store.as_mut().ok_or("Local cache is unavailable")?.1;
            let job = self.prefetch.start(&mut crate::sync::Context {
                store,
                account: &account,
                navigation: &self.navigation,
                now: now()?,
            })?;
            Ok(PrefetchBatch {
                job,
                generation: self.vault.generation,
                revision: self.navigation.revision,
            })
        })())
    }

    pub(crate) fn prefetch_read(
        &mut self,
        request: &crate::sync::Request,
        generation: u64,
        revision: u64,
        host: &mut dyn Host,
    ) -> Option<Result<Read>> {
        if generation != self.vault.generation || revision != self.navigation.revision {
            return None;
        }
        let mut args = request.args.clone();
        args["if_generation"] = json!(generation);
        self.prepare_read(
            &json!({"operation":request.operation,"args":args}).to_string(),
            host,
        )
    }

    pub(crate) fn prefetch_response(&self, warmed: usize) -> String {
        self.response(Ok(json!({"prefetched":warmed})))
    }

    pub(crate) fn prepare_read(
        &mut self,
        input: &str,
        host: &mut dyn Host,
    ) -> Option<Result<Read>> {
        let envelope: Value = serde_json::from_str(input).ok()?;
        // A stable envelope lets future features use the concurrent native lane
        // without adding their operation names to Swift/Kotlin allowlists.
        let wrapped = envelope["operation"] == "read";
        let request = if wrapped {
            &envelope["args"]
        } else {
            &envelope
        };
        let operation = request["operation"].as_str()?;
        let feature = self.prefetch.feature(operation)?;
        // Home has a signed-out presentation rather than a generic active-profile error.
        if operation == "home" && self.active().is_err() {
            return None;
        }
        Some((|| {
            // Load/migrate the vault and recover a pending durable token write first.
            self.run(r#"{"operation":"snapshot","args":{}}"#, host)?;
            let mut args = request["args"].clone();
            if wrapped && let Some(generation) = envelope["args"].get("if_generation") {
                args["if_generation"] = generation.clone();
            }
            if args
                .get("if_generation")
                .is_some_and(|v| v.as_u64() != Some(self.vault.generation))
                || operation == "home"
                    && args["if_generation"].as_u64() != Some(self.vault.generation)
            {
                return Err("The account changed. Load again.");
            }
            let index = self.active()?;
            let account = self.account(index).to_owned();
            let mut request = crate::sync::Request {
                operation: operation.into(),
                args,
            };
            let mut prepared = crate::sync::Preparation::default();
            if feature.uses_store()
                && let Ok(store) = self.store(index, host)
            {
                prepared = feature.prepare(store, &mut request)?;
            }
            if prepared.response.is_none()
                && let Err(error) = self.refresh(index, host)
            {
                prepared.response = Some(Err(error));
            }
            let profile = &self.vault.profiles[index];
            Ok(Read {
                generation: self.vault.generation,
                profile: profile.clone(),
                account,
                server: server_url(&profile.server)?,
                feature,
                request,
                ready: prepared.response,
                version: prepared.version,
            })
        })())
    }

    pub(crate) fn finish_read(
        &mut self,
        read: Read,
        result: Result<Value>,
        host: &mut dyn Host,
    ) -> String {
        let result = self.apply_read(read, result, host);
        self.response(result)
    }

    pub(crate) fn apply_read(
        &mut self,
        read: Read,
        mut result: Result<Value>,
        host: &mut dyn Host,
    ) -> Result<Value> {
        // A token may have rotated during HTTP; also redact the credentials
        // this request used, before the payload can enter durable storage.
        if let Ok(value) = &mut result {
            scrub(value, std::slice::from_ref(&read.profile));
        }
        (|| {
            if self.dirty {
                write(host, &self.vault)?;
                self.dirty = false;
            }
            let index = self
                .vault
                .profiles
                .iter()
                .position(|profile| Some(&profile.id) == self.vault.active_profile_id.as_ref())
                .ok_or("The account changed. Load again.")?;
            if read.generation != self.vault.generation
                || read.profile.id != self.vault.profiles[index].id
                || read.account != self.account(index)
            {
                return Err("The account changed. Load again.");
            }
            // A refused refresh may reject this same profile without replacing
            // its identity. Never expose its successful in-flight data, but let
            // the feature present a sign-in state after checking identity first.
            if self.vault.profiles[index].rejected {
                result = Err("Sign in required");
            }
            let result = read.feature.present(result);
            if !read.feature.uses_store() {
                return result;
            }
            let recorded = match self.store(index, host) {
                Ok(store) => read.feature.record(
                    store,
                    &read.account,
                    &read.request,
                    result.clone(),
                    now()?,
                    read.version,
                ),
                Err(error) => Err(error),
            };
            let view = match (recorded, result) {
                (Ok(view), _) => view,
                // A failed local save must not hide a successful server answer.
                (Err(error), Ok(mut data)) => {
                    log(host, &format!("store: {error}"));
                    data["freshness"] = json!({"state":"live"});
                    data
                }
                (Err(error), Err(_)) => return Err(error),
            };
            Ok(view)
        })()
    }

    pub(crate) fn prepare_plugin(
        &mut self,
        input: &str,
        host: &mut dyn Host,
    ) -> Option<Result<PluginCall>> {
        let request: Value = serde_json::from_str(input).ok()?;
        let operation = request["operation"].as_str()?;
        if !crate::plugin_pages::OPERATIONS.contains(&operation) {
            return None;
        }
        Some((|| {
            self.run(r#"{"operation":"snapshot","args":{}}"#, host)?;
            if request["args"]["if_generation"].as_u64() != Some(self.vault.generation) {
                return Err("The account changed. Open the plugin again.");
            }
            let index = self.active()?;
            self.refresh(index, host)?;
            let profile = self.vault.profiles[index].clone();
            Ok(PluginCall {
                generation: self.vault.generation,
                account: self.account(index).to_owned(),
                server: server_url(&profile.server)?,
                profile,
                operation: operation.into(),
                args: request["args"].clone(),
            })
        })())
    }

    pub(crate) fn finish_plugin(
        &mut self,
        call: PluginCall,
        mut result: Result<Value>,
        host: &mut dyn Host,
    ) -> String {
        if let Ok(value) = &mut result {
            scrub(value, std::slice::from_ref(&call.profile));
        }
        if call.generation != self.vault.generation {
            result = Err("The account changed. Open the plugin again.");
        } else if self.dirty && write(host, &self.vault).is_ok() {
            self.dirty = false;
        }
        self.response(result)
    }

    pub(crate) fn read_error(&self, error: &'static str) -> String {
        self.response(Err(error))
    }
}
