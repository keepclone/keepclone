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
//! **It folds what the old client's fold did**, the `diacritic` 0.1.6
//! table under `name_order.dart`: Latin-1 through Latin Extended-D,
//! Latin Extended Additional (Vietnamese), the IPA letters that table
//! named, circled and full-width letters, and the `ﬀ` `ﬁ` `ﬂ` `ﬃ` `ﬄ`
//! ligatures. An accent typed as a mark of its own (U+0300–U+036F) is
//! dropped, so "e" + U+0301 reads as "é" does, and a no-break space
//! reads as a space. Three entries of that table are not followed,
//! being slips rather than anything a reader relied on: `ſ` filed under
//! `l`, the Cyrillic `ԉ` under `n` and the NKo digit zero `߀` under
//! `o`. `ð`, `ĸ`, `ŋ` and `ĳ`, which it left alone, fold here.
//!
//! The table is written out rather than pulled in as a dependency, the
//! way this repository already writes its colour pairs as a table:
//! Unicode decomposition reaches only the accents that decompose, and
//! its compatibility form folds far more than the old client did (`²`,
//! `½`). A letter outside the table sorts by its own code point — so a
//! precomposed letter of another script keeps its accent, though the
//! same letter typed with a separate mark loses it, as in the old
//! client.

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

/// The key [`compare_names`] compares: lower-cased, `ß` expanded, every
/// accent stripped to its base letter, and every accent typed as a mark
/// of its own dropped.
///
/// The table maps `ß` to two letters, `ss`, rather than to a single `s`,
/// so "Straße" files beside "Strasse" and not beside "Strase".
pub(super) fn fold_name(name: &str) -> String {
    let mut folded = String::with_capacity(name.len());
    for letter in name.chars().flat_map(char::to_lowercase) {
        if is_combining_mark(letter) {
            continue;
        }
        match base_of(letter) {
            Some(base) => folded.push_str(base),
            None => folded.push(letter),
        }
    }
    folded
}

/// Whether `letter` is in the Combining Diacritical Marks block: an
/// accent typed after its letter rather than as part of it, which is
/// every mark Latin and Vietnamese are written with.
fn is_combining_mark(letter: char) -> bool {
    ('\u{300}'..='\u{36f}').contains(&letter)
}

/// The base letter of a decorated lower-case one, or `None` for a
/// character that is its own base.
fn base_of(letter: char) -> Option<&'static str> {
    match letter {
        '\u{a0}'..='\u{17f}' => latin_1_and_extended_a(letter),
        '\u{180}'..='\u{2af}' => latin_extended_b_and_ipa(letter),
        '\u{1e00}'..='\u{1eff}' => latin_extended_additional(letter),
        'ⓐ'..='ⓩ' => alphabet_letter(letter, 'ⓐ'),
        'ａ'..='ｚ' => alphabet_letter(letter, 'ａ'),
        _ => latin_elsewhere(letter),
    }
}

/// The plain letter at `letter`'s place in a run of 26 that starts at
/// `first`: the circled and the full-width small letters.
fn alphabet_letter(letter: char, first: char) -> Option<&'static str> {
    const ALPHABET: &str = "abcdefghijklmnopqrstuvwxyz";
    let place = u32::from(letter).checked_sub(u32::from(first))?;
    let place = usize::try_from(place).ok()?;
    ALPHABET.get(place..=place)
}

/// The Latin-1 Supplement and Latin Extended-A blocks, which is every
/// letter a European name is written with, and the no-break space,
/// which reads as the space it shows as.
fn latin_1_and_extended_a(letter: char) -> Option<&'static str> {
    let base = match letter {
        '\u{a0}' => " ",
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

/// The Latin Extended-B block and the IPA letters the old client's
/// table named, each filed under the letter its Unicode name gives it:
/// an open, turned or hooked letter under that letter, a digraph under
/// its two.
fn latin_extended_b_and_ipa(letter: char) -> Option<&'static str> {
    let base = match letter {
        'ǎ' | 'ǟ' | 'ǡ' | 'ǻ' | 'ȁ' | 'ȃ' | 'ȧ' | 'ɐ' | 'ɑ' => "a",
        'ǣ' | 'ǽ' => "ae",
        'ƀ' | 'ƃ' | 'ɓ' => "b",
        'ƈ' | 'ȼ' => "c",
        'ƌ' | 'ɖ' | 'ɗ' => "d",
        'ǆ' | 'ǳ' => "dz",
        'ǝ' | 'ȅ' | 'ȇ' | 'ȩ' | 'ɇ' | 'ɛ' => "e",
        'ƒ' => "f",
        'ǥ' | 'ǧ' | 'ǵ' | 'ɠ' => "g",
        'ȟ' | 'ɥ' => "h",
        'ƕ' => "hv",
        'ǐ' | 'ȉ' | 'ȋ' | 'ɨ' => "i",
        'ǰ' | 'ɉ' => "j",
        'ƙ' | 'ǩ' => "k",
        'ƚ' | 'ɫ' => "l",
        'ǉ' => "lj",
        'ɯ' | 'ɱ' => "m",
        'ƞ' | 'ǹ' | 'ɲ' => "n",
        'ǌ' => "nj",
        'ơ' | 'ǒ' | 'ǫ' | 'ǭ' | 'ǿ' | 'ȍ' | 'ȏ' | 'ȫ' | 'ȭ' | 'ȯ' | 'ȱ'
        | 'ɔ' | 'ɵ' => "o",
        'ƣ' => "oi",
        'ȣ' => "ou",
        'ƥ' => "p",
        'ɋ' => "q",
        'ȑ' | 'ȓ' | 'ɍ' | 'ɽ' => "r",
        'ș' | 'ȿ' => "s",
        'ƭ' | 'ț' | 'ʈ' => "t",
        'ư' | 'ǔ' | 'ǖ' | 'ǘ' | 'ǚ' | 'ǜ' | 'ȕ' | 'ȗ' | 'ʉ' => "u",
        'ʋ' | 'ʌ' => "v",
        'ƴ' | 'ȳ' | 'ɏ' => "y",
        'ƶ' | 'ȥ' | 'ɀ' => "z",
        _ => return None,
    };
    Some(base)
}

/// The Latin Extended Additional block: the letters with two accents
/// Vietnamese writes, and the dotted and underlined letters of
/// transliteration.
fn latin_extended_additional(letter: char) -> Option<&'static str> {
    let base = match letter {
        'ḁ' | 'ẚ' | 'ạ' | 'ả' | 'ấ' | 'ầ' | 'ẩ' | 'ẫ' | 'ậ' | 'ắ' | 'ằ'
        | 'ẳ' | 'ẵ' | 'ặ' => "a",
        'ḃ' | 'ḅ' | 'ḇ' => "b",
        'ḉ' => "c",
        'ḋ' | 'ḍ' | 'ḏ' | 'ḑ' | 'ḓ' => "d",
        'ḕ' | 'ḗ' | 'ḙ' | 'ḛ' | 'ḝ' | 'ẹ' | 'ẻ' | 'ẽ' | 'ế' | 'ề' | 'ể'
        | 'ễ' | 'ệ' => "e",
        'ḟ' => "f",
        'ḡ' => "g",
        'ḣ' | 'ḥ' | 'ḧ' | 'ḩ' | 'ḫ' | 'ẖ' => "h",
        'ḭ' | 'ḯ' | 'ỉ' | 'ị' => "i",
        'ḱ' | 'ḳ' | 'ḵ' => "k",
        'ḷ' | 'ḹ' | 'ḻ' | 'ḽ' => "l",
        'ḿ' | 'ṁ' | 'ṃ' => "m",
        'ṅ' | 'ṇ' | 'ṉ' | 'ṋ' => "n",
        'ṍ' | 'ṏ' | 'ṑ' | 'ṓ' | 'ọ' | 'ỏ' | 'ố' | 'ồ' | 'ổ' | 'ỗ' | 'ộ'
        | 'ớ' | 'ờ' | 'ở' | 'ỡ' | 'ợ' => "o",
        'ṕ' | 'ṗ' => "p",
        'ṙ' | 'ṛ' | 'ṝ' | 'ṟ' => "r",
        'ṡ' | 'ṣ' | 'ṥ' | 'ṧ' | 'ṩ' | 'ẛ' => "s",
        'ṫ' | 'ṭ' | 'ṯ' | 'ṱ' | 'ẗ' => "t",
        'ṳ' | 'ṵ' | 'ṷ' | 'ṹ' | 'ṻ' | 'ụ' | 'ủ' | 'ứ' | 'ừ' | 'ử' | 'ữ'
        | 'ự' => "u",
        'ṽ' | 'ṿ' => "v",
        'ẁ' | 'ẃ' | 'ẅ' | 'ẇ' | 'ẉ' | 'ẘ' => "w",
        'ẋ' | 'ẍ' => "x",
        'ẏ' | 'ẙ' | 'ỳ' | 'ỵ' | 'ỷ' | 'ỹ' | 'ỿ' => "y",
        'ẑ' | 'ẓ' | 'ẕ' => "z",
        _ => return None,
    };
    Some(base)
}

/// The Latin letters the old client's table named outside the blocks
/// above: two of the Phonetic Extensions, the reversed `c` of the Number
/// Forms, Latin Extended-C and -D, and the `f` ligatures.
fn latin_elsewhere(letter: char) -> Option<&'static str> {
    let base = match letter {
        'ⱥ' => "a",
        'ꜳ' => "aa",
        'ꜵ' => "ao",
        'ꜷ' => "au",
        'ꜹ' | 'ꜻ' => "av",
        'ꜽ' => "ay",
        'ↄ' | 'ꜿ' => "c",
        'ꝺ' => "d",
        'ꝼ' => "f",
        'ﬀ' => "ff",
        'ﬃ' => "ffi",
        'ﬄ' => "ffl",
        'ﬁ' => "fi",
        'ﬂ' => "fl",
        'ᵹ' | 'ꝿ' | 'ꞡ' => "g",
        'ⱨ' | 'ⱶ' => "h",
        'ⱪ' | 'ꝁ' | 'ꝃ' | 'ꝅ' | 'ꞣ' => "k",
        'ⱡ' | 'ꝇ' | 'ꝉ' | 'ꞁ' => "l",
        'ꞑ' | 'ꞥ' => "n",
        'ꝋ' | 'ꝍ' => "o",
        'ꝏ' => "oo",
        'ᵽ' | 'ꝑ' | 'ꝓ' | 'ꝕ' => "p",
        'ꝗ' | 'ꝙ' => "q",
        'ꝛ' | 'ꞃ' | 'ꞧ' => "r",
        'ꞅ' | 'ꞩ' => "s",
        'ⱦ' | 'ꞇ' => "t",
        'ꜩ' => "tz",
        'ꝟ' => "v",
        'ꝡ' => "vy",
        'ⱳ' => "w",
        'ⱬ' | 'ꝣ' => "z",
        _ => return None,
    };
    Some(base)
}
