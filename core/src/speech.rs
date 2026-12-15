use std::ops::Range;

use crate::speech_result::SpeechTranscript;

const MIN_SECONDS: f32 = 0.3;
const MIN_RMS: f32 = 0.005;

/// Phrases speech-to-text models emit on silence or noise, compared after normalizing.
const HALLUCINATIONS: &[&str] = &[
    "",
    "thanks for watching",
    "thank you for watching",
    "ondertiteld door de amara.org gemeenschap",
    "ondertiteling door de amara.org gemeenschap",
    "bedankt voor het kijken",
    "tot de volgende keer",
];

pub fn has_speech(samples: &[f32], sample_rate: u32) -> bool {
    if (samples.len() as f32) < MIN_SECONDS * sample_rate as f32 {
        return false;
    }
    let mean_square = samples.iter().map(|s| s * s).sum::<f32>() / samples.len() as f32;
    mean_square.sqrt() >= MIN_RMS
}

pub fn is_hallucination(text: &str) -> bool {
    let normalized = text.trim().to_lowercase();
    let normalized =
        normalized.trim_end_matches(|c: char| c.is_ascii_punctuation() || c.is_whitespace());
    HALLUCINATIONS.contains(&normalized)
}

/// Removes Whisper artifacts inside otherwise real meeting text: decoding loops and subtitle
/// credits learned from training data. Ordinary short repetitions ("nee, nee, nee") are kept.
pub(crate) fn clean_meeting_transcript(transcript: SpeechTranscript) -> SpeechTranscript {
    let mut ranges = credit_ranges(&transcript.text);
    ranges.extend(loop_ranges(&transcript.text));
    ranges.sort_by_key(|range| range.start);
    let mut merged: Vec<Range<usize>> = Vec::new();
    for range in ranges {
        match merged.last_mut() {
            Some(last) if range.start <= last.end => last.end = last.end.max(range.end),
            _ => merged.push(range),
        }
    }
    transcript.without_ranges(&merged)
}

const MAX_LOOP_WORDS: usize = 10;

fn loop_threshold(words: usize) -> usize {
    match words {
        1 => 5,
        2 | 3 => 4,
        _ => 3,
    }
}

fn normalized_word(word: &str) -> String {
    word.trim_matches(|c: char| !c.is_alphanumeric())
        .to_lowercase()
}

/// Keeps the first occurrence of an n-gram that repeats back to back past its threshold.
fn loop_ranges(text: &str) -> Vec<Range<usize>> {
    let words: Vec<(usize, &str)> = text
        .split_whitespace()
        .map(|word| (word.as_ptr() as usize - text.as_ptr() as usize, word))
        .collect();
    let keys: Vec<String> = words
        .iter()
        .map(|(_, word)| normalized_word(word))
        .collect();
    let mut ranges = Vec::new();
    let mut i = 0;
    while i < words.len() {
        let mut advanced = false;
        for n in 1..=MAX_LOOP_WORDS.min(words.len() - i) {
            if keys[i..i + n].iter().any(String::is_empty) {
                break;
            }
            let mut repeats = 1;
            while i + (repeats + 1) * n <= words.len()
                && keys[i + repeats * n..i + (repeats + 1) * n] == keys[i..i + n]
            {
                repeats += 1;
            }
            if repeats >= loop_threshold(n) {
                let first_end = words[i + n - 1].0 + words[i + n - 1].1.len();
                let run_end = i + repeats * n;
                let end = words.get(run_end).map_or(text.len(), |(start, _)| *start);
                let keep_separator = run_end < words.len();
                let start = if keep_separator {
                    words[i + n].0
                } else {
                    first_end
                };
                ranges.push(start..end);
                i = run_end;
                advanced = true;
                break;
            }
        }
        if !advanced {
            i += 1;
        }
    }
    ranges
}

/// Whole sentences that are subtitle credits, wherever Whisper appends them.
fn credit_ranges(text: &str) -> Vec<Range<usize>> {
    let mut ranges = Vec::new();
    let mut start = 0;
    let bytes = text.as_bytes();
    for (index, c) in text.char_indices() {
        let terminator = matches!(c, '.' | '!' | '?')
            && bytes
                .get(index + 1)
                .is_none_or(|next| next.is_ascii_whitespace());
        let last = index + c.len_utf8() == text.len();
        if !terminator && !last {
            continue;
        }
        let mut end = index + c.len_utf8();
        while bytes.get(end).is_some_and(u8::is_ascii_whitespace) {
            end += 1;
        }
        let sentence = text[start..end].trim().to_lowercase();
        if sentence.contains("amara.org")
            || sentence.starts_with("ondertiteld door")
            || sentence.starts_with("ondertiteling:")
            || sentence.starts_with("ondertiteling door")
        {
            // Keep the separator before a removed final sentence out of the result.
            let from = if end == text.len() {
                text[..start].trim_end().len()
            } else {
                start
            };
            ranges.push(from..end);
        }
        start = end;
    }
    ranges
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::speech_result::SpeechTimingKind;

    fn sine(seconds: f32, amplitude: f32) -> Vec<f32> {
        (0..(seconds * 16000.0) as usize)
            .map(|i| amplitude * (i as f32 * 440.0 * std::f32::consts::TAU / 16000.0).sin())
            .collect()
    }

    #[test]
    fn short_audio_is_not_speech() {
        assert!(!has_speech(&sine(0.2, 0.3), 16000));
    }

    #[test]
    fn silence_is_not_speech() {
        assert!(!has_speech(&vec![0.0; 32000], 16000));
        assert!(!has_speech(&sine(2.0, 0.001), 16000));
    }

    #[test]
    fn normal_audio_is_speech() {
        assert!(has_speech(&sine(1.0, 0.2), 16000));
    }

    #[test]
    fn filters_known_hallucinations() {
        assert!(is_hallucination(
            " Ondertiteld door de Amara.org gemeenschap "
        ));
        assert!(is_hallucination("Thank you for watching."));
        assert!(is_hallucination(""));
        assert!(!is_hallucination("Thank you, Sarah, see you tomorrow."));
    }

    #[test]
    fn collapses_repetition_loops_but_keeps_ordinary_repeats() {
        assert_eq!(
            cleaned("We beginnen. Ja ja ja ja ja ja ja ja"),
            "We beginnen. Ja"
        );
        assert_eq!(
            cleaned(
                "en dan gaan we verder en dan gaan we verder en dan gaan we verder en dan gaan we verder"
            ),
            "en dan gaan we verder"
        );
        assert_eq!(
            cleaned("Nee, nee, nee. Dat klopt niet."),
            "Nee, nee, nee. Dat klopt niet."
        );
        assert_eq!(cleaned("heel heel goed"), "heel heel goed");
    }

    #[test]
    fn removes_embedded_subtitle_credits() {
        assert_eq!(
            cleaned("De deadline is vrijdag. Ondertiteld door de Amara.org gemeenschap"),
            "De deadline is vrijdag."
        );
        assert_eq!(
            cleaned("Subtitles by the Amara.org community. We need the budget."),
            "We need the budget."
        );
        assert_eq!(cleaned("Ondertiteling: TV Gelderland 2021"), "");
        assert_eq!(
            cleaned("Ik heb de ondertiteling nagekeken."),
            "Ik heb de ondertiteling nagekeken."
        );
    }

    #[test]
    fn cleaning_keeps_timings_for_the_retained_words() {
        let text = "Klaar. ja ja ja ja ja ja".to_owned();
        let words: Vec<(String, u64, u64)> = text
            .split_whitespace()
            .enumerate()
            .map(|(i, w)| (w.to_owned(), i as u64 * 100, i as u64 * 100 + 90))
            .collect();
        let timed = SpeechTranscript::from_parts(text, &words, SpeechTimingKind::Word, 10_000);
        assert_eq!(timed.spans.len(), 7);
        let cleaned = clean_meeting_transcript(timed);
        assert_eq!(cleaned.text, "Klaar. ja");
        assert_eq!(cleaned.timing_kind, SpeechTimingKind::Word);
        assert_eq!(cleaned.spans.len(), 2);
        assert_eq!(cleaned.spans[1].start_ms, 100);
        assert_eq!(
            cleaned.spans.last().unwrap().end_byte as usize,
            cleaned.text.len()
        );
    }

    fn cleaned(text: &str) -> String {
        clean_meeting_transcript(SpeechTranscript::plain(text)).text
    }

    #[test]
    fn real_short_replies_are_kept() {
        assert!(!is_hallucination("Thank you."));
        assert!(!is_hallucination("You?"));
    }
}
