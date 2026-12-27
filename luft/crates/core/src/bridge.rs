use crate::{Host, MobileClient};
use serde_json::Value;
use std::ffi::{CStr, CString, c_char, c_void};
use std::sync::{Mutex, MutexGuard, OnceLock};

static CLIENT: OnceLock<Mutex<MobileClient>> = OnceLock::new();
/// What the ABI answers when it cannot run an operation at all. Edges decode
/// `view` before they read `error`, so this must stay the envelope a new client
/// answers with; `failure_matches_a_new_clients_envelope` checks that.
pub(crate) const FAILURE: &str = r#"{"view":{"profiles":[],"accounts":[],"active_profile_id":null,"generation":0,"navigation":{"tab":"home","thread_id":null,"lounge_id":null,"dm_id":null,"compose":null,"snooze":false,"connect_github":false,"path":"/home","revision":0}},"data":null,"error":"Native bridge failed"}"#;

fn serialized(input: &str, host: &mut dyn Host) -> String {
    dispatch(
        CLIENT.get_or_init(|| Mutex::new(MobileClient::new())),
        input,
        host,
    )
}

/// Locks the client, recovering from a panic in an earlier operation.
///
/// A panic while the lock is held poisons it, and every later call would then
/// answer `FAILURE` until the app relaunches. The state that panic interrupted
/// cannot be trusted, so recovery starts from a new client: it loads the vault
/// from the host again on its next call, and reads prepared before the panic
/// are refused when they return, by their generation and profile checks.
fn locked(client: &Mutex<MobileClient>) -> MutexGuard<'_, MobileClient> {
    client.lock().unwrap_or_else(|poisoned| {
        let mut guard = poisoned.into_inner();
        *guard = MobileClient::new();
        client.clear_poison();
        guard
    })
}

pub(crate) fn dispatch(client: &Mutex<MobileClient>, input: &str, host: &mut dyn Host) -> String {
    let batch = locked(client).prepare_prefetch(input, host);
    if let Some(batch) = batch {
        let batch = match batch {
            Ok(batch) => batch,
            Err(error) => return locked(client).read_error(error),
        };
        let warmed = batch.job.run(|_, request| {
            let read =
                locked(client).prefetch_read(request, batch.generation, batch.revision, host);
            let Some(Ok(read)) = read else { return false };
            let result = read.execute(host);
            let available = result.is_ok();
            locked(client).apply_read(read, result, host).is_ok() && available
        });
        return locked(client).prefetch_response(warmed);
    }
    let plugin = locked(client).prepare_plugin(input, host);
    if let Some(call) = plugin {
        let call = match call {
            Ok(call) => call,
            Err(error) => return locked(client).read_error(error),
        };
        let result = call.execute(host);
        return locked(client).finish_plugin(call, result, host);
    }
    let read = {
        let mut client = locked(client);
        match client.prepare_read(input, host) {
            Some(Ok(read)) => read,
            Some(Err(error)) => return client.read_error(error),
            None => return client.call(input, host),
        }
    };
    // Only immutable, authenticated GETs and plugin calls leave the lock. Session changes and
    // store writes are checked/serialized again when their responses arrive.
    let result = read.execute(host);
    locked(client).finish_read(read, result, host)
}

type Callback = unsafe extern "C" fn(*const c_char, *mut c_void) -> *mut c_char;
struct CHost {
    callback: Callback,
    context: *mut c_void,
}

impl Host for CHost {
    fn perform(&mut self, action: Value) -> Result<Value, String> {
        let input = CString::new(action.to_string()).map_err(|_| "Invalid action")?;
        // The host retains this pointer until its next callback; copy it immediately.
        let output = unsafe { (self.callback)(input.as_ptr(), self.context) };
        if output.is_null() {
            return Err("Native callback failed".into());
        }
        let output = unsafe { CStr::from_ptr(output) }
            .to_str()
            .map_err(|_| "Invalid host response")?;
        serde_json::from_str(output).map_err(|_| "Invalid host response".into())
    }
}

/// # Safety
/// Input and host result must be valid NUL-terminated UTF-8 strings. The host
/// must not reenter this ABI and retains ownership of its response pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuist_app_call(
    input: *const c_char,
    host: Option<Callback>,
    context: *mut c_void,
) -> *mut c_char {
    let result = std::panic::catch_unwind(|| {
        if input.is_null() {
            return FAILURE.into();
        }
        let Ok(input) = (unsafe { CStr::from_ptr(input) }).to_str() else {
            return FAILURE.into();
        };
        let Some(callback) = host else {
            return FAILURE.into();
        };
        serialized(input, &mut CHost { callback, context })
    })
    .unwrap_or_else(|_| FAILURE.into());
    CString::new(result).unwrap_or_default().into_raw()
}

/// Runs `compose` (see the README) without taking the client's lock, so the
/// composer never waits behind a network operation. Free the result with
/// `tuist_app_free`.
///
/// # Safety
/// Input must be null or a valid NUL-terminated UTF-8 string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuist_app_compose(input: *const c_char) -> *mut c_char {
    let result = std::panic::catch_unwind(|| {
        let input = if input.is_null() {
            ""
        } else {
            unsafe { CStr::from_ptr(input) }.to_str().unwrap_or("")
        };
        let value: Value = serde_json::from_str(input).unwrap_or(Value::Null);
        crate::compose::compose(&value).to_string()
    })
    .unwrap_or_else(|_| "{}".into());
    CString::new(result).unwrap_or_default().into_raw()
}

/// # Safety
/// The pointer must be null or returned by `tuist_app_call`, and freed only once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tuist_app_free(value: *mut c_char) {
    if !value.is_null() {
        drop(unsafe { CString::from_raw(value) });
    }
}

#[cfg(any(target_os = "android", test))]
mod android {
    use super::*;
    use jni::{
        JNIEnv,
        objects::{JObject, JString, JValue},
        sys::jstring,
    };

    struct JavaHost<'a, 'b, 'c> {
        env: &'a mut JNIEnv<'b>,
        host: JObject<'c>,
    }
    impl Host for JavaHost<'_, '_, '_> {
        fn perform(&mut self, action: Value) -> Result<Value, String> {
            let result = (|| -> jni::errors::Result<String> {
                let input = self.env.new_string(action.to_string())?;
                let object = self
                    .env
                    .call_method(
                        &self.host,
                        "perform",
                        "(Ljava/lang/String;)Ljava/lang/String;",
                        &[JValue::Object(input.as_ref())],
                    )?
                    .l()?;
                let output = JString::from(object);
                let text: String = self.env.get_string(&output)?.into();
                self.env.delete_local_ref(output)?;
                self.env.delete_local_ref(input)?;
                Ok(text)
            })();
            if self.env.exception_check().unwrap_or(false) {
                let _ = self.env.exception_clear();
            }
            let text = result.map_err(|_| "Native callback failed")?;
            serde_json::from_str(&text).map_err(|_| "Invalid native response".into())
        }
    }

    /// Noora's semantic colors as the JSON `tuist_app_theme` returns.
    #[unsafe(no_mangle)]
    pub extern "system" fn Java_dev_tuist_guild_AppCore_theme(
        env: JNIEnv,
        _instance: JObject,
    ) -> jstring {
        env.new_string(crate::theme::json().to_str().unwrap_or("{}"))
            .map(JString::into_raw)
            .unwrap_or(std::ptr::null_mut())
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_dev_tuist_guild_AppCore_compose(
        mut env: JNIEnv,
        _instance: JObject,
        input: JString,
    ) -> jstring {
        let input: String = env.get_string(&input).map(Into::into).unwrap_or_default();
        let value: Value = serde_json::from_str(&input).unwrap_or(Value::Null);
        env.new_string(crate::compose::compose(&value).to_string())
            .map(JString::into_raw)
            .unwrap_or(std::ptr::null_mut())
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_dev_tuist_guild_AppCore_request(
        mut env: JNIEnv,
        _instance: JObject,
        input: JString,
        host: JObject,
    ) -> jstring {
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            let input: String = env.get_string(&input).map_err(|_| ())?.into();
            Ok::<_, ()>(serialized(
                &input,
                &mut JavaHost {
                    env: &mut env,
                    host,
                },
            ))
        }))
        .ok()
        .and_then(std::result::Result::ok)
        .unwrap_or_else(|| FAILURE.into());
        if env.exception_check().unwrap_or(false) {
            let _ = env.exception_clear();
        }
        env.new_string(result)
            .map(JString::into_raw)
            .unwrap_or(std::ptr::null_mut())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn c_ownership_and_null_arguments() {
        let output = unsafe { tuist_app_call(std::ptr::null(), None, std::ptr::null_mut()) };
        let value: Value =
            serde_json::from_str(unsafe { CStr::from_ptr(output) }.to_str().unwrap()).unwrap();
        assert!(value["error"].is_string());
        unsafe {
            tuist_app_free(output);
            tuist_app_free(std::ptr::null_mut());
        }
    }
}
