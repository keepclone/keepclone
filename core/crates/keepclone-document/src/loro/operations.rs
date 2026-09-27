//! A delta's operations spelled out, so two deltas can be compared by
//! what they carry rather than by their bytes.
//!
//! Equal writes in an equal sequence do not export equal bytes: a line
//! attribute's value is a map (`body.rs`), and Loro encodes a map's
//! entries in the order its hash map yields them, which can depend on
//! the order they were inserted in, and that comes from a std `HashMap`
//! whose seed differs from one map to the next. The entries, the
//! operations and their order are the same; only the encoding moves. So
//! every map here is spelled with its entries sorted.

use loro::{JsonChange, JsonMapOp, JsonOp, JsonOpContent, JsonTextOp};
use loro::{JsonSchema, LoroValue};

/// A first line naming the peers, then one line per operation, in the
/// order they were made: the change's id, Lamport, timestamp and
/// dependencies, then the operation's container, counter and content.
/// An id reads `<counter>@<index>`, the index a position in the peers
/// line: the schema spells peers once, so two deltas made on different
/// peers differ in that line.
pub fn spelled(schema: &JsonSchema) -> Vec<String> {
    let peers = format!("peers {:?}", schema.peers);
    let operations = schema.changes.iter().flat_map(change_lines);
    std::iter::once(peers).chain(operations).collect()
}

fn change_lines(change: &JsonChange) -> Vec<String> {
    let header = format!(
        "{:?} lamport {} at {} after {:?}",
        change.id, change.lamport, change.timestamp, change.deps
    );
    change
        .ops
        .iter()
        .map(|op| format!("{header}: {}", operation(op)))
        .collect()
}

fn operation(op: &JsonOp) -> String {
    let content = match &op.content {
        JsonOpContent::Text(JsonTextOp::Mark {
            start,
            end,
            style_key,
            style_value,
            info,
        }) => format!(
            "mark {start}..{end} {style_key} {} info {info}",
            value(style_value)
        ),
        JsonOpContent::Map(JsonMapOp::Insert {
            key,
            value: inserted,
        }) => {
            format!("insert {key} {}", value(inserted))
        }
        other => format!("{other:?}"),
    };
    format!("{} #{} {content}", op.container, op.counter)
}

/// `value` with every map's entries in key order.
fn value(value: &LoroValue) -> String {
    match value {
        LoroValue::Map(map) => {
            let mut entries: Vec<String> = map
                .iter()
                .map(|(key, entry)| format!("{key:?}: {}", self::value(entry)))
                .collect();
            entries.sort();
            format!("{{{}}}", entries.join(", "))
        }
        LoroValue::List(list) => {
            let items: Vec<String> = list.iter().map(self::value).collect();
            format!("[{}]", items.join(", "))
        }
        other => format!("{other:?}"),
    }
}
