# Editing Demo Implementation Plan

> Implement inline using superpowers:executing-plans. The user approved the storyboard and requested execution.

**Goal:** Deliver an editing-only MP4 showing the four approved editing examples.

**Architecture:** Add an opt-in editing scene to the existing Demo recorder, isolated from its Google-account setup. Use the actual checklist, parser and full editor. Keep output and evidence in evidence/editing-demo.

**Tech Stack:** Swift, AppKit, ScreenCaptureKit, AVFoundation.

**Spec:** docs/superpowers/specs/2026-12-04-editing-demo-design.md

## Global Constraints

- No calendar display, saves, online-account changes or normal-settings changes.
- Real editing controls and parser; fictional events.
- Readable natural-language typing and pauses; approximately 35 seconds.

## Review Focus

- Recorder access may fail: verify a short clip before final recording.
- Native popup may exceed stage: assert containment and inspect frames.
- Repeating boundaries align with meeting weekdays: check actual parsed dates.
- Enter in row editor must return to list without saving.
- Original Google demo must retain its existing path.

### Task 1: Editing scene and recording

- [x] Add isolated `--editing-demo` path alongside `--demo`, with no Google preparation or writes.
- [x] Build fictional preview through CaptureExtractor and show real controls.
- [x] Script inline time, day/time, repeat-boundary and full-field edits; assert results.
- [x] Run a short recording preflight, then record MP4 and review frames.
- [x] Run repository checks, review change and footage, update brief and commit.

## Verification and decisions

- Two-second ScreenCaptureKit preflight passed at 1280×800.
- Final take: 29.4 seconds; all recorded keyframes readable; field edits and exact repeat bounds checked; no outbox created.
- First take rejected by recorded-frame checks. Replaced ambiguous synthetic Enter dispatch with the same controller completion actions and recorded sequentially after UI checks.
- Original Google demo path unchanged; editing-only path exits before account preparation.
- Full repository checks passed before the final take; repeated against final source before completion.
