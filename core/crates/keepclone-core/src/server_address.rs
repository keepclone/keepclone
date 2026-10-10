//! How the core reads a server address the person typed, and the rule
//! that reading decides: a credential goes to an address that is not
//! `https://` only with the person's confirmation (ADR-0044).
//!
//! The text is read with `url`, the parser reqwest builds every request
//! with, so an address is judged the way it is sent: `HTTP://x` and
//! `http:host` are `http://` addresses here because they are there.

use url::Url;

use crate::application::AddressVerdict;

/// What `typed` is as a server address. Whitespace around it is
/// ignored; anything that does not parse, has a scheme other than
/// `http` or `https`, or names no host is [`AddressVerdict::Unusable`].
pub fn verdict_on(typed: &str) -> AddressVerdict {
    let typed = typed.trim();
    if typed.is_empty() {
        return AddressVerdict::Empty;
    }
    let Ok(parsed) = Url::parse(typed) else {
        return AddressVerdict::Unusable;
    };
    if parsed.host().is_none() {
        return AddressVerdict::Unusable;
    }
    match parsed.scheme() {
        "https" => AddressVerdict::Https,
        "http" => AddressVerdict::Http,
        _ => AddressVerdict::Unusable,
    }
}

/// Whether a credential may go to `base_url`: always to an `https://`
/// address, and to any other only with the person's confirmation.
///
/// It fails closed. Text that is not a usable address is refused like
/// `http://` is, because joining a path to it can still make an
/// `http://` request (`http:` and `/auth/enrol` is
/// `http://auth/enrol`).
pub(crate) fn may_carry_a_credential(
    base_url: &str,
    plain_http_confirmed: bool,
) -> bool {
    plain_http_confirmed || verdict_on(base_url) == AddressVerdict::Https
}
