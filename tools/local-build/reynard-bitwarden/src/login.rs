//! The two things the app's one-time login needs: the hash the server checks, and the user key
//! opened from what the server returns. The master password never leaves these calls.

use std::{
    ffi::{CStr, CString, c_char},
    num::NonZeroU32,
};

use bitwarden_crypto::{EncString, HashPurpose, Kdf, MasterKey};

/// Kind 0 is PBKDF2 and 1 is Argon2id, as the server's prelogin answer numbers them.
#[repr(C)]
pub struct RbwKdf {
    kind: u32,
    iterations: u32,
    memory: u32,
    parallelism: u32,
}

impl RbwKdf {
    fn kdf(&self) -> Option<Kdf> {
        let iterations = NonZeroU32::new(self.iterations)?;
        match self.kind {
            0 => Some(Kdf::PBKDF2 { iterations }),
            1 => Some(Kdf::Argon2id {
                iterations,
                memory: NonZeroU32::new(self.memory)?,
                parallelism: NonZeroU32::new(self.parallelism)?,
            }),
            _ => None,
        }
    }
}

fn master_key(email: &str, password: &str, kdf: &RbwKdf) -> Option<MasterKey> {
    MasterKey::derive(password, &email.trim().to_lowercase(), &kdf.kdf()?).ok()
}

fn password_hash(email: &str, password: &str, kdf: &RbwKdf) -> Option<String> {
    let key = master_key(email, password, kdf)?;
    Some(
        key.derive_master_key_hash(password.as_bytes(), HashPurpose::ServerAuthorization)
            .to_string(),
    )
}

fn user_key(email: &str, password: &str, kdf: &RbwKdf, wrapped: &str) -> Option<String> {
    let key = master_key(email, password, kdf)?;
    let wrapped: EncString = wrapped.parse().ok()?;
    let user_key = key.decrypt_user_key(wrapped).ok()?;
    Some(user_key.to_base64().to_string())
}

unsafe fn text<'a>(pointer: *const c_char) -> Option<&'a str> {
    if pointer.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(pointer) }.to_str().ok()
}

fn owned(value: Option<String>) -> *mut c_char {
    value
        .and_then(|value| CString::new(value).ok())
        .map_or(std::ptr::null_mut(), CString::into_raw)
}

/// # Safety
/// The strings are NUL-terminated and `kdf` is valid. Free the result with `rbw_string_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rbw_password_hash(
    email: *const c_char,
    password: *const c_char,
    kdf: *const RbwKdf,
) -> *mut c_char {
    let (Some(email), Some(password), Some(kdf)) =
        (unsafe { text(email) }, unsafe { text(password) }, unsafe { kdf.as_ref() })
    else {
        return std::ptr::null_mut();
    };
    owned(password_hash(email, password, kdf))
}

/// # Safety
/// As `rbw_password_hash`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rbw_user_key(
    email: *const c_char,
    password: *const c_char,
    kdf: *const RbwKdf,
    wrapped: *const c_char,
) -> *mut c_char {
    let (Some(email), Some(password), Some(kdf), Some(wrapped)) = (
        unsafe { text(email) },
        unsafe { text(password) },
        unsafe { kdf.as_ref() },
        unsafe { text(wrapped) },
    ) else {
        return std::ptr::null_mut();
    };
    owned(user_key(email, password, kdf, wrapped))
}

/// # Safety
/// `value` came from one of the functions above and is not used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rbw_string_free(value: *mut c_char) {
    if !value.is_null() {
        drop(unsafe { CString::from_raw(value) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Also writes what a stand-in server needs for one made-up account, when asked to.
    #[test]
    fn opens_the_user_key_with_the_right_password_only() {
        let kdf = RbwKdf {
            kind: 0,
            iterations: 600_000,
            memory: 0,
            parallelism: 0,
        };
        let (email, password) = ("Stand-In@Example.test", "made-up-test-passphrase");
        let (expected, wrapped) = master_key(email, password, &kdf)
            .and_then(|key| key.make_user_key().ok())
            .expect("user key");
        let wrapped = wrapped.to_string();

        let opened = user_key("stand-in@example.test", password, &kdf, &wrapped).expect("opens");
        assert_eq!(opened, expected.0.to_base64().to_string());
        assert!(user_key(email, "wrong", &kdf, &wrapped).is_none());

        if let Ok(path) = std::env::var("RBW_FIXTURE") {
            let hash = password_hash(email, password, &kdf).expect("hash");
            std::fs::write(path, format!("{email}\n{password}\n{hash}\n{wrapped}\n{opened}\n"))
                .expect("fixture");
        }
    }
}
