# Issue: LLM Personal Assistant Pipeline (Inference → Action → Output)

**Title:** Build end-to-end local LLM personal assistant: prompt → inference → action → response  
**Priority:** P0 (Critical — this is the core product)  
**Labels:** `llm`, `ai`, `personal-assistant`, `p0`, `core-product`  
**Target Device:** BLU Pure XL (MT6795), then production device  
**Status:** Open  

## Problem

The LLM daemon (`user/llm_daemon.S`) exists as a skeleton with SHM mailbox, prompt/reply fields, temperature/top-k, and a generation loop. But there is no end-to-end personal assistant pipeline:
- No speech-to-text (STT) or text input integration
- No action execution (LLM decides to call, SMS, set alarm, check calendar — nothing happens)
- No text-to-speech (TTS) output
- No personal data grounding (LLM doesn't know user's contacts, calendar, location)
- No system prompt or persona for "personal assistant"

## Why This Matters for AINAOS

AINAOS's entire reason for existence is running a local LLM as a personal intelligence device. The pitch says: *"The language model is PID 1... No cloud inference. Weights resident on the device."* Without the assistant pipeline, it's just a kernel that can generate text — not a personal assistant.

## Acceptance Criteria

- [ ] System prompt: "You are AINA, a personal assistant running locally on this phone. You have access to the user's contacts, calendar, SMS, and device functions."
- [ ] Text input path: shell or GUI captures user prompt → IPC to LLM daemon → LLM generates response → display/speak
- [ ] Action calling: LLM outputs structured action JSON (e.g., `{"action": "sms.send", "to": "Mom", "text": "..."}`) → Action Harness executes via capability registry (`kernel/cap.S`)
- [ ] Capability registry integration: `SYS.INFO`, `APP.DEMO`, plus new capabilities: `PHONE.CALL`, `SMS.SEND`, `CALENDAR.READ`, `CONTACTS.READ`, `DISP.BRIGHTNESS`, `MEDIA.PLAY`
- [ ] Response output: display text on GUI, optionally TTS via audio driver
- [ ] All processing local — no network calls for inference
- [ ] Benchmark: time-to-first-token < 2 seconds, tokens/sec > 2 on BLU Pure XL (realistic for tiny model)
- [ ] Unit test: LLM receives "What's on my calendar today?" → reads calendar → responds with events

## Related Research

- `reference/os-design-research/System Call - GeeksforGeeks.html` (IPC interface)
- `reference/os-design-research/Process Management` concepts (LLM as daemon/PID 1)

## Dependencies

- Depends on: P0-01 buddy allocator (model weights, KV cache)
- Depends on: P0-02 preemptive scheduler (LLM daemon runs in background)
- Depends on: P0-04 synchronization primitives (IPC mailbox access)
- Depends on: P0-05 complete hardware drivers (audio for TTS, display for output)
- Depends on: P0-08 personal data file system (contacts, calendar)
- Depends on: P0-05 touch/display (input)
- Blocks: Demo MVP completion, product value

## Notes for Implementation

- Start with a tiny int8 model (1–10M parameters) — BLU Pure XL has no NPU
- Text input first (shell/GUI); voice (STT/TTS) post-demo
- Structured action output: simple JSON or key-value parsed in assembly
- Capability registry already has `SYS.INFO` and `APP.DEMO`; extend with device capabilities
- LLM daemon already maps 4 MB state slab + 8 MB SHM — expand via buddy allocator (P0-01)
