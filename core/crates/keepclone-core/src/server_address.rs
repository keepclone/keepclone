//! How the core reads a server address the person typed, and the rule
//! that reading decides: a credential goes to an address that is not
//! `https://` only with the person's confirmation (ADR-0044).
//!
//! The text is read with `url`, the parser reqwest builds every request
//! with, so an address is judged the way it is sent: `HTTP://x` and
//! `http:host` are `http://` addresses here because they are there.
//!
//! A server name typed with no scheme at all completes to `https://`
//! ([`completion_of`]). The completion is an answer for the screen to
//! show, never a reading the gate makes: the gate judges the text a
//! request is built from, and a bare name sent as a base URL is refused
//! without the confirmation.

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

/// The `https://` address a server name typed without a scheme stands
/// for: `https://` and the text with the whitespace around it, and any
/// tab or line break inside it, removed, as `url` reads it.
/// `notes.example.com`, `nas.lan:8080`, `192.168.1.10:8080/keep/` and
/// `[fd00::1]:8080` each complete.
///
/// `None` when the text has a scheme of its own (`http:notes.test`,
/// `mailto:…`), holds `//` anywhere (`http//notes.test` is a mistyped
/// scheme, not a host named `http`), or does not complete to an address
/// [`verdict_on`] reads as [`AddressVerdict::Https`]
/// (`notes example.com`).
///
/// A scheme is what `url` reads as one, except `<name>:<port>`: `url`
/// reads `nas.lan:8080` as the scheme `nas.lan`, and a person means the
/// host `nas.lan` on port 8080. `http` and `https` are always a scheme.
pub fn completion_of(typed: &str) -> Option<String> {
    let typed = typed.trim();
    let as_read = as_url_reads_it(typed);
    if typed.is_empty() || as_read.contains("//") || has_a_scheme(&as_read) {
        return None;
    }
    let completed = format!("https://{as_read}");
    (verdict_on(&completed) == AddressVerdict::Https).then_some(completed)
}

/// The text without the tabs and line breaks `url` drops before it
/// reads anything, so `ht\ttp:x` has the scheme `http` here as there.
fn as_url_reads_it(text: &str) -> String {
    text.chars()
        .filter(|character| !matches!(character, '\t' | '\n' | '\r'))
        .collect()
}

fn has_a_scheme(text: &str) -> bool {
    let Some((name, rest)) = text.split_once(':') else {
        return false;
    };
    if !is_a_scheme_name(name) {
        return false;
    }
    let always_a_scheme =
        name.eq_ignore_ascii_case("http") || name.eq_ignore_ascii_case("https");
    always_a_scheme || !starts_with_a_port(rest)
}

/// A letter, then letters, digits, `+`, `-` or `.` (RFC 3986).
fn is_a_scheme_name(name: &str) -> bool {
    let mut characters = name.chars();
    characters
        .next()
        .is_some_and(|first| first.is_ascii_alphabetic())
        && characters.all(|character| {
            character.is_ascii_alphanumeric() || "+-.".contains(character)
        })
}

/// Whether what follows a colon is a port: digits, up to the path, the
/// query or the fragment.
fn starts_with_a_port(rest: &str) -> bool {
    let port = rest.split(['/', '?', '#']).next().unwrap_or_default();
    !port.is_empty() && port.bytes().all(|byte| byte.is_ascii_digit())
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
