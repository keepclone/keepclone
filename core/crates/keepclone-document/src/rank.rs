//! Rank strings (ADR-0015): an order kept by strings that sort between
//! their neighbours, so an insertion writes one value and renumbers
//! nothing.
//!
//! A port of `frontend/lib/core/util/rank_between.dart`, line for line,
//! so the notes list and a checklist order the same way on every client.
//! The alphabet is `a` to `z`.
//!
//! **No bound may end in `a`.** Nothing sorts strictly between a string
//! and that string plus an `a`: a value there would have to extend the
//! string and then continue below `a`. Such a bound is refused rather
//! than answered, since the answer would sort outside its bounds and
//! reorder the list on every device. No rank this module returns ends in
//! `a`, so the invariant holds for everything it minted.

const START: u32 = 'a' as u32;
const BEFORE: u32 = START - 1;
const END: u32 = 'z' as u32;
const BEHIND: u32 = END + 1;

/// A bound [`rank_between`] cannot use: a rank nothing here minted.
#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum RankError {
    #[error("{parameter} {rank:?}: a rank is written in 'a' to 'z' alone")]
    OutsideAlphabet {
        parameter: &'static str,
        rank: String,
    },
    #[error(
        "{parameter} {rank:?}: a rank may not end in 'a': nothing sorts \
         between a string and that same string plus an 'a'"
    )]
    EndsInLowest {
        parameter: &'static str,
        rank: String,
    },
    #[error(
        "previous {previous:?} does not sort before next {next:?}: \
         nothing sorts between them"
    )]
    NotAscending { previous: String, next: String },
}

/// A rank sorting strictly between `previous` and `next`.
///
/// `None` or `""` is no bound on that side: `(None, None)` is `"n"`, the
/// middle of the alphabet. `previous` must sort strictly before `next`:
/// equal bounds have nothing between them, and bounds out of order have
/// only answers outside them, which would reorder the list on every
/// device. Where two items tie, the caller re-ranks the tie.
///
/// ```
/// use keepclone_document::rank::rank_between;
/// assert_eq!(rank_between(None, None).unwrap(), "n");
/// assert_eq!(rank_between(None, Some("n")).unwrap(), "g");
/// assert_eq!(rank_between(Some("n"), None).unwrap(), "u");
/// assert_eq!(rank_between(Some("m"), Some("n")).unwrap(), "mn");
/// assert_eq!(rank_between(Some("n"), Some("nb")).unwrap(), "nan");
/// assert_eq!(rank_between(Some("n"), Some("naz")).unwrap(), "nam");
/// ```
///
/// # Errors
///
/// [`RankError`] names the parameter and the rank when a bound is
/// written outside `a`-`z` or ends in `a`, and both bounds when
/// `previous` does not sort strictly before `next`.
pub fn rank_between(
    previous: Option<&str>,
    next: Option<&str>,
) -> Result<String, RankError> {
    require_insertable(previous, "previous")?;
    require_insertable(next, "next")?;
    require_ascending(previous, next)?;
    let prev: Vec<u32> =
        previous.unwrap_or("").chars().map(u32::from).collect();
    let next: Vec<u32> = next.unwrap_or("").chars().map(u32::from).collect();
    let at = |of: &[u32], pos: usize, past: u32| {
        of.get(pos).copied().unwrap_or(past)
    };

    let (mut pos, mut p, mut n) = (0, 0, 0);
    while p == n {
        // the leftmost character where the two differ
        p = at(&prev, pos, BEFORE);
        n = at(&next, pos, BEHIND);
        pos += 1;
    }
    let mut rank: Vec<u32> = prev.iter().copied().take(pos - 1).collect();
    if p == BEFORE {
        // previous is a prefix of next
        while n == START {
            n = at(&next, pos, BEHIND);
            pos += 1;
            rank.push(START);
        }
        if n == START + 1 {
            rank.push(START);
            n = BEHIND;
        }
    } else if p + 1 == n {
        // consecutive characters: keep previous's and go one deeper
        rank.push(p);
        n = BEHIND;
        loop {
            p = at(&prev, pos, BEFORE);
            pos += 1;
            if p != END {
                break;
            }
            rank.push(END);
        }
    }
    rank.push((p + n).div_ceil(2));
    Ok(rank.into_iter().filter_map(char::from_u32).collect())
}

/// A rank sorting before every one of `ranks`: [`rank_between`] with no
/// lower bound and the lowest of them as the upper one, and `"n"` for
/// none.
///
/// ```
/// use keepclone_document::rank::rank_before_all;
/// assert_eq!(rank_before_all(["u", "n"]).unwrap(), "g");
/// assert_eq!(rank_before_all([]).unwrap(), "n");
/// ```
///
/// # Errors
///
/// [`RankError`] when the lowest is a rank nothing sorts before: one
/// written outside `a`-`z` or ending in `a`.
pub fn rank_before_all<'a>(
    ranks: impl IntoIterator<Item = &'a str>,
) -> Result<String, RankError> {
    rank_between(None, ranks.into_iter().min())
}

/// Whether `rank` may be handed to [`rank_between`] as a bound: empty,
/// or written in `a`-`z` and not ending in `a`.
pub fn is_insertable(rank: &str) -> bool {
    require_insertable(Some(rank), "rank").is_ok()
}

/// Refuses two bounds that are not strictly ascending. An empty bound
/// is no bound, so it is never out of order.
fn require_ascending(
    previous: Option<&str>,
    next: Option<&str>,
) -> Result<(), RankError> {
    match (bound(previous), bound(next)) {
        (Some(previous), Some(next)) if previous >= next => {
            Err(RankError::NotAscending {
                previous: previous.to_owned(),
                next: next.to_owned(),
            })
        }
        _ => Ok(()),
    }
}

/// The rank a bound holds, `None` for none and for `""`.
fn bound(rank: Option<&str>) -> Option<&str> {
    rank.filter(|rank| !rank.is_empty())
}

fn require_insertable(
    rank: Option<&str>,
    parameter: &'static str,
) -> Result<(), RankError> {
    let Some(rank) = rank.filter(|rank| !rank.is_empty()) else {
        return Ok(());
    };
    if !rank.chars().all(|c| c.is_ascii_lowercase()) {
        let rank = rank.to_owned();
        return Err(RankError::OutsideAlphabet { parameter, rank });
    }
    if rank.ends_with('a') {
        let rank = rank.to_owned();
        return Err(RankError::EndsInLowest { parameter, rank });
    }
    Ok(())
}
