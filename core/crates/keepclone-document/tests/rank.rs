//! ADR-0015's rank strings, ported: the examples, refusals and
//! properties of `frontend/test/core/rank_between_test.dart`, so the core
//! and the Dart client order alike.

#![allow(clippy::unwrap_used, clippy::expect_used)]

use keepclone_document::{RankError, rank_between};

/// A list kept in order by rank strings, every rank in it minted by
/// `rank_between`, so the corpus stays inside its precondition that no
/// bound ends in 'a'.
#[derive(Default)]
struct RankedList {
    ranks: Vec<String>,
}

impl RankedList {
    /// Inserts at `index` the way dropping an item onto that row would.
    fn insert_at(&mut self, index: usize) -> String {
        let previous = index.checked_sub(1).map(|i| self.ranks[i].as_str());
        let next = self.ranks.get(index).map(String::as_str);
        let rank = rank_between(previous, next).unwrap();
        self.ranks.insert(index, rank.clone());
        rank
    }
}

/// The Dart test's `Random(seed)` is not reproducible here, so a small
/// deterministic generator stands in for it; what matters is that a
/// failure replays.
struct Seeded(u64);

impl Seeded {
    fn below(&mut self, bound: usize) -> usize {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        (self.0 % bound as u64) as usize
    }
}

const SEED: u64 = 20_260_811;
const ROUNDS: usize = 200;

fn assert_strictly_ascending(ranks: &[String], because: &str) {
    for pair in ranks.windows(2) {
        assert!(pair[0] < pair[1], "{because}: {} < {}", pair[0], pair[1]);
    }
}

#[test]
fn a_new_rank_sorts_strictly_between_the_two_it_was_given() {
    let mut random = Seeded(SEED);
    let mut list = RankedList::default();

    for _ in 0..ROUNDS {
        let index = random.below(list.ranks.len() + 1);
        let previous = index.checked_sub(1).map(|i| list.ranks[i].clone());
        let next = list.ranks.get(index).cloned();

        let rank = list.insert_at(index);

        if let Some(previous) = previous {
            assert!(previous < rank, "inserted after {previous}: {rank}");
        }
        if let Some(next) = next {
            assert!(rank < next, "inserted before {next}: {rank}");
        }
        assert!(!rank.ends_with('a'), "a rank may not end in a: {rank}");
    }

    assert_strictly_ascending(&list.ranks, "after 200 insertions");
}

#[test]
fn inserting_at_one_position_over_and_over_keeps_the_ranks_apart() {
    let mut list = RankedList::default();
    list.insert_at(0);
    list.insert_at(1);

    for _ in 0..ROUNDS {
        list.insert_at(1);
    }

    assert_strictly_ascending(&list.ranks, "all inserted at position 1");
    let mut distinct = list.ranks.clone();
    distinct.dedup();
    assert_eq!(distinct.len(), list.ranks.len());
}

#[test]
fn a_missing_previous_rank_means_the_front_of_the_list() {
    let mut list = RankedList::default();
    list.insert_at(0);

    for _ in 0..ROUNDS {
        list.insert_at(0);
    }

    assert_strictly_ascending(&list.ranks, "all inserted at the front");
}

#[test]
fn a_missing_next_rank_means_the_end_of_the_list() {
    let mut list = RankedList::default();
    list.insert_at(0);

    for _ in 0..ROUNDS {
        let end = list.ranks.len();
        list.insert_at(end);
    }

    assert_strictly_ascending(&list.ranks, "all appended");
}

#[test]
fn the_first_rank_of_an_empty_list_sits_mid_alphabet() {
    assert_eq!(rank_between(None, None).unwrap(), "n");
}

#[test]
fn the_documented_examples_hold() {
    assert_eq!(rank_between(None, Some("n")).unwrap(), "g");
    assert_eq!(rank_between(Some("n"), None).unwrap(), "u");
    assert_eq!(rank_between(Some("m"), Some("n")).unwrap(), "mn");
    assert_eq!(rank_between(Some("n"), Some("nb")).unwrap(), "nan");
    assert_eq!(rank_between(Some("n"), Some("naz")).unwrap(), "nam");
}

#[test]
fn an_upper_bound_ending_in_a_is_refused_not_answered() {
    assert!(matches!(
        rank_between(Some("a"), Some("aa")),
        Err(RankError::EndsInLowest { .. })
    ));
}

#[test]
fn a_lower_bound_ending_in_a_is_refused_as_well() {
    assert!(matches!(
        rank_between(Some("na"), Some("nb")),
        Err(RankError::EndsInLowest { .. })
    ));
}

#[test]
fn a_rank_written_outside_the_alphabet_is_refused() {
    for (previous, next) in [
        (Some("n"), Some("nZ")),
        (Some("N"), None),
        (None, Some("n1")),
    ] {
        let refused = rank_between(previous, next);
        assert!(
            matches!(refused, Err(RankError::OutsideAlphabet { .. })),
            "{previous:?} {next:?}: {refused:?}"
        );
    }
}

#[test]
fn an_empty_rank_means_the_same_as_no_rank_at_all() {
    assert_eq!(
        rank_between(Some(""), Some("n")),
        rank_between(None, Some("n"))
    );
}

#[test]
fn the_refusal_names_the_parameter_and_the_rank() {
    let refused = rank_between(Some("n"), Some("na"));

    assert_eq!(
        refused,
        Err(RankError::EndsInLowest {
            parameter: "next",
            rank: "na".into()
        })
    );
}

#[test]
fn bounds_equal_or_out_of_order_are_refused_naming_both() {
    for (previous, next) in [("n", "n"), ("u", "g")] {
        let refused = rank_between(Some(previous), Some(next));

        assert_eq!(
            refused,
            Err(RankError::NotAscending {
                previous: previous.into(),
                next: next.into()
            })
        );
    }
}

#[test]
fn an_empty_bound_is_no_bound_and_never_out_of_order() {
    assert_eq!(rank_between(Some("n"), Some("")).unwrap(), "u");
}
