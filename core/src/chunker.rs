use crate::speech::has_speech;

const MIN_SECONDS: u32 = 15;
const MAX_SECONDS: u32 = 30;
const FRAME_MS: u32 = 100;
const SILENCE_FRAMES: usize = 6;
const SILENCE_RMS: f32 = 0.01;
/// Without a real pause before the maximum, look this far back for the gap between two words.
const FALLBACK_SEARCH_SECONDS: u32 = 5;
/// The fallback gap must be clearly quieter than the speech around it to be worth cutting in.
const FALLBACK_QUIET_RATIO: f32 = 0.5;

#[derive(Debug, Clone, PartialEq)]
pub struct Chunk {
    pub start_ms: u64,
    pub samples: Vec<f32>,
}

/// Splits a continuous track into 15–30 s pieces, preferring to cut in a pause so words aren't split.
pub struct Chunker {
    sample_rate: u32,
    buffer: Vec<f32>,
    buffer_start: u64,
    quiet: Vec<bool>,
    rms: Vec<f32>,
}

impl Chunker {
    pub fn new(sample_rate: u32) -> Self {
        Self {
            sample_rate,
            buffer: Vec::new(),
            buffer_start: 0,
            quiet: Vec::new(),
            rms: Vec::new(),
        }
    }

    fn frame_len(&self) -> usize {
        (self.sample_rate * FRAME_MS / 1000) as usize
    }

    pub fn push(&mut self, samples: &[f32]) -> Vec<Chunk> {
        self.buffer.extend_from_slice(samples);
        self.update_quiet();
        let mut chunks = Vec::new();
        while let Some(cut) = self.cut_point() {
            chunks.extend(self.take(cut));
        }
        chunks
    }

    pub fn flush(&mut self) -> Option<Chunk> {
        let len = self.buffer.len();
        if len == 0 {
            return None;
        }
        self.take(len)
    }

    pub(crate) fn current_start_ms(&self) -> u64 {
        self.buffer_start * 1000 / u64::from(self.sample_rate)
    }

    pub(crate) fn current_start_sample(&self) -> u64 {
        self.buffer_start
    }

    /// Finish the current audio before a device interruption without allocating the missing silence.
    pub fn skip_to(&mut self, sample_offset: u64) -> Option<Chunk> {
        let end = self.buffer_start + self.buffer.len() as u64;
        if sample_offset <= end {
            return None;
        }
        let last = self.flush();
        self.buffer_start = sample_offset;
        last
    }

    fn update_quiet(&mut self) {
        let frame = self.frame_len();
        while (self.quiet.len() + 1) * frame <= self.buffer.len() {
            let start = self.quiet.len() * frame;
            let window = &self.buffer[start..start + frame];
            let rms = (window.iter().map(|s| s * s).sum::<f32>() / frame as f32).sqrt();
            self.quiet.push(rms < SILENCE_RMS);
            self.rms.push(rms);
        }
    }

    fn cut_point(&self) -> Option<usize> {
        let frame = self.frame_len();
        let min = (self.sample_rate * MIN_SECONDS) as usize;
        let max = (self.sample_rate * MAX_SECONDS) as usize;
        let mut run = 0;
        for (i, quiet) in self.quiet.iter().enumerate() {
            let end = (i + 1) * frame;
            if end > max {
                break;
            }
            run = if *quiet { run + 1 } else { 0 };
            if run >= SILENCE_FRAMES && end >= min {
                return Some(end);
            }
        }
        (self.buffer.len() >= max).then(|| self.quietest_cut(max))
    }

    /// Cuts in the middle of the quietest frame shortly before `max`, so continuous speech is
    /// split between words rather than mid-word; uniform audio still cuts exactly at `max`.
    fn quietest_cut(&self, max: usize) -> usize {
        let frame = self.frame_len();
        let last = max / frame;
        let first = last.saturating_sub((FALLBACK_SEARCH_SECONDS * 1000 / FRAME_MS) as usize);
        let window = &self.rms[first..last.min(self.rms.len())];
        if window.is_empty() {
            return max;
        }
        let mut sorted = window.to_vec();
        sorted.sort_by(f32::total_cmp);
        let median = sorted[sorted.len() / 2];
        let (offset, quietest) =
            window
                .iter()
                .enumerate()
                .fold((0, f32::INFINITY), |best, (i, &rms)| {
                    if rms <= best.1 { (i, rms) } else { best }
                });
        if quietest >= median * FALLBACK_QUIET_RATIO {
            return max;
        }
        (first + offset) * frame + frame / 2
    }

    fn take(&mut self, len: usize) -> Option<Chunk> {
        let samples: Vec<f32> = self.buffer.drain(..len).collect();
        let start_ms = self.buffer_start * 1000 / u64::from(self.sample_rate);
        self.buffer_start += len as u64;
        self.quiet.clear();
        self.rms.clear();
        self.update_quiet();
        has_speech(&samples, self.sample_rate).then_some(Chunk { start_ms, samples })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SR: usize = 16_000;

    fn tone(seconds: f32) -> Vec<f32> {
        (0..(seconds * SR as f32) as usize)
            .map(|i| 0.2 * (i as f32 * 440.0 * std::f32::consts::TAU / SR as f32).sin())
            .collect()
    }

    fn silence(seconds: f32) -> Vec<f32> {
        vec![0.0; (seconds * SR as f32) as usize]
    }

    fn secs(chunk: &Chunk) -> f32 {
        chunk.samples.len() as f32 / SR as f32
    }

    #[test]
    fn cuts_at_silence_after_minimum() {
        let mut chunker = Chunker::new(SR as u32);
        let audio = [tone(20.0), silence(1.0), tone(5.0)].concat();
        let chunks = chunker.push(&audio);
        assert_eq!(chunks.len(), 1);
        assert!(
            (20.0..=21.0).contains(&secs(&chunks[0])),
            "{}",
            secs(&chunks[0])
        );
    }

    #[test]
    fn hard_cut_at_maximum() {
        let mut chunker = Chunker::new(SR as u32);
        let chunks = chunker.push(&tone(40.0));
        assert_eq!(chunks.len(), 1);
        assert_eq!(chunks[0].samples.len(), 30 * SR);
    }

    #[test]
    fn long_speech_without_a_pause_is_cut_in_its_quietest_gap() {
        let mut chunker = Chunker::new(SR as u32);
        // A 200 ms gap is shorter than the 600 ms pause rule but still between two words.
        let audio = [tone(27.0), silence(0.2), tone(10.0)].concat();
        let chunks = chunker.push(&audio);
        assert_eq!(chunks.len(), 1);
        assert!(
            (27.0..=27.2).contains(&secs(&chunks[0])),
            "{}",
            secs(&chunks[0])
        );
    }

    #[test]
    fn quietest_gap_cut_does_not_depend_on_push_sizes() {
        let audio = [tone(27.0), silence(0.2), tone(10.0)].concat();
        let mut big = Chunker::new(SR as u32);
        let mut expected = big.push(&audio);
        expected.extend(big.flush());
        let mut small = Chunker::new(SR as u32);
        let mut actual: Vec<Chunk> = audio.chunks(1234).flat_map(|b| small.push(b)).collect();
        actual.extend(small.flush());
        let shape = |chunks: &[Chunk]| -> Vec<(u64, usize)> {
            chunks
                .iter()
                .map(|c| (c.start_ms, c.samples.len()))
                .collect()
        };
        assert_eq!(shape(&actual), shape(&expected));
        let total: usize = actual.iter().map(|c| c.samples.len()).sum();
        assert_eq!(total, audio.len());
    }

    #[test]
    fn start_times_are_cumulative() {
        let mut chunker = Chunker::new(SR as u32);
        let mut chunks = chunker.push(&tone(65.0));
        chunks.extend(chunker.flush());
        assert_eq!(chunks[0].start_ms, 0);
        assert_eq!(chunks[1].start_ms, 30_000);
        assert_eq!(chunks[2].start_ms, 60_000);
    }

    #[test]
    fn silent_chunks_are_skipped_but_time_advances() {
        let mut chunker = Chunker::new(SR as u32);
        let mut chunks = chunker.push(&[silence(30.0), tone(20.0)].concat());
        chunks.extend(chunker.flush());
        assert_eq!(chunks.len(), 1);
        assert!(chunks[0].start_ms >= 30_000, "{}", chunks[0].start_ms);
    }

    #[test]
    fn flush_returns_remainder() {
        let mut chunker = Chunker::new(SR as u32);
        assert!(chunker.push(&tone(5.0)).is_empty());
        let rest = chunker.flush().unwrap();
        assert_eq!(rest.samples.len(), 5 * SR);
        assert!(chunker.flush().is_none());
    }

    #[test]
    fn push_in_small_buffers_equals_one_big_push() {
        let audio = [tone(20.0), silence(1.0), tone(15.0)].concat();
        let mut big = Chunker::new(SR as u32);
        let mut expected = big.push(&audio);
        expected.extend(big.flush());
        let mut small = Chunker::new(SR as u32);
        let mut actual: Vec<Chunk> = audio.chunks(1600).flat_map(|b| small.push(b)).collect();
        actual.extend(small.flush());
        assert_eq!(actual.len(), expected.len());
        for (a, e) in actual.iter().zip(&expected) {
            assert_eq!((a.start_ms, a.samples.len()), (e.start_ms, e.samples.len()));
        }
    }

    #[test]
    fn interrupted_track_preserves_session_clock_without_materializing_silence() {
        let mut chunker = Chunker::new(SR as u32);
        chunker.push(&tone(3.0));
        assert_eq!(chunker.skip_to(3_600 * SR as u64).unwrap().start_ms, 0);
        chunker.push(&tone(2.0));
        let resumed = chunker.flush().unwrap();
        assert_eq!(resumed.start_ms, 3_600_000);
        assert_eq!(resumed.samples.len(), 2 * SR);
    }
}
