---
name: speakas-revision-engine
description: Change or review SpeakAs document revision behaviour. Use for Foundation Models prompts, guided output, formats, serial queueing, retry, undo, clear, and stale results.
---

# Work on the revision engine

SpeakAs revises a complete document snapshot from one new phrase; it does not append blindly. Preserve these invariants:

- Return a complete replacement in the selected format.
- Preserve unaffected facts, replace superseded facts, merge duplicates, and invent nothing.
- Process phrases serially so each sees the latest committed output.
- Reject cancelled or stale generation results after clear or session replacement.
- Retain the last successful output and enough queue state to retry failures.
- Add undo history only when output changes.

Keep guided generation and the prompt contract aligned. Action items may include owners or deadlines only when stated.

For a semantic smoke check, apply `Launch Monday, use blue, support dark mode.` and then `Actually Wednesday, green instead, add offline support.` Confirm Monday and blue disappear, Wednesday and green replace them, and dark mode plus offline support remain. Repeat for affected formats. Distinguish deterministic tests from manual, model-dependent observations.
