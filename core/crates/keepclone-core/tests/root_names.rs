//! The check the binding generator does not make for us: that no bare
//! name at this crate's root names a different type from one the shells'
//! vocabulary, `application/messages.rs`, declares.
//!
//! `flutter_rust_bridge` keys every type on its bare name and, given two,
//! binds an arbitrary one and says so only at `INFO`
//! (`core/doc/architecture/bindings.md`, "A type's bare name has to be
//! unique across everything scanned"). Its own collision row cannot see a
//! name the root re-exports from another crate, so the document's `Note`
//! beside the vocabulary's would pass it today and bind wrongly the day
//! the generator follows the re-export. This is what fails instead.
//!
//! One item reached two ways is not two types: a name taken from
//! `application`, which re-exports the vocabulary, under the name it has
//! there is the vocabulary's own item. A rename is judged by the item it
//! names, so `application::Session as Reply` is refused.
//!
//! Both files are read as text, because the claim is about a name
//! appearing in two places and nothing more. That reading cannot see
//! what a glob brings, so **any `pub use …::*` at the root is refused**,
//! the vocabulary's own included. What it does not read: a nested group
//! (`a::{b::{C}, D}`), and a `pub use` written inside a macro call, whose
//! indented lines it skips as it skips a module's. `lib.rs` has neither.

const ROOT: &str = include_str!("../src/lib.rs");

const VOCABULARY: &str = include_str!("../src/application/messages.rs");

/// The paths through which the root reaches the vocabulary's own items.
const VOCABULARY_PATHS: [&str; 2] = ["application", "application::messages"];

#[test]
fn no_root_name_is_a_different_type_from_one_the_vocabulary_declares() {
    let doubled = doubled_names(ROOT, VOCABULARY);

    assert!(
        doubled.is_empty(),
        "these names stand at keepclone_core's root and in \
         application::messages as two different types, so a binding \
         generator may bind either; move the root's off it, as \
         account_api and document_api do. A glob is named by its path, \
         because what it brings cannot be read: {doubled:?}"
    );
}

#[test]
fn the_reading_finds_the_roots_exports_and_the_vocabularys_types() {
    let root: Vec<String> = root_exports(ROOT)
        .into_iter()
        .map(|export| export.name)
        .collect();
    let vocabulary = declared_types(VOCABULARY);

    for name in ["Account", "Phase", "Storage", "version"] {
        assert!(root.iter().any(|found| found == name), "root: {name}");
    }
    for name in ["Note", "Line", "Heading", "Mark", "Phase"] {
        assert!(vocabulary.iter().any(|found| found == name), "{name}");
    }
}

#[test]
fn a_document_type_re_exported_at_the_root_is_named() {
    let root = "pub use keepclone_document::{\n    Anchor, Note,\n};\n\
                pub use keepclone_document::Emphasis as Mark;\n";
    let vocabulary = "pub struct Note {\n}\npub enum Mark {\n}\n";

    let doubled = doubled_names(root, vocabulary);

    assert_eq!(doubled, ["Note", "Mark"]);
}

#[test]
fn one_item_reached_through_application_is_not_a_collision() {
    let root = "pub use application::{Application, Phase};\n\
                pub use application::messages::Note;\n";
    let vocabulary = "pub enum Phase {\n}\npub struct Note {\n}\n";

    let doubled = doubled_names(root, vocabulary);

    assert!(doubled.is_empty(), "{doubled:?}");
}

#[test]
fn a_glob_at_the_root_is_refused_whatever_it_brings() {
    let root = "pub use keepclone_document::*;\n\
                pub use application::messages::*;\n";
    let vocabulary = "pub struct Note {\n}\n";

    let doubled = doubled_names(root, vocabulary);

    assert_eq!(
        doubled,
        ["keepclone_document::*", "application::messages::*"]
    );
}

#[test]
fn another_item_renamed_from_application_is_named() {
    let root = "pub use application::Session as Reply;\n\
                pub use application::{Phase as Status, Note as Note};\n";
    let vocabulary = "pub enum Reply {\n}\npub struct Status {\n}\n\
                      pub enum Phase {\n}\npub struct Note {\n}\n";

    let doubled = doubled_names(root, vocabulary);

    assert_eq!(doubled, ["Reply", "Status"]);
}

/// The root exports the guard refuses: each glob by its path, and each
/// name a vocabulary type has that is not the vocabulary's own item.
fn doubled_names(root: &str, vocabulary: &str) -> Vec<String> {
    let declared = declared_types(vocabulary);
    root_exports(root)
        .into_iter()
        .filter_map(|export| export.refused(&declared))
        .collect()
}

/// One name the root makes public.
struct Export {
    /// The name it is public under: the alias, where there is one.
    name: String,
    /// The item's own name, before any `as`; `*` for a glob.
    item: String,
    /// Where it is taken from, `crate` for an item declared at the root.
    path: String,
}

impl Export {
    /// A glob is refused by its path, because a text reading cannot see
    /// the names it brings. A vocabulary name passes only as the
    /// vocabulary's own item: taken from `application` under the name it
    /// already has there.
    fn refused(self, declared: &[String]) -> Option<String> {
        if self.item == "*" {
            return Some(format!("{}::*", self.path));
        }
        let own_item = VOCABULARY_PATHS.contains(&self.path.as_str())
            && self.item == self.name;
        (declared.contains(&self.name) && !own_item).then_some(self.name)
    }
}

/// Each name the root makes public: `pub use` statements and items
/// declared there, at the top level only.
fn root_exports(source: &str) -> Vec<Export> {
    let mut exports = Vec::new();
    for statement in top_level_statements(source) {
        if let Some(rest) = statement.strip_prefix("pub use ") {
            exports.extend(re_exports(rest));
        } else if let Some(name) = declared_name(&statement, &ITEM_KINDS) {
            exports.push(Export {
                item: name.clone(),
                name,
                path: "crate".to_owned(),
            });
        }
    }
    exports
}

/// The source's unindented lines, with a `pub use` running over several
/// lines joined into one statement.
fn top_level_statements(source: &str) -> Vec<String> {
    let mut statements = Vec::new();
    let mut open: Option<String> = None;
    for line in source.lines() {
        if let Some(statement) = open.as_mut() {
            statement.push_str(line.trim());
        } else if !line.starts_with(char::is_whitespace) {
            open = Some(line.to_owned());
        }
        let ends = open.as_deref().is_some_and(|statement| {
            !statement.starts_with("pub use ") || statement.ends_with(';')
        });
        if ends {
            statements.extend(open.take());
        }
    }
    statements
}

/// `path::{A, B as C, *};`, `path::A;` or `path::*;` as one export each.
fn re_exports(rest: &str) -> Vec<Export> {
    let rest = rest.trim_end_matches(';');
    let (path, entries) = match rest.split_once("::{") {
        Some((path, entries)) => (path, entries.trim_end_matches('}')),
        None => rest.rsplit_once("::").unwrap_or(("", rest)),
    };
    let path = path.trim_start_matches("crate::");
    entries
        .split(',')
        .map(str::trim)
        .filter(|entry| !entry.is_empty())
        .map(|entry| export_of(entry, path))
        .collect()
}

/// One entry of a `pub use`, `B` or `B as C`.
fn export_of(entry: &str, path: &str) -> Export {
    let (item, name) = entry.split_once(" as ").unwrap_or((entry, entry));
    let last_segment =
        |text: &str| text.trim().rsplit("::").next().unwrap_or("").to_owned();
    Export {
        name: last_segment(name),
        item: last_segment(item),
        path: path.to_owned(),
    }
}

/// The names of the types a file declares at its top level.
fn declared_types(source: &str) -> Vec<String> {
    source
        .lines()
        .filter_map(|line| declared_name(line, &TYPE_KINDS))
        .collect()
}

const TYPE_KINDS: [&str; 4] = ["struct", "enum", "type", "trait"];

const ITEM_KINDS: [&str; 7] =
    ["struct", "enum", "type", "trait", "fn", "mod", "const"];

/// The name a `pub` declaration of one of `kinds` on this line
/// introduces.
fn declared_name(line: &str, kinds: &[&str]) -> Option<String> {
    let (kind, rest) = line.strip_prefix("pub ")?.split_once(' ')?;
    if !kinds.contains(&kind) {
        return None;
    }
    let name: String = rest
        .chars()
        .take_while(|character| {
            character.is_alphanumeric() || *character == '_'
        })
        .collect();
    (!name.is_empty()).then_some(name)
}
