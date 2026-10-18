//! The check no compiler makes: that every enum the shells' vocabulary
//! declares, and every struct in it carrying a secret, has an attribute
//! stub beside this crate's `api.rs`.
//!
//! A foreign enum with a data-carrying variant is forced opaque unless
//! an override says otherwise, and the generator says nothing when it
//! does that (`core/doc/architecture/bindings.md`). So an enum added to
//! `application/messages.rs` with no line in
//! `src/third_party/keepclone_core/application/messages.rs` crosses as a
//! handle with no fields: every screen reading it compiles, and the
//! value is empty. This is what fails instead.
//!
//! It reads both files as text rather than parsing them, because the
//! claim is about a name appearing in two places and nothing more.

const VOCABULARY: &str =
    include_str!("../../../crates/keepclone-core/src/application/messages.rs");

const STUBS: &str =
    include_str!("../src/third_party/keepclone_core/application/messages.rs");

#[test]
fn every_enum_the_vocabulary_declares_has_a_stub_beside_the_binding() {
    let declared = enums_of(VOCABULARY);
    let stubbed = enums_of(STUBS);

    let missing: Vec<&String> = declared
        .iter()
        .filter(|name| !stubbed.contains(name))
        .collect();

    assert!(
        missing.is_empty(),
        "these enums cross as opaque handles with nothing in them, \
         because src/third_party/keepclone_core/application/messages.rs \
         does not name them: {missing:?}"
    );
}

#[test]
fn no_stub_names_an_enum_the_vocabulary_has_dropped() {
    let declared = enums_of(VOCABULARY);
    let stubbed = enums_of(STUBS);

    let stale: Vec<&String> = stubbed
        .iter()
        .filter(|name| !declared.contains(name))
        .collect();

    assert!(
        stale.is_empty(),
        "these stubs override an item the vocabulary does not \
         declare: {stale:?}"
    );
}

/// A struct with a `SecretString` among its fields crosses as a handle
/// too, though every field of its own is `pub`: the secret is a handle,
/// and the generator makes the struct around it one, saying so only at
/// `INFO` (`core/doc/architecture/bindings.md`). So every such struct
/// needs a stub as well.
#[test]
fn every_struct_carrying_a_secret_has_a_stub_beside_the_binding() {
    let carrying = structs_carrying_a_secret(VOCABULARY);
    let stubbed = structs_of(STUBS);

    let missing: Vec<&String> = carrying
        .iter()
        .filter(|name| !stubbed.contains(name))
        .collect();

    assert!(
        !carrying.is_empty(),
        "the vocabulary carries a secret in a struct"
    );
    assert!(
        missing.is_empty(),
        "these structs cross as opaque handles, because \
         src/third_party/keepclone_core/application/messages.rs does not \
         name them: {missing:?}"
    );
}

/// The `pub struct`s a file declares at its top level whose body names a
/// `SecretString`.
fn structs_carrying_a_secret(source: &str) -> Vec<String> {
    let mut carrying = Vec::new();
    let mut open: Option<String> = None;
    for line in source.lines() {
        if let Some(rest) = line.strip_prefix("pub struct ") {
            open = rest.split_whitespace().next().map(str::to_owned);
            continue;
        }
        if line == "}" {
            open = None;
            continue;
        }
        if let Some(name) = &open
            && line.contains("SecretString")
            && !carrying.contains(name)
        {
            carrying.push(name.clone());
        }
    }
    carrying
}

/// The names of the `pub struct`s a file declares, at its top level.
fn structs_of(source: &str) -> Vec<String> {
    source
        .lines()
        .filter_map(|line| line.strip_prefix("pub struct "))
        .filter_map(|rest| rest.split_whitespace().next())
        .map(|name| name.trim_end_matches(['{', '}']).to_owned())
        .collect()
}

/// The names of the `pub enum`s a file declares, at its top level.
fn enums_of(source: &str) -> Vec<String> {
    source
        .lines()
        .filter_map(|line| line.strip_prefix("pub enum "))
        .filter_map(|rest| rest.split_whitespace().next())
        .map(|name| name.trim_end_matches('{').to_owned())
        .collect()
}
