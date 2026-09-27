//! The order someone reading an alphabetical list expects.
//!
//! Comparing code points puts every accented letter after `z`: "Ärzte"
//! lands past "Zoo" instead of next to "Arzt". That is wrong in German
//! and in most languages that decorate Latin letters at all, and it is
//! wrong in a way a reader notices at once.
//!
//! So the comparison folds first: case is ignored, `ß` becomes `ss`, and
//! an accent is stripped to its base letter — the order German calls
//! DIN 5007-1. Names that fold alike fall back to the originals, so the
//! order is total and "Strasse" and "Straße" always land the same way
//! round rather than depending on which the list met first.
//!
//! **What this is not: a locale-aware collator.** Swedish sorts `ä` after
//! `z` on purpose and this gets that wrong; doing it properly needs ICU
//! collation. One wrong locale beats every locale being wrong, and the
//! Dart list this replaces made the same trade.
//!
//! **The same fold answers a search**, as it did in the Dart client this
//! replaces: typing `zurich` finds "Zürich" because a reader who files
//! the two together expects to find one by the other. A search only
//! chooses what a list draws; whether two names are one label is the
//! document crate's fold, which keeps accents.
//!
//! The table is written out rather than pulled in as a dependency, the
//! way this repository already writes its colour pairs as a table. A
//! letter outside it sorts by its own code point.

use std::cmp::Ordering;

/// Two names, ordered as a reader expects. Total: names that fold alike
/// are separated by the originals.
pub(super) fn compare_names(left: &str, right: &str) -> Ordering {
    fold_name(left)
        .cmp(&fold_name(right))
        .then_with(|| left.to_lowercase().cmp(&right.to_lowercase()))
}

/// Whether `name` contains `query` as a reader searching a list means
/// it: both folded by [`fold_name`], so case, accents and `ß` do not
/// keep "Zürich" from answering `zurich`. Neither is trimmed, and an
/// empty query is in every name.
pub(super) fn name_contains(name: &str, query: &str) -> bool {
    fold_name(name).contains(&fold_name(query))
}

/// The key [`compare_names`] compares: lower-cased, `ß` expanded, and
/// every accent stripped to its base letter.
///
/// `ß` is expanded before the table runs because the table maps it to a
/// single `s`, which would file "Straße" beside "Strase" rather than
/// beside "Strasse".
pub(super) fn fold_name(name: &str) -> String {
    let mut folded = String::with_capacity(name.len());
    for letter in name.chars().flat_map(char::to_lowercase) {
        match base_of(letter) {
            Some(base) => folded.push_str(base),
            None => folded.push(letter),
        }
    }
    folded
}

/// The base letter of a decorated lower-case one, or `None` for a
/// character that is its own base.
///
/// The Latin-1 Supplement and Latin Extended-A blocks, which is every
/// letter a European name is written with.
fn base_of(letter: char) -> Option<&'static str> {
    let base = match letter {
        'à' | 'á' | 'â' | 'ã' | 'ä' | 'å' | 'ā' | 'ă' | 'ą' => "a",
        'æ' => "ae",
        'ç' | 'ć' | 'ĉ' | 'ċ' | 'č' => "c",
        'ď' | 'đ' | 'ð' => "d",
        'è' | 'é' | 'ê' | 'ë' | 'ē' | 'ĕ' | 'ė' | 'ę' | 'ě' => "e",
        'ĝ' | 'ğ' | 'ġ' | 'ģ' => "g",
        'ĥ' | 'ħ' => "h",
        'ì' | 'í' | 'î' | 'ï' | 'ĩ' | 'ī' | 'ĭ' | 'į' | 'ı' => "i",
        'ĳ' => "ij",
        'ĵ' => "j",
        'ķ' | 'ĸ' => "k",
        'ĺ' | 'ļ' | 'ľ' | 'ŀ' | 'ł' => "l",
        'ñ' | 'ń' | 'ņ' | 'ň' | 'ŉ' | 'ŋ' => "n",
        'ò' | 'ó' | 'ô' | 'õ' | 'ö' | 'ø' | 'ō' | 'ŏ' | 'ő' => "o",
        'œ' => "oe",
        'ŕ' | 'ŗ' | 'ř' => "r",
        'ś' | 'ŝ' | 'ş' | 'š' | 'ſ' => "s",
        'ß' => "ss",
        'ţ' | 'ť' | 'ŧ' => "t",
        'þ' => "th",
        'ù' | 'ú' | 'û' | 'ü' | 'ũ' | 'ū' | 'ŭ' | 'ů' | 'ű' | 'ų' => {
            "u"
        }
        'ŵ' => "w",
        'ý' | 'ÿ' | 'ŷ' => "y",
        'ź' | 'ż' | 'ž' => "z",
        _ => return None,
    };
    Some(base)
}
