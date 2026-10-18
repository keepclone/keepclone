//! Minting ranks where lines are placed among their siblings (D16).
//!
//! A new line, or a moved one, takes a rank between its two neighbours
//! among its siblings: the flat lines, or the lines nested under one
//! line. Two devices minting between the same two neighbours at once
//! write equal ranks, and nothing sorts between equal ranks; so where
//! the neighbours tie, the tied lines are re-ranked, in their order,
//! together with the placed ones, between the last rank below the tie and
//! the first rank above it. A line the order reads no rank for is
//! re-ranked the same way, since it has no rank to place against.

use crate::document::{Document, DocumentError, LineWrite};
use crate::model::{Key, LineAttribute};
use crate::rank::rank_between;

use super::{Body, place_line, refused};

/// The ranks a placement writes.
pub(super) struct Placement {
    /// The parent every placed and re-ranked line is written with.
    pub parent: Option<Key>,
    /// For the placed lines, in the order they stand.
    pub placed: Vec<String>,
    /// For lines already there (text indices) that the tie re-ranks.
    pub reranked: Vec<(usize, String)>,
}

impl Placement {
    /// Writes the re-ranked lines' parents and ranks.
    pub fn write_reranked<D: Document>(
        &self,
        document: &mut D,
    ) -> Result<(), DocumentError> {
        self.write_reranked_shifted(document, |line| line)
    }

    /// The same, for a body whose lines moved since the placement read
    /// it: `shift` maps a line read then to its index now.
    pub fn write_reranked_shifted<D: Document>(
        &self,
        document: &mut D,
        shift: impl Fn(usize) -> usize,
    ) -> Result<(), DocumentError> {
        for (line, rank) in &self.reranked {
            place_line(document, shift(*line), self.parent, rank)?;
        }
        Ok(())
    }

    /// Writes the placed lines, `lines[i]` taking the i-th rank.
    pub fn write_placed<D: Document>(
        &self,
        document: &mut D,
        lines: &[usize],
    ) -> Result<(), DocumentError> {
        for (line, rank) in lines.iter().zip(&self.placed) {
            place_line(document, *line, self.parent, rank)?;
        }
        Ok(())
    }

    /// What [`Placement::write_placed`] and then
    /// [`Placement::write_reranked_shifted`] write, as a batch for
    /// [`Document::write_line_attributes`].
    pub fn writes(
        &self,
        lines: &[usize],
        shift: impl Fn(usize) -> usize,
    ) -> Vec<LineWrite> {
        let placed = lines.iter().copied().zip(&self.placed);
        let reranked = self
            .reranked
            .iter()
            .map(|(line, rank)| (shift(*line), rank));
        placed
            .chain(reranked)
            .map(|(line, rank)| self.placement(line, rank))
            .collect()
    }

    fn placement(&self, line: usize, rank: &str) -> LineWrite {
        let parent = self.parent;
        let rank = Some(rank.to_owned());
        LineWrite::Set(line, LineAttribute::Placement { parent, rank })
    }
}

/// Ranks for `count` lines placed at `gap` of `siblings`, a run of text
/// indices in the order (gap 0 before its first, `siblings.len()` after
/// its last), all written with `parent`.
pub(super) fn place(
    body: &Body,
    siblings: &[usize],
    gap: usize,
    count: usize,
    parent: Option<Key>,
) -> Result<Placement, DocumentError> {
    let ranks: Vec<Option<&str>> =
        siblings.iter().map(|line| body.rank(*line)).collect();
    let (start, end) = span_to_rerank(&ranks, gap);
    let lower = start.checked_sub(1).and_then(|below| ranks[below]);
    let upper = ranks.get(end).copied().flatten();
    let slots = (end - start) + count;
    let mut minted = spread(lower, upper, slots)?.into_iter();
    let mut reranked = Vec::new();
    for index in &siblings[start..gap] {
        reranked.extend(minted.next().map(|rank| (*index, rank)));
    }
    let placed: Vec<String> = minted.by_ref().take(count).collect();
    for index in &siblings[gap..end] {
        reranked.extend(minted.next().map(|rank| (*index, rank)));
    }
    Ok(Placement {
        parent,
        placed,
        reranked,
    })
}
/// The positions `start..end` around `gap` whose ranks cannot bound it:
/// lines without a rank next to the gap, and, where the ranks either
/// side of the gap are equal, every line holding that rank.
fn span_to_rerank(ranks: &[Option<&str>], gap: usize) -> (usize, usize) {
    let below = (0..gap).rev().find(|i| ranks[*i].is_some());
    let above = (gap..ranks.len()).find(|i| ranks[*i].is_some());
    let mut start = below.map_or(0, |i| i + 1);
    let mut end = above.unwrap_or(ranks.len());
    if let (Some(below), Some(above)) = (below, above)
        && ranks[below] >= ranks[above]
    {
        let tie = ranks[below];
        start = below;
        while start > 0
            && (ranks[start - 1].is_none() || ranks[start - 1] == tie)
        {
            start -= 1;
        }
        end = above + 1;
        while end < ranks.len() && (ranks[end].is_none() || ranks[end] == tie) {
            end += 1;
        }
    }
    (start, end)
}

/// `count` ranks in ascending order strictly between `lower` and `upper`,
/// spread by halving so that none grows longer than it has to.
pub(super) fn spread(
    lower: Option<&str>,
    upper: Option<&str>,
    count: usize,
) -> Result<Vec<String>, DocumentError> {
    if count == 0 {
        return Ok(Vec::new());
    }
    let middle = rank_between(lower, upper).map_err(refused)?;
    let half = count / 2;
    let mut ranks = spread(lower, Some(&middle), half)?;
    let above = spread(Some(&middle), upper, count - half - 1)?;
    ranks.push(middle);
    ranks.extend(above);
    Ok(ranks)
}
