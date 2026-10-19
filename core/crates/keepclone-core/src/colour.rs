//! A note's colour and the app's theme colours: what each shell paints,
//! computed once, here, so that every platform paints the same
//! (ADR-0033, P001).
//!
//! A note stores its colour as text, verbatim. [`note_colour`] reads that
//! text into what a note paints in both brightnesses: a swatch's own
//! values from Keep's table, the readable shade of any other `#RRGGBB`,
//! or nothing for text that is not one. [`theme`] answers the fixed
//! colours a shell builds its theme from, and the palette the colour
//! sheet offers.
//!
//! **The arithmetic is Flutter 3.41's, to the bit**: its `HSLColor`,
//! `Color.alphaBlend` and `computeLuminance`, which the Android shell
//! painted with. `vectors/note_colours.json` holds what that painted,
//! and this module is held equal to it. So every fill is an 8-bit colour
//! (`HSLColor.toColor` rounds), the control is measured unrounded (as
//! `alphaBlend` returns it) and handed over rounded, and a hue is
//! computed as `HSLColor.fromColor` computes it, Euclidean modulo
//! included.

use crate::application::{
    Fill, NoteColour, SchemeColours, Swatch, ThemeColours,
};

/// The app's colours and the palette, for a shell to build its theme
/// from. Pure: no account, no session, no storage, and it cannot fail.
pub fn theme() -> ThemeColours {
    ThemeColours {
        light: LIGHT,
        dark: DARK,
        palette: PALETTE.iter().map(swatch_of).collect(),
    }
}

/// What a note storing `stored` paints; `None` is Default.
///
/// Three steps, and the order is the rule:
///
/// 1. A value Keep's table holds takes its light and its dark from the
///    table. Matched without regard to case, so a writer that emitted
///    lower case still gets Keep's dark rather than a derived one.
/// 2. Any other `#RRGGBB` is a shade of itself: its own hue and
///    saturation, moved in lightness only as far as the controls on it
///    need to read. That is what lets an importer write a colour from a
///    palette this app has never heard of.
/// 3. Anything else is unreadable and paints as Default. **It is not an
///    error and holds nothing back**: colour is decoration, and holding
///    the note would cost the person their text over it.
pub fn note_colour(stored: Option<&str>) -> Option<NoteColour> {
    let Some(rgb) = parse(stored?) else {
        return Some(NoteColour::Unreadable);
    };
    let swatch = (0u32..)
        .zip(PALETTE.iter())
        .find(|(_, keep)| keep.light == rgb);
    Some(match swatch {
        Some((index, keep)) => NoteColour::Swatch {
            index,
            light: fill_of(keep.light, &LIGHT),
            dark: fill_of(keep.dark, &DARK),
        },
        None => NoteColour::Shade {
            light: fill_of(readable_in_light(rgb), &LIGHT),
            dark: fill_of(readable_in_dark(rgb), &DARK),
        },
    })
}

/// One of Keep's eleven: its name, and its light and dark values.
///
/// **Both values live on one record, deliberately.** Eleven lights in
/// one list and eleven darks in another is the drift this table is most
/// likely to die of: reorder one of them and a swatch paints another
/// swatch's dark, which nothing would report. What a note stores is
/// `light`, so what is written and what is painted in light are one
/// number and cannot disagree.
struct KeepColour {
    name: &'static str,
    /// Keep's own light value, and the one a note stores.
    light: u32,
    /// Keep's own dark value. Not derivable from `light`: Keep shifts
    /// hue as well as lightness — Sand goes from a yellow at 54 degrees
    /// to a brown at 35 — which is the whole reason there is a table
    /// rather than a formula.
    dark: u32,
}

/// Keep's eleven, at Keep's own values, in Keep's order: the order is
/// what makes an imported note land on the swatch its person expects to
/// see ticked. Default is not here: it is the absence of a colour.
const PALETTE: [KeepColour; 11] = [
    keep("Coral", 0xFAAFA8, 0x77172E),
    keep("Peach", 0xF39F76, 0x692B17),
    keep("Sand", 0xFFF8B8, 0x7C4A03),
    keep("Mint", 0xE2F6D3, 0x264D3B),
    keep("Sage", 0xB4DDD3, 0x0C625D),
    keep("Fog", 0xD4E4ED, 0x256377),
    keep("Storm", 0xAECCDC, 0x284255),
    keep("Dusk", 0xD3BFDB, 0x472E5B),
    keep("Blossom", 0xF6E2DD, 0x6C394F),
    keep("Clay", 0xE9E3D4, 0x4B443A),
    keep("Chalk", 0xEFEFF1, 0x232427),
];

const fn keep(name: &'static str, light: u32, dark: u32) -> KeepColour {
    KeepColour { name, light, dark }
}

/// The light scheme. Every role is the value Material 3 gives a scheme
/// of an amber seed, written out here rather than derived, so no shell
/// ports Material's colour algorithm and every shell paints the same.
///
/// One role is chosen rather than taken: `outline_variant`, the hairline
/// an uncoloured note is outlined with in place of a shadow. In light it
/// is the line, as in Keep, that sets the card off; `#D0C5B4` is the
/// amber scheme's own.
const LIGHT: SchemeColours = SchemeColours {
    primary: 0x775A0B,
    on_primary: 0xFFFFFF,
    primary_container: 0xFFDF9E,
    on_primary_container: 0x5B4300,
    primary_fixed: 0xFFDF9E,
    primary_fixed_dim: 0xE9C16C,
    on_primary_fixed: 0x261A00,
    on_primary_fixed_variant: 0x5B4300,
    secondary: 0x6B5D3F,
    on_secondary: 0xFFFFFF,
    secondary_container: 0xF5E0BB,
    on_secondary_container: 0x52452A,
    secondary_fixed: 0xF5E0BB,
    secondary_fixed_dim: 0xD8C4A0,
    on_secondary_fixed: 0x241A04,
    on_secondary_fixed_variant: 0x52452A,
    tertiary: 0x4A6547,
    on_tertiary: 0xFFFFFF,
    tertiary_container: 0xCCEBC4,
    on_tertiary_container: 0x334D31,
    tertiary_fixed: 0xCCEBC4,
    tertiary_fixed_dim: 0xB0CFAA,
    on_tertiary_fixed: 0x072109,
    on_tertiary_fixed_variant: 0x334D31,
    error: 0xBA1A1A,
    on_error: 0xFFFFFF,
    error_container: 0xFFDAD6,
    on_error_container: 0x93000A,
    surface: 0xFFF8F2,
    on_surface: 0x1F1B13,
    surface_dim: 0xE2D9CC,
    surface_bright: 0xFFF8F2,
    surface_container_lowest: 0xFFFFFF,
    surface_container_low: 0xFCF2E5,
    surface_container: 0xF6ECDF,
    surface_container_high: 0xF1E7D9,
    surface_container_highest: 0xEBE1D4,
    on_surface_variant: 0x4D4639,
    outline: 0x7F7667,
    outline_variant: 0xD0C5B4,
    shadow: 0x000000,
    scrim: 0x000000,
    inverse_surface: 0x353027,
    on_inverse_surface: 0xF9EFE2,
    inverse_primary: 0xE9C16C,
    surface_tint: 0x775A0B,
};

/// The dark scheme, from the same amber scheme as [`LIGHT`]. Two roles
/// are chosen rather than taken:
///
/// - `surface`, the ground every screen, dialog and sheet is painted on:
///   `#17130B`, the amber scheme's own dark, which the old client
///   shipped. Keep's `#202124` was the alternative, and on it the
///   Default and Chalk notes melt into the ground.
/// - `outline_variant`, the hairline of an uncoloured note: in dark
///   `surface_container_low` is a step from the ground too small to see,
///   so the line is what sets the card off. `#4D4639` is the amber
///   scheme's own.
const DARK: SchemeColours = SchemeColours {
    primary: 0xE9C16C,
    on_primary: 0x3F2E00,
    primary_container: 0x5B4300,
    on_primary_container: 0xFFDF9E,
    primary_fixed: 0xFFDF9E,
    primary_fixed_dim: 0xE9C16C,
    on_primary_fixed: 0x261A00,
    on_primary_fixed_variant: 0x5B4300,
    secondary: 0xD8C4A0,
    on_secondary: 0x3A2F15,
    secondary_container: 0x52452A,
    on_secondary_container: 0xF5E0BB,
    secondary_fixed: 0xF5E0BB,
    secondary_fixed_dim: 0xD8C4A0,
    on_secondary_fixed: 0x241A04,
    on_secondary_fixed_variant: 0x52452A,
    tertiary: 0xB0CFAA,
    on_tertiary: 0x1D361C,
    tertiary_container: 0x334D31,
    on_tertiary_container: 0xCCEBC4,
    tertiary_fixed: 0xCCEBC4,
    tertiary_fixed_dim: 0xB0CFAA,
    on_tertiary_fixed: 0x072109,
    on_tertiary_fixed_variant: 0x334D31,
    error: 0xFFB4AB,
    on_error: 0x690005,
    error_container: 0x93000A,
    on_error_container: 0xFFDAD6,
    surface: 0x17130B,
    on_surface: 0xEBE1D4,
    surface_dim: 0x17130B,
    surface_bright: 0x3E382F,
    surface_container_lowest: 0x110E07,
    surface_container_low: 0x1F1B13,
    surface_container: 0x231F17,
    surface_container_high: 0x2E2921,
    surface_container_highest: 0x39342B,
    on_surface_variant: 0xD0C5B4,
    outline: 0x998F80,
    outline_variant: 0x4D4639,
    shadow: 0x000000,
    scrim: 0x000000,
    inverse_surface: 0xEBE1D4,
    on_inverse_surface: 0x353027,
    inverse_primary: 0x775A0B,
    surface_tint: 0xE9C16C,
};

/// How far a control's fill steps from the note's toward the ink, the
/// way `surface_container_highest` is a step over `surface`. One
/// expression for both brightnesses: the ink is dark in light and light
/// in dark, so the step darkens in light and lifts in dark, which is
/// the direction Material states elevation in each.
///
/// **The step is a ceiling, not a taste.** The icon on a control is the
/// ink over it, and 0.07 is the largest step that keeps every one of the
/// eleven clear of 4.5:1 in dark — Fog is the binding one, at 4.54:1,
/// and 0.08 drops it to 4.46. There is room over a coloured note for
/// exactly one rung: at 0.035 the step vanishes, at 0.08 the icon does.
const CONTROL_STEP: f64 = 0.07;

/// Where a colour from outside the table starts in dark. Every hue but
/// the yellows, about 55 to 75 degrees, reads here; Keep's own eleven
/// darks sit between 0.15 and 0.32, so this is inside their band.
const DARK_START: f64 = 0.20;

/// WCAG's bar for body text, which the app holds every note to.
const READABLE_CONTRAST: f64 = 4.5;

/// How close the search comes to where a colour starts to read: a tenth
/// of the 0.01 the tests hold it to, and far below a step anyone sees.
const LIGHTNESS_PRECISION: f64 = 0.001;

fn swatch_of(keep: &KeepColour) -> Swatch {
    Swatch {
        name: keep.name.to_owned(),
        value: hex_of(keep.light),
        light: fill_of(keep.light, &LIGHT),
        dark: fill_of(keep.dark, &DARK),
    }
}

/// `surface` and the control over it, under `scheme`'s ink.
fn fill_of(surface: u32, scheme: &SchemeColours) -> Fill {
    let ink = Rgb::of(scheme.on_surface);
    Fill {
        surface,
        control: Rgb::of(surface).control(ink).packed(),
    }
}

/// `rgb` as the `#RRGGBB` a note stores, in upper case.
fn hex_of(rgb: u32) -> String {
    format!("#{rgb:06X}")
}

/// The colour `text` denotes, or `None` when it is not `#RRGGBB`.
fn parse(text: &str) -> Option<u32> {
    let digits = text.strip_prefix('#')?;
    if digits.len() != 6 || !digits.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    u32::from_str_radix(digits, 16).ok()
}

/// What a colour from outside the table paints in light: the colour as
/// sent when it already reads — the colour it was sent as, not one
/// rebuilt from its hue, saturation and lightness — and otherwise the
/// lightness nearest it at which it does, moving up, away from the ink.
///
/// **The control, not the text, is the bound.** A control's fill is the
/// note's stepped toward the ink, so it always sits closer to the ink
/// than the note does: when the control reads, the text on the note
/// reads too, and a lightness sized for the text alone leaves the
/// buttons short of 4.5:1. At 1 every colour reads, so there is always
/// an answer. It does not reproduce Keep's colours; the table does.
fn readable_in_light(colour: u32) -> u32 {
    let ink = Rgb::of(LIGHT.on_surface);
    if reads(colour, ink) {
        return colour;
    }
    let hsl = Hsl::of(Rgb::of(colour));
    let lightness = where_it_reads(hsl, ink, hsl.lightness, 1.0);
    hsl.with_lightness(lightness).packed()
}

/// What a colour from outside the table paints in dark: its hue and
/// saturation at [`DARK_START`] when that reads, so a source that is
/// already dark lands in the same band as a pastel one, and otherwise
/// the lightness nearest it at which it does, moving down to 0, where
/// every colour reads.
fn readable_in_dark(colour: u32) -> u32 {
    let ink = Rgb::of(DARK.on_surface);
    let hsl = Hsl::of(Rgb::of(colour));
    let start = hsl.with_lightness(DARK_START).packed();
    if reads(start, ink) {
        return start;
    }
    let lightness = where_it_reads(hsl, ink, DARK_START, 0.0);
    hsl.with_lightness(lightness).packed()
}

/// The lightness of `hsl` nearest `misses_at` at which it reads, given
/// that it misses at `misses_at` and reads at `reads_at`.
///
/// Readability only grows from `misses_at` toward `reads_at`: at a fixed
/// hue and saturation every channel moves one way with lightness, and
/// rounding to eight bits keeps that order. So halving the interval
/// finds the one place it starts. Each step checks the colour as it will
/// be painted, after rounding, so the answer reads by construction.
fn where_it_reads(hsl: Hsl, ink: Rgb, misses_at: f64, reads_at: f64) -> f64 {
    let (mut missing, mut reading) = (misses_at, reads_at);
    while (reading - missing).abs() > LIGHTNESS_PRECISION {
        let middle = (missing + reading) / 2.0;
        if reads(hsl.with_lightness(middle).packed(), ink) {
            reading = middle;
        } else {
            missing = middle;
        }
    }
    reading
}

/// Whether `ink` on a control over `fill` clears 4.5:1. The control is
/// measured unrounded, as the shell first measured it.
fn reads(fill: u32, ink: Rgb) -> bool {
    contrast(ink, Rgb::of(fill).control(ink)) >= READABLE_CONTRAST
}

/// WCAG's contrast ratio between two opaque colours.
fn contrast(one: Rgb, other: Rgb) -> f64 {
    let (first, second) = (one.luminance(), other.luminance());
    let (high, low) = if first > second {
        (first, second)
    } else {
        (second, first)
    };
    (high + 0.05) / (low + 0.05)
}

/// An opaque colour, each channel from 0 to 1 and not rounded.
#[derive(Clone, Copy)]
struct Rgb {
    red: f64,
    green: f64,
    blue: f64,
}

impl Rgb {
    fn of(packed: u32) -> Self {
        let channel = |shift: u32| f64::from((packed >> shift) & 0xFF) / 255.0;
        Self {
            red: channel(16),
            green: channel(8),
            blue: channel(0),
        }
    }

    /// This colour as the 8-bit colour a frame holds, each channel
    /// rounded to the nearest level.
    fn packed(self) -> u32 {
        let level = |channel: f64| (channel * 255.0).round().clamp(0.0, 255.0);
        let (red, green, blue) =
            (level(self.red), level(self.green), level(self.blue));
        // Each level is a whole number from 0 to 255 by now.
        (red as u32) << 16 | (green as u32) << 8 | blue as u32
    }

    /// `ink` laid over this colour at [`CONTROL_STEP`], unrounded.
    fn control(self, ink: Rgb) -> Self {
        let rest = 1.0 - CONTROL_STEP;
        let blend = |ink: f64, under: f64| CONTROL_STEP * ink + rest * under;
        Self {
            red: blend(ink.red, self.red),
            green: blend(ink.green, self.green),
            blue: blend(ink.blue, self.blue),
        }
    }

    /// WCAG's relative luminance.
    fn luminance(self) -> f64 {
        let linear = |channel: f64| {
            if channel <= 0.03928 {
                channel / 12.92
            } else {
                ((channel + 0.055) / 1.055).powf(2.4)
            }
        };
        0.2126 * linear(self.red)
            + 0.7152 * linear(self.green)
            + 0.0722 * linear(self.blue)
    }
}

/// A colour as hue (degrees), saturation and lightness (0 to 1).
#[derive(Clone, Copy)]
struct Hsl {
    hue: f64,
    saturation: f64,
    lightness: f64,
}

impl Hsl {
    fn of(rgb: Rgb) -> Self {
        let Rgb { red, green, blue } = rgb;
        let max = red.max(green.max(blue));
        let min = red.min(green.min(blue));
        let delta = max - min;
        let lightness = (max + min) / 2.0;
        let saturation = if min == max {
            0.0
        } else {
            (delta / (1.0 - (2.0 * lightness - 1.0).abs())).clamp(0.0, 1.0)
        };
        Self {
            hue: hue_of(rgb, max, delta),
            saturation,
            lightness,
        }
    }

    fn with_lightness(self, lightness: f64) -> Self {
        Self { lightness, ..self }
    }

    /// This colour as an 8-bit colour, each channel rounded half away
    /// from zero and kept to its low eight bits.
    fn packed(self) -> u32 {
        let chroma =
            (1.0 - (2.0 * self.lightness - 1.0).abs()) * self.saturation;
        let secondary =
            chroma * (1.0 - ((self.hue / 60.0).rem_euclid(2.0) - 1.0).abs());
        let matched = self.lightness - chroma / 2.0;
        let (red, green, blue) = match self.hue {
            hue if hue < 60.0 => (chroma, secondary, 0.0),
            hue if hue < 120.0 => (secondary, chroma, 0.0),
            hue if hue < 180.0 => (0.0, chroma, secondary),
            hue if hue < 240.0 => (0.0, secondary, chroma),
            hue if hue < 300.0 => (secondary, 0.0, chroma),
            _ => (chroma, 0.0, secondary),
        };
        let level = |channel: f64| {
            // Within a level of 0 to 255 by construction; the mask is
            // what an 8-bit channel keeps of anything else.
            (((channel + matched) * 255.0).round() as i64 & 0xFF) as u32
        };
        level(red) << 16 | level(green) << 8 | level(blue)
    }
}

/// The hue of `rgb` in degrees; 0 for a grey.
fn hue_of(rgb: Rgb, max: f64, delta: f64) -> f64 {
    let Rgb { red, green, blue } = rgb;
    let hue = if max == 0.0 {
        0.0
    } else if max == red {
        60.0 * ((green - blue) / delta).rem_euclid(6.0)
    } else if max == green {
        60.0 * (((blue - red) / delta) + 2.0)
    } else {
        60.0 * (((red - green) / delta) + 4.0)
    };
    if hue.is_nan() { 0.0 } else { hue }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use serde_json::Value;

    use super::*;

    const VECTORS: &str = include_str!("../vectors/note_colours.json");

    const THEME_FIXTURE: &str = include_str!("../fixtures/theme.json");

    /// One colour of the vector file: the text a note stores, where it
    /// sits in the grid, and what the shell painted for it.
    struct Painted {
        colour: String,
        place: String,
        light: Fill,
        dark: Fill,
    }

    fn vectors() -> Vec<Painted> {
        let file: Value = serde_json::from_str(VECTORS).unwrap();
        let fill = |value: &Value| Fill {
            surface: parse(value["surface"].as_str().unwrap()).unwrap(),
            control: parse(value["control"].as_str().unwrap()).unwrap(),
        };
        file["colours"]
            .as_array()
            .unwrap()
            .iter()
            .map(|entry| Painted {
                colour: entry["colour"].as_str().unwrap().to_owned(),
                place: entry["where"].as_str().unwrap().to_owned(),
                light: fill(&entry["light"]),
                dark: fill(&entry["dark"]),
            })
            .collect()
    }

    /// The light and dark fills `stored` paints; it must paint some.
    fn fills(stored: &str) -> (Fill, Fill) {
        match note_colour(Some(stored)) {
            Some(NoteColour::Swatch { light, dark, .. })
            | Some(NoteColour::Shade { light, dark }) => (light, dark),
            other => panic!("{stored} paints {other:?}"),
        }
    }

    /// Each brightness by its name, with its scheme.
    const BRIGHTNESSES: [(&str, SchemeColours); 2] =
        [("light", LIGHT), ("dark", DARK)];

    fn on(scheme: &SchemeColours, fill: u32) -> f64 {
        contrast(Rgb::of(scheme.on_surface), Rgb::of(fill))
    }

    /// The imported colours of the vector file: every one but the
    /// eleven, which come first.
    fn imported() -> Vec<Painted> {
        vectors().into_iter().skip(PALETTE.len()).collect()
    }

    fn hue_apart(one: f64, other: f64) -> f64 {
        let apart = (one - other).abs() % 360.0;
        if apart > 180.0 { 360.0 - apart } else { apart }
    }

    #[test]
    fn the_core_paints_what_the_shell_painted_for_every_colour_in_the_vectors()
    {
        let misses: Vec<String> = vectors()
            .iter()
            .filter_map(|painted| {
                let (light, dark) = fills(&painted.colour);
                let same = light == painted.light && dark == painted.dark;
                (!same).then(|| {
                    format!(
                        "{} ({}): light {light:X?}, dark {dark:X?}",
                        painted.colour, painted.place
                    )
                })
            })
            .collect();

        assert!(misses.is_empty(), "{misses:#?}");
    }

    #[test]
    fn an_icon_on_a_control_over_every_swatch_clears_4_5_to_1() {
        for (name, scheme) in BRIGHTNESSES {
            for keep in &PALETTE {
                let surface = if name == "light" {
                    keep.light
                } else {
                    keep.dark
                };
                let control = fill_of(surface, &scheme).control;

                let ratio = on(&scheme, control);

                assert!(
                    ratio >= 4.5,
                    "{} in {name} at {ratio:.2}:1",
                    keep.name
                );
            }
        }
    }

    #[test]
    fn every_swatch_in_any_case_paints_keeps_values_and_names_its_place() {
        for (index, keep) in (0u32..).zip(PALETTE.iter()) {
            let upper = hex_of(keep.light);
            for stored in [upper.clone(), upper.to_lowercase(), mixed(&upper)] {
                let painted = note_colour(Some(&stored));

                let Some(NoteColour::Swatch {
                    index: found,
                    light,
                    dark,
                }) = painted
                else {
                    panic!("{stored} paints {painted:?}");
                };
                assert_eq!(found, index, "{stored}");
                assert_eq!(
                    (light.surface, dark.surface),
                    (keep.light, keep.dark)
                );
            }
        }
    }

    /// `hex` with every other letter in lower case.
    fn mixed(hex: &str) -> String {
        hex.chars()
            .enumerate()
            .map(|(at, c)| {
                if at % 2 == 0 {
                    c.to_ascii_lowercase()
                } else {
                    c
                }
            })
            .collect()
    }

    #[test]
    fn text_on_a_note_of_any_colour_the_eleven_or_imported_clears_4_5_to_1() {
        for (name, scheme) in BRIGHTNESSES {
            let misses: Vec<String> = vectors()
                .iter()
                .filter_map(|painted| {
                    let (light, dark) = fills(&painted.colour);
                    let fill = if name == "light" { light } else { dark };
                    let ratio = on(&scheme, fill.surface);
                    (ratio < 4.5)
                        .then(|| format!("{} {ratio:.2}", painted.place))
                })
                .collect();

            assert!(misses.is_empty(), "in {name}: {misses:#?}");
        }
    }

    #[test]
    fn an_icon_on_a_control_over_any_imported_colour_clears_4_5_unrounded() {
        for (name, scheme) in BRIGHTNESSES {
            let ink = Rgb::of(scheme.on_surface);
            let misses: Vec<String> = imported()
                .iter()
                .filter_map(|painted| {
                    let (light, dark) = fills(&painted.colour);
                    let fill = if name == "light" { light } else { dark };
                    let control = Rgb::of(fill.surface).control(ink);
                    let ratio = contrast(ink, control);
                    (ratio < 4.5)
                        .then(|| format!("{} {ratio:.2}", painted.place))
                })
                .collect();

            assert!(misses.is_empty(), "in {name}: {misses:#?}");
        }
    }

    #[test]
    fn a_moved_colour_keeps_its_hue_and_saturation_and_stops_where_it_reads() {
        for (name, scheme) in BRIGHTNESSES {
            let ink = Rgb::of(scheme.on_surface);
            let toward = if name == "light" { -0.01 } else { 0.01 };
            let misses: Vec<String> = imported()
                .iter()
                .filter_map(|painted| {
                    let sent = parse(&painted.colour).unwrap();
                    let start = if name == "light" {
                        sent
                    } else {
                        Hsl::of(Rgb::of(sent))
                            .with_lightness(DARK_START)
                            .packed()
                    };
                    let (light, dark) = fills(&painted.colour);
                    let fill = if name == "light" { light } else { dark };
                    if fill.surface == start {
                        return None;
                    }
                    let source = Hsl::of(Rgb::of(start));
                    let moved = Hsl::of(Rgb::of(fill.surface));
                    let back = source
                        .with_lightness(moved.lightness + toward)
                        .packed();
                    let hue = hue_apart(source.hue, moved.hue);
                    let saturation =
                        (source.saturation - moved.saturation).abs();
                    let behind = contrast(ink, Rgb::of(back).control(ink));
                    let holds =
                        hue <= 2.0 && saturation <= 0.02 && behind < 4.5;
                    (!holds).then(|| {
                        format!(
                            "{}: hue {hue:.1}, saturation {saturation:.3}, \
                             0.01 back at {behind:.2}",
                            painted.place
                        )
                    })
                })
                .collect();

            assert!(misses.is_empty(), "in {name}: {misses:#?}");
        }
    }

    #[test]
    fn in_light_an_imported_colour_that_already_reads_paints_as_sent() {
        for stored in ["#FFFF00", "#CDE7FF"] {
            let (light, _) = fills(stored);

            assert_eq!(light.surface, parse(stored).unwrap(), "{stored}");
        }
    }

    #[test]
    fn in_light_a_blue_too_dark_to_read_is_lifted_to_a_lighter_blue() {
        let (light, _) = fills("#0000FF");

        let painted = Hsl::of(Rgb::of(light.surface));
        assert!((painted.hue - 240.0).abs() <= 2.0, "{}", painted.hue);
        assert!(painted.lightness > 0.5, "{}", painted.lightness);
    }

    #[test]
    fn in_dark_an_imported_hue_that_reads_at_0_20_paints_at_0_20() {
        let blue = Hsl::of(Rgb::of(0x0000FF));

        let (_, dark) = fills("#0000FF");

        assert_eq!(dark.surface, blue.with_lightness(0.20).packed());
    }

    #[test]
    fn no_colour_is_default_and_text_that_is_not_a_colour_is_unreadable() {
        assert_eq!(note_colour(None), None);
        for stored in ["#FFF", "#FFFFFFF", "#FFFFFG", "red", "", "FAAFA8"] {
            assert_eq!(
                note_colour(Some(stored)),
                Some(NoteColour::Unreadable),
                "{stored:?}"
            );
        }
    }

    #[test]
    fn the_palette_offers_keeps_eleven_in_order_with_what_each_stores() {
        let palette = theme().palette;

        let offered: Vec<(&str, &str)> = palette
            .iter()
            .map(|swatch| (swatch.name.as_str(), swatch.value.as_str()))
            .collect();
        assert_eq!(offered[0], ("Coral", "#FAAFA8"));
        assert_eq!(offered[10], ("Chalk", "#EFEFF1"));
        for (index, swatch) in (0u32..).zip(palette.iter()) {
            assert_eq!(
                note_colour(Some(&swatch.value)),
                Some(NoteColour::Swatch {
                    index,
                    light: swatch.light,
                    dark: swatch.dark,
                })
            );
        }
    }

    #[test]
    fn the_theme_is_the_committed_fixture_the_shells_tests_draw_with() {
        let answered = serde_json::to_value(theme()).unwrap();
        let committed: Value = serde_json::from_str(THEME_FIXTURE).unwrap();

        assert!(
            answered == committed,
            "fixtures/theme.json is not what theme() answers; it is:\n{}",
            serde_json::to_string_pretty(&answered).unwrap()
        );
    }
}
