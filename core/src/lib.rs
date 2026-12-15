uniffi::setup_scaffolding!();

mod automatic_titles;
mod call_detector;
mod catalog;
mod chunker;
mod claude_access;
mod cleanup;
#[cfg(test)]
mod cleanup_fidelity_tests;
mod cleanup_verification;
mod cli_agent;
mod cloud;
mod command;
mod conversation_engine;
mod conversations;
mod cpu_support;
mod diarize;
mod dictation_pad;
mod engine;
mod error;
#[cfg(feature = "evaluation")]
pub mod evaluation;
mod export;
mod gesture;
mod history;
mod http;
mod inference;
mod inference_engine;
mod keyboard_writing;
mod live_dictation;
mod live_speakers;
mod llm;
mod local_decider;
mod local_engine;
mod localization;
mod meeting_app_evidence;
mod meeting_chat;
mod meeting_evidence;
mod meeting_index;
mod meeting_insight_engine;
mod meeting_insights;
mod meeting_people;
mod meeting_preview;
mod meeting_qualification;
mod meeting_recording;
mod meeting_scheduler;
mod meeting_speech;
mod meeting_suggestion_automation;
mod meeting_summary;
mod meeting_timeline;
mod meeting_utterances;
mod meetings;
mod models;
mod paste_queue;
#[cfg(feature = "peer-transport-qa")]
pub mod peer_compare;
mod provider;
mod provider_test;
mod recording;
mod remote_models;
mod retranscription;
mod rules;
mod session;
mod settings;
mod setup;
mod shortcuts;
mod speaker_commit;
mod speaker_jobs;
mod speakers;
mod speech;
mod speech_result;
mod status;
mod storage;
mod stt;
mod summary;
mod summary_structure;
mod system_llm;
mod system_stt;
mod templates;
mod transcript_filter;
mod transcript_projection;
#[cfg(test)]
mod utterance_integration_tests;
mod voices;
mod wav;
mod writing_profile;

pub use call_detector::{CallDetector, CallEvent, CallObservation};
pub use cleanup_verification::CleanupVerificationAvailability;
pub use cli_agent::{DetectedAgent, check_cli_agent, detect_cli_agents};
pub use cloud::SecretStore;
pub use cloud::account::{CloudAccount, CloudDevice, CloudLoginPoll, CloudLoginStart};
pub use cloud::link::{CloudLinkAvailability, CloudLinkPhase, CloudLinkRole, CloudLinkView};
pub use cloud::relay::{RelayAnswer, RelayRequest};
pub use cloud::setup::{CloudSyncSetup, CloudSyncSetupPhase};
pub use cloud::sync::{MASS_DELETE, MeetingSyncState, SyncItemState, SyncReport, SyncStatus};
pub use cpu_support::{UNSUPPORTED_PROCESSOR, local_models_unavailable_reason};
pub use engine::{
    ApiKeys, CleanupStatus, ConfiguredDictationModel, DictationRequest, DictationResult,
    LibrarySearch, MeetingQuestionScope, MeetingQuestionSelection, PennelEngine,
    PreparedMeetingQuestion,
};
pub use error::PennelError;
pub use export::MeetingExport;
pub use gesture::{GestureAction, HotkeyGesture, KeyEdge};
pub use history::{HistoryEntry, HistoryStatus};
pub use inference::{
    DecisionAnswer, DecisionOption, DecisionProbability, DecisionQuestion, DecisionQuestionKind,
    DecisionRequest, DecisionResult, DecisionSpan, InferenceCancellation, InferenceCapability,
    InferenceConfig, InferenceIdentity, InferenceProtocol, InferenceProtocolInfo,
    InferenceRetention, InferenceUsage, RerankPassage, RerankRequest, RerankResult, RerankScore,
    inference_protocols, new_inference_config,
};
pub use inference_engine::{InferenceAvailability, InferenceMutation, InferenceVerification};
pub use keyboard_writing::{KeyboardRewriteAction, KeyboardWritingJob};
pub use live_dictation::{
    DictationPreviewMode, DictationPreviewObserver, DictationPreviewUpdate, LiveDictationSession,
};
pub use live_speakers::{
    LiveSpeakerMemory, LiveSpeakerMetrics, LiveSpeakerObserver, LiveSpeakerState,
    LiveSpeakerStatus, LiveSpeakerUpdate, LiveSpeakerWorker,
};
pub use local_decider::{
    BundledLocalDeciderRuntime, ManagedLocalDeciderProtocol, ManagedLocalDeciderRuntime,
    ManagedLocalDeciderRuntimeStatus, VerifiedLocalDeciderArtifact,
    managed_local_decider_worker_main,
};
pub use localization::{
    InterfaceLanguage, InterfaceLanguagePreference, localize_ui_text, resolve_interface_language,
    ui_text,
};
pub use meeting_app_evidence::{
    AppEvidenceAvailability, AppEvidenceBinding, AppSpeakerEvidence, AutomaticNameAttribution,
    CandidateSource, NameCandidate, NameSuggestion, SpeakingSample, VoiceNaming, VoiceNamingStatus,
    app_speaker_highlight_latency_ms,
};
pub use meeting_chat::{ChatTurn, Citation, MeetingAnswer};
pub use meeting_evidence::{
    MeetingEvidence, MeetingSourceAnchor, evidence_revision, segment_evidence_revision,
    utterance_evidence_revision,
};
pub use meeting_index::{Passage, PassageKind};
pub use meeting_insight_engine::MeetingInsightAnalysisAdmission;
pub use meeting_insights::{
    CommitmentState, InsightAssessmentScope, InsightCandidate, InsightExtractionScope,
    InsightInsertionPreparation, InsightInsertionReceipt, InsightInsertionRequest,
    InsightInsertionResolution, InsightInsertionState, InsightItem, InsightKind,
    InsightPriorEvidence, InsightProcessing, InsightReviewState, InsightReviewUpdate,
    InsightSnapshot, InsightSource, InsightSourceReassociation, InsightSourceState,
    InsightStoreStatus, MAX_INSIGHTS_BYTES, SupportedInsightDetail, insight_dedup_key,
    insight_item_markdown,
};
pub use meeting_preview::{
    MeetingPreviewAudio, MeetingPreviewAudioObserver, MeetingPreviewMode, MeetingPreviewSnapshot,
    MeetingPreviewState, MeetingTrackPreview,
};
pub use meeting_qualification::{
    MeetingActualInference, MeetingAnalysisAvailability, MeetingAnalysisUseCase,
    MeetingConfiguredInference, MeetingIdentityEvidence, MeetingQualificationContext,
    MeetingQualificationError, MeetingQualificationEvidence, MeetingQualificationMetrics,
    MeetingQualificationRecord, MeetingQualificationRegistry, MeetingQualificationRequest,
    QualifiedMeetingAnalysis,
};
pub use meeting_recording::{
    CaptureEventKind, CaptureFormatEpoch, MeetingAudioTrack, MeetingCaptureEvent,
    MeetingRecordingMetadata, MeetingTranscriptProvenance, RecordingEnvironment,
    RecordingRecognition, RecordingSource, RecordingTrackMetadata, RecordingTranscriptionAttempt,
    RecordingTransport, resolve_meeting_audio_tracks,
};
pub use meeting_scheduler::{
    ForegroundQuestionAdmission, InferencePriority, MeetingAnalysisAdmission,
    MeetingAnalysisCoordinator, MeetingAnalysisIdentity, MeetingAnalysisResourceDemand,
    MeetingAnalysisResourceHints, MeetingAnalysisScheduleError, MeetingAnalysisState,
    MeetingAnalysisStatus, ReadyMeetingAnalysis, ScheduledMeetingSnapshot,
};
pub use meeting_summary::{
    MeetingOutputScope, MeetingSummaryCandidate, MeetingSummaryDocument, MeetingSummaryRevision,
    ShareableMeetingSummary,
};
pub use meeting_timeline::{
    MeetingSpeakerTimeline, SpeakerTimelineKind, SpeakerTimelineLane, SpeakerTimelineSpan,
};
pub use meeting_utterances::{
    AcousticTurn, AttributionKind, AutomaticAttribution, ManualCorrection,
    MeetingTranscriptSnapshot, MeetingUtterance, RecoveryAudioDisposition, RecoveryAudioProvenance,
    RecoveryAudioTrack, TimedTextSpan, TranscriptMetadataStatus, UtteranceMetadata,
};
pub use meetings::{
    FailedTranscriptionRecoveryPlan, FailedTranscriptionRecoveryReason,
    FailedTranscriptionRecoveryStatus, MeetingInfo, NoteLine, Segment, Speaker, SpeakerName,
    mark_lines,
};
pub use models::{DownloadListener, LocalModel, ModelState};
pub use paste_queue::PasteQueue;
pub use pennel_typing as keyboard;
pub use provider::{
    ProviderAccount, ProviderKind, ProviderTask, default_base_url, default_model, new_account,
    requires_key, supports,
};
pub use provider_test::{ProviderTaskTestResult, test_provider_task, test_provider_task_choice};
pub use recording::{RecordingLifecycle, RecordingPhase, RecordingState};
pub use remote_models::{RemoteModel, provider_models};
pub use retranscription::{
    MeetingRetranscriptionPlan, MeetingRetranscriptionStatus, RetranscriptionPhase,
    RetranscriptionProgress,
};
pub use rules::{
    AppRule, CalendarRule, EventRule, RecordAction, browser_apps, consent_sentence,
    consent_sentence_for_language, decide_recording, known_call_apps,
};
pub use session::{MeetingHealth, MeetingRecognition, MeetingSession};
pub use settings::{
    AppearancePreference, DictationMode, HotkeyTrigger, MeetingAppNamePolicy, ModelChoice,
    OnboardingGoal, OnboardingProgress, OnboardingStatus, OnboardingStep, PillColour, PillPosition,
    PillSize, Settings, SpeakerRecognitionMode, Style, StyleRule, SuggestionAutomation,
    SummaryAutomation, default_settings,
};
pub use setup::{SetupAccess, SetupFacts, SetupReadiness, dictation_readiness, meeting_readiness};
pub use shortcuts::{
    SHORTCUT_ACTIONS, ShortcutBinding, ShortcutCapability, ShortcutLabel, ShortcutPlatform,
    ShortcutProblem, ShortcutRow, ShortcutScope, bindings_conflict, default_shortcut,
    effective_shortcut, format_shortcut, legacy_dictate, menu_accelerator,
    reconcile_legacy_shortcuts, reset_all_shortcuts, reset_shortcut, set_shortcut,
    shortcut_capability, shortcut_rows, shortcut_scope, supported_shortcut_code, validate_shortcut,
};
pub use speaker_jobs::{
    RecognitionAudioBlock, RecognitionAudioInfo, RecognitionAudioReader, RecognitionFileTransport,
    RecognitionUploadProgress, RecognitionUploadRequest, RecognitionUploadResponse,
    SpeakerRecognitionJob, SpeakerRecognitionJobSnapshot, SpeakerRecognitionStage,
};
pub use speakers::{MeetingVoice, SpeakerProcessingStatus, SpeakerRecognition};
pub use speech_result::{SpeechTextSpan, SpeechTimingKind, SpeechTranscript};
pub use status::{CommandIntent, DictationStatus, NoSoundWatch, PillState};
pub use summary_structure::{
    MeetingSummaryRecord, SummaryAction, SummaryActionState, SummaryItem, SummaryLabels,
    SummaryProvenance, SummarySource, SummaryStructure, SummaryTopic,
};
pub use system_llm::{LanguageModelMessage, SystemLanguageModel};
pub use system_stt::{SystemTranscriber, TimedSystemTranscriber};
pub use templates::MeetingTemplate;
pub use voices::{KnownVoice, VoiceProfile};
