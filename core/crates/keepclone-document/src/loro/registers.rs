//! A note's fields as Loro stores them: last-writer-wins registers in
//! one map, ADR-0039's `meta`. "Meta" is this storage and nothing more;
//! the note has typed fields, and this module is the one place a field
//! becomes a register and a register a field.
//!
//! **A stored register is whatever a writer put there.** The map is a
//! CRDT's, the server cannot check a ciphertext, and a pulled note may
//! carry any value under any name. So every read applies its field's
//! rule and answers [`BrokenNote`] for a value that breaks it, never a
//! default (ADR-0039). The colour is the exception: any text is kept,
//! and anything else reads as Default (ADR-0033 r5). A register under a
//! name no field has is never read.
//!
//! ```text
//! field            stored as                absent   broken
//! pinned,          Bool                     false    any other value
//!  archived,
//!  show_checkboxes
//! colour           text, verbatim           None     never
//! rank             text                     broken   not text, or not
//!                                                    a Rank
//! created_at       I64                      broken   not an integer
//! trashed_at       I64                      None     not an integer
//! copy_of +        two texts; the cause     both:    one alone, not
//!  copy_cause       horizon or               None     text, or an
//!                   deleted_elsewhere                 unknown cause
//! ```

use loro::{LoroMap, LoroValue, ValueOrContainer};

use crate::document::DocumentError;
use crate::model::{
    BrokenNote, BrokenRule, CopyCause, CopyOrigin, FieldWrite, NoteField,
    Timestamp,
};
use crate::rank::Rank;

/// The root map the registers live in.
pub(super) const META: &str = "meta";

/// The registers, by the name each is stored under.
#[derive(Clone, Copy, Debug)]
enum MetaKey {
    Pinned,
    Archived,
    ShowCheckboxes,
    Colour,
    Rank,
    CreatedAt,
    TrashedAt,
    CopyOf,
    CopyCause,
}

impl MetaKey {
    fn name(self) -> &'static str {
        match self {
            Self::Pinned => "pinned",
            Self::Archived => "archived",
            Self::ShowCheckboxes => "show_checkboxes",
            Self::Colour => "colour",
            Self::Rank => "rank",
            Self::CreatedAt => "created_at",
            Self::TrashedAt => "trashed_at",
            Self::CopyOf => "copy_of",
            Self::CopyCause => "copy_cause",
        }
    }
}

/// What a register holds, as far as any field's rule cares.
#[derive(Clone, Debug, PartialEq)]
enum MetaValue {
    Absent,
    Bool(bool),
    Integer(i64),
    Text(String),
    /// Any other Loro value, a container included.
    Other,
}

fn stored(map: &LoroMap, key: MetaKey) -> MetaValue {
    match map.get(key.name()) {
        None => MetaValue::Absent,
        Some(ValueOrContainer::Value(value)) => match value {
            LoroValue::Bool(value) => MetaValue::Bool(value),
            LoroValue::I64(value) => MetaValue::Integer(value),
            LoroValue::String(value) => MetaValue::Text(value.to_string()),
            _ => MetaValue::Other,
        },
        Some(ValueOrContainer::Container(_)) => MetaValue::Other,
    }
}

fn broken(field: NoteField, rule: BrokenRule) -> BrokenNote {
    BrokenNote { field, rule }
}

pub(super) fn pinned(map: &LoroMap) -> Result<bool, BrokenNote> {
    flag(map, MetaKey::Pinned, NoteField::Pinned)
}

pub(super) fn archived(map: &LoroMap) -> Result<bool, BrokenNote> {
    flag(map, MetaKey::Archived, NoteField::Archived)
}

pub(super) fn show_checkboxes(map: &LoroMap) -> Result<bool, BrokenNote> {
    flag(map, MetaKey::ShowCheckboxes, NoteField::ShowCheckboxes)
}

/// A flag: absent is `false`.
fn flag(
    map: &LoroMap,
    key: MetaKey,
    field: NoteField,
) -> Result<bool, BrokenNote> {
    match stored(map, key) {
        MetaValue::Absent => Ok(false),
        MetaValue::Bool(value) => Ok(value),
        _ => Err(broken(field, BrokenRule::NotItsType)),
    }
}

pub(super) fn colour(map: &LoroMap) -> Option<String> {
    match stored(map, MetaKey::Colour) {
        MetaValue::Text(colour) => Some(colour),
        _ => None,
    }
}

pub(super) fn rank(map: &LoroMap) -> Result<Rank, BrokenNote> {
    let field = NoteField::Rank;
    match stored(map, MetaKey::Rank) {
        MetaValue::Absent => Err(broken(field, BrokenRule::Absent)),
        MetaValue::Text(text) => {
            Rank::parse(&text).map_err(|_| broken(field, BrokenRule::NotARank))
        }
        _ => Err(broken(field, BrokenRule::NotItsType)),
    }
}

pub(super) fn created_at(map: &LoroMap) -> Result<Timestamp, BrokenNote> {
    let field = NoteField::CreatedAt;
    match stored(map, MetaKey::CreatedAt) {
        MetaValue::Absent => Err(broken(field, BrokenRule::Absent)),
        MetaValue::Integer(at) => Ok(at),
        _ => Err(broken(field, BrokenRule::NotItsType)),
    }
}

pub(super) fn trashed_at(
    map: &LoroMap,
) -> Result<Option<Timestamp>, BrokenNote> {
    match stored(map, MetaKey::TrashedAt) {
        MetaValue::Absent => Ok(None),
        MetaValue::Integer(at) => Ok(Some(at)),
        _ => Err(broken(NoteField::TrashedAt, BrokenRule::NotItsType)),
    }
}

pub(super) fn copy_origin(
    map: &LoroMap,
) -> Result<Option<CopyOrigin>, BrokenNote> {
    let fault = |rule| broken(NoteField::CopyOrigin, rule);
    let of = stored(map, MetaKey::CopyOf);
    let cause = stored(map, MetaKey::CopyCause);
    match (of, cause) {
        (MetaValue::Absent, MetaValue::Absent) => Ok(None),
        (MetaValue::Absent, _) | (_, MetaValue::Absent) => {
            Err(fault(BrokenRule::HalfACopyOrigin))
        }
        (MetaValue::Text(of), MetaValue::Text(cause)) => {
            let cause = CopyCause::named(&cause)
                .ok_or(fault(BrokenRule::UnknownCopyCause))?;
            Ok(Some(CopyOrigin { of, cause }))
        }
        _ => Err(fault(BrokenRule::NotItsType)),
    }
}

/// Stores `write`: a value under its register, or the register taken off
/// for a colour or a stamp of `None`. A copy origin writes `copy_of`,
/// then `copy_cause`.
pub(super) fn write(
    map: &LoroMap,
    write: FieldWrite,
) -> Result<(), DocumentError> {
    match write {
        FieldWrite::Pinned(on) => insert(map, MetaKey::Pinned, on),
        FieldWrite::Archived(on) => insert(map, MetaKey::Archived, on),
        FieldWrite::ShowCheckboxes(on) => {
            insert(map, MetaKey::ShowCheckboxes, on)
        }
        FieldWrite::Colour(Some(colour)) => {
            insert(map, MetaKey::Colour, colour)
        }
        FieldWrite::Colour(None) => remove(map, MetaKey::Colour),
        FieldWrite::Rank(rank) => {
            insert(map, MetaKey::Rank, String::from(rank))
        }
        FieldWrite::CreatedAt(at) => insert(map, MetaKey::CreatedAt, at),
        FieldWrite::TrashedAt(Some(at)) => insert(map, MetaKey::TrashedAt, at),
        FieldWrite::TrashedAt(None) => remove(map, MetaKey::TrashedAt),
        FieldWrite::Copy(origin) => {
            insert(map, MetaKey::CopyOf, origin.of)?;
            insert(map, MetaKey::CopyCause, origin.cause.name())
        }
    }
}

fn insert(
    map: &LoroMap,
    key: MetaKey,
    value: impl Into<LoroValue>,
) -> Result<(), DocumentError> {
    map.insert(key.name(), value.into())
        .map_err(|error| DocumentError::Refused(error.to_string()))
}

fn remove(map: &LoroMap, key: MetaKey) -> Result<(), DocumentError> {
    map.delete(key.name())
        .map_err(|error| DocumentError::Refused(error.to_string()))
}

/// Every row of the module's table, read off a map a test writes raw,
/// which no caller outside this module can do.
#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use loro::{LoroDoc, LoroList};

    use super::*;

    /// A map holding `entries`, each written raw under its name.
    fn map_holding(entries: &[(&str, LoroValue)]) -> LoroMap {
        let doc = LoroDoc::new();
        let map = doc.get_map(META);
        for (name, value) in entries {
            map.insert(name, value.clone()).unwrap();
        }
        map
    }

    fn text(value: &str) -> LoroValue {
        LoroValue::from(value)
    }

    fn fault(field: NoteField, rule: BrokenRule) -> BrokenNote {
        BrokenNote { field, rule }
    }

    type FlagRead = fn(&LoroMap) -> Result<bool, BrokenNote>;

    const FLAGS: [(&str, NoteField, FlagRead); 3] = [
        ("pinned", NoteField::Pinned, pinned),
        ("archived", NoteField::Archived, archived),
        (
            "show_checkboxes",
            NoteField::ShowCheckboxes,
            show_checkboxes,
        ),
    ];

    #[test]
    fn an_absent_flag_reads_false_and_a_stored_one_as_stored() {
        for (name, _, read) in FLAGS {
            let absent = map_holding(&[]);
            let on = map_holding(&[(name, LoroValue::Bool(true))]);
            let off = map_holding(&[(name, LoroValue::Bool(false))]);

            assert_eq!(read(&absent), Ok(false), "{name}");
            assert_eq!(read(&on), Ok(true), "{name}");
            assert_eq!(read(&off), Ok(false), "{name}");
        }
    }

    #[test]
    fn a_flag_holding_anything_but_a_bool_is_broken() {
        for (name, field, read) in FLAGS {
            for value in [LoroValue::I64(1), text("true"), LoroValue::Null] {
                let map = map_holding(&[(name, value)]);

                let answered = read(&map);

                let rule = BrokenRule::NotItsType;
                assert_eq!(answered, Err(fault(field, rule)), "{name}");
            }
        }
    }

    #[test]
    fn a_flag_holding_a_container_is_broken() {
        let doc = LoroDoc::new();
        let map = doc.get_map(META);
        map.insert_container("pinned", LoroList::new()).unwrap();

        let read = pinned(&map);

        let rule = BrokenRule::NotItsType;
        assert_eq!(read, Err(fault(NoteField::Pinned, rule)));
    }

    #[test]
    fn any_colour_text_reads_back_verbatim() {
        let long = "x".repeat(200);
        for colour in ["#fff475", "not a colour", "", long.as_str()] {
            let map = map_holding(&[("colour", text(colour))]);

            assert_eq!(super::colour(&map).as_deref(), Some(colour));
        }
    }

    #[test]
    fn a_colour_absent_or_not_text_reads_as_default_and_is_never_broken() {
        assert_eq!(super::colour(&map_holding(&[])), None);
        for value in [LoroValue::I64(3), LoroValue::Bool(true)] {
            let map = map_holding(&[("colour", value)]);

            assert_eq!(super::colour(&map), None);
        }
    }

    #[test]
    fn a_rank_reads_when_it_is_one_a_rank_can_be_minted_against() {
        let map = map_holding(&[("rank", text("gn"))]);

        assert_eq!(rank(&map), Ok(Rank::parse("gn").unwrap()));
    }

    #[test]
    fn a_rank_absent_empty_outside_a_to_z_or_ending_in_a_is_broken() {
        let field = NoteField::Rank;
        let absent = map_holding(&[]);
        assert_eq!(rank(&absent), Err(fault(field, BrokenRule::Absent)));
        for value in ["", "Gn", "n1", "na"] {
            let map = map_holding(&[("rank", text(value))]);

            let read = rank(&map);

            assert_eq!(
                read,
                Err(fault(field, BrokenRule::NotARank)),
                "{value}"
            );
        }
        let number = map_holding(&[("rank", LoroValue::I64(3))]);
        assert_eq!(rank(&number), Err(fault(field, BrokenRule::NotItsType)));
    }

    #[test]
    fn a_creation_date_is_an_integer_and_every_note_has_one() {
        let field = NoteField::CreatedAt;
        let stored = map_holding(&[("created_at", LoroValue::I64(5))]);
        let absent = map_holding(&[]);
        let as_text = map_holding(&[("created_at", text("5"))]);

        assert_eq!(created_at(&stored), Ok(5));
        assert_eq!(created_at(&absent), Err(fault(field, BrokenRule::Absent)));
        assert_eq!(
            created_at(&as_text),
            Err(fault(field, BrokenRule::NotItsType))
        );
    }

    #[test]
    fn a_trash_stamp_absent_is_none_and_not_an_integer_is_broken() {
        let stamped = map_holding(&[("trashed_at", LoroValue::I64(9))]);
        let absent = map_holding(&[]);
        let as_text = map_holding(&[("trashed_at", text("yesterday"))]);

        assert_eq!(trashed_at(&stamped), Ok(Some(9)));
        assert_eq!(trashed_at(&absent), Ok(None));
        assert_eq!(
            trashed_at(&as_text),
            Err(fault(NoteField::TrashedAt, BrokenRule::NotItsType))
        );
    }

    #[test]
    fn a_copy_origin_reads_from_both_marks_and_neither_is_no_copy() {
        let both = map_holding(&[
            ("copy_of", text("the-note")),
            ("copy_cause", text("deleted_elsewhere")),
        ]);

        assert_eq!(copy_origin(&map_holding(&[])), Ok(None));
        assert_eq!(
            copy_origin(&both),
            Ok(Some(CopyOrigin {
                of: "the-note".to_owned(),
                cause: CopyCause::DeletedElsewhere,
            }))
        );
    }

    #[test]
    fn a_copy_origin_with_one_mark_not_text_or_an_unknown_cause_is_broken() {
        let cases = [
            (vec![("copy_of", text("n"))], BrokenRule::HalfACopyOrigin),
            (
                vec![("copy_cause", text("horizon"))],
                BrokenRule::HalfACopyOrigin,
            ),
            (
                vec![("copy_of", text("n")), ("copy_cause", text("moved"))],
                BrokenRule::UnknownCopyCause,
            ),
            (
                vec![
                    ("copy_of", LoroValue::I64(1)),
                    ("copy_cause", text("horizon")),
                ],
                BrokenRule::NotItsType,
            ),
        ];
        for (entries, rule) in cases {
            let map = map_holding(&entries);

            let read = copy_origin(&map);

            assert_eq!(
                read,
                Err(fault(NoteField::CopyOrigin, rule)),
                "{rule:?}"
            );
        }
    }

    #[test]
    fn a_register_under_a_name_no_field_has_is_never_read() {
        let map = map_holding(&[
            ("copied_from", text("the-note")),
            ("copy_cause", text("horizon")),
        ]);

        let read = copy_origin(&map);

        let rule = BrokenRule::HalfACopyOrigin;
        assert_eq!(read, Err(fault(NoteField::CopyOrigin, rule)));
    }

    #[test]
    fn a_broken_read_names_the_field_and_the_rule_and_never_the_value() {
        let map = map_holding(&[("rank", text("SECRET"))]);

        let message = rank(&map).unwrap_err().to_string();

        assert_eq!(message, "the note's rank is not a rank");
        assert!(!message.contains("SECRET"));
    }

    #[test]
    fn each_write_reads_back_as_the_value_written() {
        let map = map_holding(&[]);
        let origin = CopyOrigin {
            of: "the-note".to_owned(),
            cause: CopyCause::Horizon,
        };
        let writes = [
            FieldWrite::Pinned(true),
            FieldWrite::Archived(true),
            FieldWrite::ShowCheckboxes(true),
            FieldWrite::Colour(Some("#fff475".to_owned())),
            FieldWrite::Rank(Rank::parse("g").unwrap()),
            FieldWrite::CreatedAt(5),
            FieldWrite::TrashedAt(Some(9)),
            FieldWrite::Copy(origin.clone()),
        ];
        for each in writes {
            write(&map, each).unwrap();
        }

        assert_eq!(pinned(&map), Ok(true));
        assert_eq!(archived(&map), Ok(true));
        assert_eq!(show_checkboxes(&map), Ok(true));
        assert_eq!(super::colour(&map).as_deref(), Some("#fff475"));
        assert_eq!(rank(&map).unwrap().as_str(), "g");
        assert_eq!(created_at(&map), Ok(5));
        assert_eq!(trashed_at(&map), Ok(Some(9)));
        assert_eq!(copy_origin(&map), Ok(Some(origin)));
    }

    #[test]
    fn a_colour_or_a_stamp_of_none_takes_the_register_off() {
        let map = map_holding(&[
            ("colour", text("#fff475")),
            ("trashed_at", LoroValue::I64(9)),
        ]);

        write(&map, FieldWrite::Colour(None)).unwrap();
        write(&map, FieldWrite::TrashedAt(None)).unwrap();

        assert!(map.get("colour").is_none());
        assert!(map.get("trashed_at").is_none());
    }
}
