//! System notifications on macOS (glue.h; notify.m): UserNotifications under this process's bundle, as the
//! Objective-C helper's SZFriendsNotifySystemPoster posts. Only for a bundled helper outside a test home.

use std::ffi::{c_char, c_void, CStr, CString};
use std::sync::OnceLock;

mod ffi {
    use std::ffi::{c_char, c_int, c_void};

    pub type ResponseFn =
        extern "C" fn(context: *mut c_void, key: *const c_char, action: *const c_char, text: *const c_char);
    pub type PermissionFn = extern "C" fn(context: *mut c_void);

    extern "C" {
        pub fn szf_mac_notify_start(
            on_response: ResponseFn,
            on_permission: PermissionFn,
            context: *mut c_void,
        ) -> c_int;
        pub fn szf_mac_notify_permission() -> c_int;
        pub fn szf_mac_notify_ask();
        pub fn szf_mac_notify_post(request_json: *const c_char);
        pub fn szf_mac_notify_withdraw(thread: *const c_char);
        pub fn szf_mac_notify_open(url: *const c_char, app_path: *const c_char);
    }
}

/// A click ("open") or a reply ("reply" with its text) on the notification with this key.
pub type OnResponse = Box<dyn Fn(String, &str, Option<String>) + Send + Sync>;
/// The system's answer changed.
pub type OnPermission = Box<dyn Fn() + Send + Sync>;

struct Callbacks {
    response: OnResponse,
    permission: OnPermission,
}

static CALLBACKS: OnceLock<Callbacks> = OnceLock::new();

fn text(pointer: *const c_char) -> Option<String> {
    // SAFETY: the glue passes NUL-terminated strings, or NULL, valid for the call.
    (!pointer.is_null()).then(|| unsafe { CStr::from_ptr(pointer) }.to_string_lossy().into_owned())
}

extern "C" fn response(_: *mut c_void, key: *const c_char, action: *const c_char, reply: *const c_char) {
    if let (Some(callbacks), Some(key), Some(action)) = (CALLBACKS.get(), text(key), text(action)) {
        (callbacks.response)(key, &action, text(reply));
    }
}

extern "C" fn permission_changed(_: *mut c_void) {
    if let Some(callbacks) = CALLBACKS.get() {
        (callbacks.permission)();
    }
}

/// Starts the poster once per process; false when this process has no bundle to post under.
pub fn start(on_response: OnResponse, on_permission: OnPermission) -> bool {
    if CALLBACKS.set(Callbacks { response: on_response, permission: on_permission }).is_err() {
        return false;
    }
    // SAFETY: the callbacks are plain functions reading a process-wide OnceLock; the context is unused.
    unsafe { ffi::szf_mac_notify_start(response, permission_changed, std::ptr::null_mut()) == 1 }
}

/// 0 not asked, 1 denied, 2 granted.
pub fn permission() -> i32 {
    // SAFETY: no arguments.
    unsafe { ffi::szf_mac_notify_permission() }
}

pub fn ask() {
    // SAFETY: no arguments.
    unsafe { ffi::szf_mac_notify_ask() }
}

pub fn post(request_json: &str) {
    let Ok(json) = CString::new(request_json) else { return };
    // SAFETY: NUL-terminated; the glue copies it before returning.
    unsafe { ffi::szf_mac_notify_post(json.as_ptr()) }
}

pub fn withdraw(thread: &str) {
    let Ok(thread) = CString::new(thread) else { return };
    // SAFETY: as in post.
    unsafe { ffi::szf_mac_notify_withdraw(thread.as_ptr()) }
}

pub fn open(url: &str, app_path: Option<&str>) {
    let Ok(url) = CString::new(url) else { return };
    let app = app_path.and_then(|p| CString::new(p).ok());
    // SAFETY: as in post; NULL for no app.
    unsafe { ffi::szf_mac_notify_open(url.as_ptr(), app.as_ref().map_or(std::ptr::null(), |a| a.as_ptr())) }
}
