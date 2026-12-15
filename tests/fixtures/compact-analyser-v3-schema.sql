-- Exact synthetic-fixture DDL extracted from chrober/essentia-analyser
-- e53a2f75cae158c6f7efe657a507381d5901e44f src/storage.rs and src/scan_history.rs.
-- Original MIT notice:
-- MIT License
-- 
-- Copyright (c) 2026 contributors to bliss-mood-poc
-- 
-- Permission is hereby granted, free of charge, to any person obtaining a copy
-- of this software and associated documentation files (the "Software"), to deal
-- in the Software without restriction, including without limitation the rights
-- to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
-- copies of the Software, and to permit persons to whom the Software is
-- furnished to do so, subject to the following conditions:
-- 
-- The above copyright notice and this permission notice shall be included in
-- all copies or substantial portions of the Software.
-- 
-- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
-- IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
-- FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
-- AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
-- LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
-- OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
-- THE SOFTWARE.
-- 
PRAGMA foreign_keys=ON;
CREATE TABLE IF NOT EXISTS mood_models (
    model_key TEXT PRIMARY KEY,
    embedding_model TEXT NOT NULL,
    classification_model TEXT NOT NULL,
    models_sha256_json TEXT NOT NULL,
    preprocessing_version TEXT NOT NULL,
    aggregation TEXT NOT NULL,
    classes_json TEXT NOT NULL,
    validated_against_essentia INTEGER NOT NULL
        CHECK (validated_against_essentia IN (0,1))
);
CREATE TABLE IF NOT EXISTS mood_tracks (
    track_file TEXT PRIMARY KEY NOT NULL,
    audio_sha256 TEXT NOT NULL,
    model_key TEXT NOT NULL REFERENCES mood_models(model_key),
    scores_f32_le BLOB NOT NULL CHECK (length(scores_f32_le) = 224),
    patches_analyzed INTEGER NOT NULL CHECK (patches_analyzed > 0),
    analyzed_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS mood_tracks_model_idx ON mood_tracks(model_key);
CREATE TABLE IF NOT EXISTS mood_track_state (
    track_file TEXT PRIMARY KEY REFERENCES mood_tracks(track_file) ON DELETE CASCADE,
    file_size INTEGER NOT NULL,
    modified_ns INTEGER NOT NULL,
    model_key TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS feature_models (
    model_key TEXT PRIMARY KEY,
    embedding_model TEXT NOT NULL,
    classification_model TEXT NOT NULL,
    models_sha256_json TEXT NOT NULL,
    preprocessing_version TEXT NOT NULL,
    aggregation TEXT NOT NULL,
    classes_json TEXT NOT NULL,
    validated_against_essentia INTEGER NOT NULL CHECK (validated_against_essentia IN (0,1))
);
CREATE TABLE IF NOT EXISTS feature_tracks (
    track_file TEXT NOT NULL,
    model_id TEXT NOT NULL,
    capability TEXT NOT NULL,
    audio_sha256 TEXT NOT NULL,
    model_key TEXT NOT NULL REFERENCES feature_models(model_key),
    scores_f32_le BLOB NOT NULL CHECK (length(scores_f32_le) > 0 AND length(scores_f32_le) % 4 = 0),
    patches_analyzed INTEGER NOT NULL CHECK (patches_analyzed > 0),
    analyzed_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (track_file, model_id)
);
CREATE INDEX IF NOT EXISTS feature_tracks_model_key_idx ON feature_tracks(model_key);
CREATE TABLE IF NOT EXISTS feature_track_state (
    track_file TEXT NOT NULL,
    model_id TEXT NOT NULL,
    file_size INTEGER NOT NULL,
    modified_ns INTEGER NOT NULL,
    model_key TEXT NOT NULL,
    PRIMARY KEY (track_file, model_id),
    FOREIGN KEY (track_file, model_id) REFERENCES feature_tracks(track_file, model_id) ON DELETE CASCADE
);
-- Additive schema-v3 diagnostics; rejected attempts intentionally have no
-- foreign key to feature_tracks or feature_models, since neither was written.
CREATE TABLE IF NOT EXISTS feature_decode_diagnostics (
    track_file TEXT NOT NULL,
    model_id TEXT NOT NULL,
    model_key TEXT NOT NULL,
    policy TEXT NOT NULL CHECK(policy IN ('reject','accept')),
    status TEXT NOT NULL CHECK(status IN ('clean','accepted','rejected')),
    warning_count INTEGER NOT NULL CHECK(warning_count >= 0),
    stderr_lines INTEGER NOT NULL CHECK(stderr_lines >= warning_count),
    audio_sha256 TEXT,
    file_size INTEGER,
    modified_ns INTEGER,
    observed_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (track_file,model_id,model_key)
);
-- Text is separate from counts to preserve older guard observations and make
-- absence of message capture distinguishable from an observed empty list.
CREATE TABLE IF NOT EXISTS feature_decode_messages (
    track_file TEXT NOT NULL,
    model_id TEXT NOT NULL,
    model_key TEXT NOT NULL,
    warning_messages_json TEXT NOT NULL,
    other_stderr_messages_json TEXT NOT NULL,
    warning_messages_omitted INTEGER NOT NULL CHECK(warning_messages_omitted >= 0),
    other_stderr_messages_omitted INTEGER NOT NULL CHECK(other_stderr_messages_omitted >= 0),
    PRIMARY KEY (track_file,model_id,model_key),
    FOREIGN KEY (track_file,model_id,model_key)
        REFERENCES feature_decode_diagnostics(track_file,model_id,model_key) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS analysis_runs (
    run_id INTEGER PRIMARY KEY,
    started_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    analyser_version TEXT NOT NULL,
    executable_sha256 TEXT,
    settings_json TEXT NOT NULL,
    model_keys_json TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS analysis_attempts (
    attempt_id INTEGER PRIMARY KEY,
    run_id INTEGER NOT NULL REFERENCES analysis_runs(run_id),
    track_file TEXT NOT NULL,
    outcome TEXT NOT NULL CHECK(outcome IN ('success','analysis_failed','storage_failed','source_unavailable','mapping_failed')),
    file_size INTEGER,
    modified_ns INTEGER,
    audio_sha256 TEXT,
    patches_analyzed INTEGER,
    sample_rate INTEGER,
    timings_json TEXT,
    diagnostics_json TEXT,
    error_message TEXT,
    observed_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX IF NOT EXISTS analysis_attempts_track_idx ON analysis_attempts(track_file,attempt_id DESC);
CREATE TABLE IF NOT EXISTS feature_attempt_links (
    track_file TEXT NOT NULL,
    model_id TEXT NOT NULL,
    attempt_id INTEGER NOT NULL REFERENCES analysis_attempts(attempt_id),
    PRIMARY KEY(track_file,model_id)
);
-- Retain prior vectors without exposing known-stale source identities to
-- existing v3 readers, which only read feature_tracks.
CREATE TABLE IF NOT EXISTS feature_retired_tracks (
    retired_id INTEGER PRIMARY KEY,
    track_file TEXT NOT NULL,
    model_id TEXT NOT NULL,
    model_key TEXT NOT NULL REFERENCES feature_models(model_key),
    capability TEXT NOT NULL,
    audio_sha256 TEXT NOT NULL,
    scores_f32_le BLOB NOT NULL,
    patches_analyzed INTEGER NOT NULL,
    analyzed_at TEXT NOT NULL,
    file_size INTEGER,
    modified_ns INTEGER,
    producing_attempt_id INTEGER REFERENCES analysis_attempts(attempt_id),
    retired_by_attempt_id INTEGER NOT NULL REFERENCES analysis_attempts(attempt_id),
    reason TEXT NOT NULL CHECK(reason IN ('source_hash_changed','source_stat_changed')),
    decoder_status TEXT,
    decoder_policy TEXT,
    warning_count INTEGER,
    stderr_lines INTEGER,
    warning_messages_json TEXT,
    other_stderr_messages_json TEXT,
    warning_messages_omitted INTEGER,
    other_stderr_messages_omitted INTEGER,
    diagnostic_observed_at TEXT,
    retired_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
