//! Session-scoped read warming, driven by navigation rather than any feature panel.
use super::prompts::Guarded;
use gpui::{Context, Entity, Subscription, Task, Window};
use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::{SystemTime, UNIX_EPOCH},
};
use tuist_app_core::{
    store::Store,
    sync::{Context as SyncContext, Engine, Preparation, ReadOnly},
};
use tuist_navigation::Navigation;
use tuist_session::Session;

pub(super) struct ReadSync {
    session: Arc<Session>,
    handle: Option<String>,
    navigation: Entity<Navigation>,
    pub(super) cache: Arc<Mutex<Option<Store>>>,
    pub(super) authorized: Arc<AtomicBool>,
    pub(super) engine: Arc<Mutex<Engine>>,
    current: Arc<AtomicBool>,
    active: bool,
    task: Option<Task<()>>,
    _navigation: Subscription,
    _activation: Subscription,
}

impl Drop for ReadSync {
    fn drop(&mut self) {
        self.authorized.store(false, Ordering::SeqCst);
        self.cancel();
    }
}

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}

impl ReadSync {
    pub(super) fn new(
        session: Arc<Session>,
        handle: Option<String>,
        navigation: Entity<Navigation>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let mut sync = Self {
            session,
            handle,
            _navigation: cx.observe(&navigation, |this, _, cx| this.refresh(cx)),
            navigation,
            cache: Arc::new(Mutex::new(None)),
            authorized: Arc::new(AtomicBool::new(true)),
            engine: Arc::new(Mutex::new(Engine::default())),
            current: Arc::new(AtomicBool::new(true)),
            active: window.is_window_active(),
            task: None,
            _activation: cx.observe_window_activation(window, |this: &mut Self, window, cx| {
                this.active = window.is_window_active();
                this.refresh(cx);
            }),
        };
        sync.refresh(cx);
        sync
    }

    fn cancel(&mut self) {
        self.current.store(false, Ordering::SeqCst);
        if let Ok(mut engine) = self.engine.lock() {
            engine.cancel();
        }
        self.task = None;
    }

    pub(super) fn set_account(&mut self, handle: Option<String>, cx: &mut Context<Self>) {
        if self.handle == handle {
            return;
        }
        self.cancel();
        self.authorized.store(false, Ordering::SeqCst);
        self.authorized = Arc::new(AtomicBool::new(true));
        self.cache = Arc::new(Mutex::new(None));
        self.handle = handle;
        self.refresh(cx);
    }

    /// Call after local data changes as well as navigation/activation. Feature
    /// policies decide eligibility; disabled Threads cannot gate another feature.
    pub(super) fn refresh(&mut self, cx: &mut Context<Self>) {
        self.cancel();
        if !self.active || self.navigation.read(cx).preview.is_some() {
            return;
        }
        let Some(handle) = self.handle.clone() else {
            return;
        };
        let navigation = self.navigation.read(cx).luft.clone();
        self.current = Arc::new(AtomicBool::new(true));
        let current = self.current.clone();
        let authorized = self.authorized.clone();
        let cache = self.cache.clone();
        let engine = self.engine.clone();
        let session = self.session.clone();
        // Even local planning/opening SQLite runs off the UI thread. Reserving
        // the job under the engine lock also orders cancellation against planning.
        let work = cx.background_executor().spawn(async move {
            let job = (|| {
                let mut engine = engine.lock().ok()?;
                if !current.load(Ordering::SeqCst) || !authorized.load(Ordering::SeqCst) {
                    return None;
                }
                let mut cache = cache.lock().ok()?;
                if cache.is_none() {
                    *cache = Store::open(":memory:").ok().map(|(store, _)| store);
                }
                engine
                    .start(&mut SyncContext {
                        store: cache.as_mut()?,
                        account: &handle,
                        navigation: &navigation,
                        now: now(),
                    })
                    .ok()
            })();
            let Some(job) = job else {
                return;
            };
            job.run(|feature, request| {
                (|| {
                    if !current.load(Ordering::SeqCst) || !authorized.load(Ordering::SeqCst) {
                        return Err("The account or navigation changed");
                    }
                    let mut request = request.clone();
                    let prepared = if feature.uses_store() {
                        let mut cache = cache.lock().map_err(|_| "Local cache is unavailable")?;
                        feature.prepare(
                            cache.as_mut().ok_or("Local cache is unavailable")?,
                            &mut request,
                        )?
                    } else {
                        Preparation::default()
                    };
                    let result = prepared.response.unwrap_or_else(|| {
                        feature.load(
                            session.server(),
                            &handle,
                            &request,
                            now(),
                            &mut ReadOnly(&mut Guarded {
                                session: &session,
                                authorized: &authorized,
                            }),
                        )
                    });
                    if !authorized.load(Ordering::SeqCst) {
                        return Err("The account changed. Load again.");
                    }
                    let available = result.is_ok();
                    let result = feature.present(result);
                    if feature.uses_store() {
                        let mut cache = cache.lock().map_err(|_| "Local cache is unavailable")?;
                        feature.record(
                            cache.as_mut().ok_or("Local cache is unavailable")?,
                            &handle,
                            &request,
                            result,
                            now(),
                            prepared.version,
                        )?;
                    } else {
                        result?;
                    }
                    if available {
                        Ok(())
                    } else {
                        Err("Read unavailable")
                    }
                })()
                .is_ok()
            });
        });
        self.task = Some(cx.spawn(async move |_, _| {
            work.await;
        }));
    }
}
