//! Per-meeting recognition context: the meeting's established spoken language and the most
//! recent text of each track, so independently recognized 15–30 s chunks behave like one call.

use std::collections::{BTreeMap, HashMap};

/// Words of agreeing detections needed before a meeting language is established.
const LOCK_WORDS: usize = 25;
/// Share of all detected words the leading language needs before it is established.
const LOCK_SHARE: f32 = 0.7;
/// Characters of the previous chunk offered to the model as context.
const CONTEXT_CHARS: usize = 200;

/// Languages a recognizer confuses with each other on short audio. A chunk detected as a
/// different member of the meeting language's group is recognized again in the meeting
/// language; any other language (such as English in a Dutch meeting) is kept as spoken.
const CONFUSABLE: &[&[&str]] = &[
    &["nl", "af", "fy", "li", "lb", "de"],
    &["da", "no", "nn", "nb", "sv"],
    &["es", "pt", "gl", "ca"],
    &["hr", "sr", "bs"],
    &["ru", "uk", "be"],
    &["id", "ms"],
    &["hi", "ur"],
];

fn base(code: &str) -> String {
    code.split(['-', '_'])
        .next()
        .unwrap_or(code)
        .to_ascii_lowercase()
}

#[derive(Debug, Default)]
pub(crate) struct MeetingSpeech {
    configured: Option<String>,
    detected_words: BTreeMap<String, usize>,
    established: Option<String>,
    previous: HashMap<String, String>,
}

impl MeetingSpeech {
    pub(crate) fn new(configured: Option<&str>) -> Self {
        Self {
            configured: configured.map(base),
            ..Self::default()
        }
    }

    /// The meeting language once detections agree; an explicit setting is never second-guessed.
    #[cfg(test)]
    pub(crate) fn established(&self) -> Option<&str> {
        self.established.as_deref()
    }

    /// The language to recognize a chunk again in, when its detection is a likely confusion.
    pub(crate) fn correction_for(&self, detected: Option<&str>) -> Option<String> {
        if self.configured.is_some() {
            return None;
        }
        let established = self.established.as_deref()?;
        let detected = base(detected?);
        (detected != established
            && CONFUSABLE
                .iter()
                .any(|group| group.contains(&established) && group.contains(&detected.as_str())))
        .then(|| established.to_owned())
    }

    /// Records one recognized chunk of `track`.
    pub(crate) fn observe(&mut self, track: &str, detected: Option<&str>, text: &str) {
        let words = text.split_whitespace().count();
        if words == 0 {
            return;
        }
        if self.configured.is_none()
            && self.established.is_none()
            && let Some(language) = detected
        {
            *self.detected_words.entry(base(language)).or_default() += words;
            let total: usize = self.detected_words.values().sum();
            if let Some((language, &count)) =
                self.detected_words.iter().max_by_key(|(_, count)| **count)
                && count >= LOCK_WORDS
                && count as f32 >= total as f32 * LOCK_SHARE
            {
                self.established = Some(language.clone());
            }
        }
        let tail = tail_chars(text, CONTEXT_CHARS);
        self.previous.insert(track.to_owned(), tail);
    }

    /// The end of the previous chunk on `track`, safe to place in a model's context slot.
    pub(crate) fn context(&self, track: &str) -> Option<String> {
        self.previous
            .get(track)
            .map(|text| text.replace("<|", "").replace("|>", ""))
            .filter(|text| !text.trim().is_empty())
    }
}

/// The last `max` characters of `text`, starting at a word boundary when one is available.
fn tail_chars(text: &str, max: usize) -> String {
    let text = text.trim();
    let count = text.chars().count();
    if count <= max {
        return text.to_owned();
    }
    let start = text
        .char_indices()
        .nth(count - max)
        .map_or(0, |(index, _)| index);
    let tail = &text[start..];
    match tail.find(char::is_whitespace) {
        Some(space) if space + 1 < tail.len() => tail[space..].trim_start().to_owned(),
        _ => tail.to_owned(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn words(n: usize, word: &str) -> String {
        vec![word; n].join(" ")
    }

    #[test]
    fn establishes_the_language_once_detections_agree() {
        let mut speech = MeetingSpeech::new(None);
        speech.observe("me", Some("nl"), &words(10, "goed"));
        assert_eq!(speech.established(), None);
        speech.observe("others", Some("nl-BE"), &words(20, "goed"));
        assert_eq!(speech.established(), Some("nl"));
    }

    #[test]
    fn mixed_detections_without_a_clear_majority_stay_open() {
        let mut speech = MeetingSpeech::new(None);
        speech.observe("me", Some("nl"), &words(20, "goed"));
        speech.observe("others", Some("en"), &words(20, "good"));
        assert_eq!(speech.established(), None);
        assert_eq!(speech.correction_for(Some("af")), None);
    }

    #[test]
    fn corrects_confusable_detections_but_keeps_english() {
        let mut speech = MeetingSpeech::new(None);
        speech.observe("me", Some("nl"), &words(30, "goed"));
        assert_eq!(speech.correction_for(Some("af")).as_deref(), Some("nl"));
        assert_eq!(speech.correction_for(Some("de")).as_deref(), Some("nl"));
        assert_eq!(speech.correction_for(Some("en")), None);
        assert_eq!(speech.correction_for(Some("nl")), None);
        assert_eq!(speech.correction_for(None), None);
    }

    #[test]
    fn an_explicit_language_is_never_overridden() {
        let mut speech = MeetingSpeech::new(Some("de"));
        speech.observe("me", Some("nl"), &words(40, "goed"));
        assert_eq!(speech.established(), None);
        assert_eq!(speech.correction_for(Some("nl")), None);
    }

    #[test]
    fn context_is_the_recent_tail_of_the_same_track() {
        let mut speech = MeetingSpeech::new(None);
        let long = format!("{} einde van de zin", words(80, "begin"));
        speech.observe("me", Some("nl"), &long);
        speech.observe("others", Some("nl"), "Iets anders <|nl|> hier");
        let me = speech.context("me").unwrap();
        assert!(me.chars().count() <= CONTEXT_CHARS, "{}", me.len());
        assert!(me.ends_with("einde van de zin"));
        assert!(me.starts_with("begin"));
        assert_eq!(
            speech.context("others").as_deref(),
            Some("Iets anders nl hier")
        );
        assert_eq!(speech.context("room"), None);
    }

    #[test]
    fn empty_chunks_change_nothing() {
        let mut speech = MeetingSpeech::new(None);
        speech.observe("me", Some("nl"), "Vorige zin.");
        speech.observe("me", Some("en"), "   ");
        assert_eq!(speech.context("me").as_deref(), Some("Vorige zin."));
    }
}
