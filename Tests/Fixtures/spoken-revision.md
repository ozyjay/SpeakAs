# Spoken revision fixture

[Recorded sample](monday_wednesday_test1.m4a) · 26 seconds. To try it through the current microphone workflow, play the clip through speakers while SpeakAs listens.

Use Bullet points in a fresh SpeakAs session. Read the three lines aloud in order. After each line, pause and wait for the generated output to update before continuing. Save the output at each checkpoint. If a checkpoint fails, note whether the live transcript showed the missing words, then continue.

1. “Let’s launch on Monday. Use blue for the theme, and make sure we support dark mode.”
2. “Actually, move the launch to Wednesday and use green instead of blue. Let’s add offline support as well.”
3. “One more thing: ask Priya to test offline mode by Tuesday.”

## Expected checkpoints

| After line | Expected meaning |
| --- | --- |
| 1 | The launch is planned for Monday. The theme is blue. Dark mode is supported as a requirement. |
| 2 | The launch is planned for Wednesday. The theme is green. Dark mode remains and offline support is added. Monday and blue are absent. |
| 3 | All line 2 requirements remain. Priya should test offline mode by Tuesday. |

Judge the meaning rather than exact wording or bullet count. “Offline” and “off-line” are equivalent. The launch should still read as planned.

For a control run, apply the same lines in typed mode, waiting for each revision. If dark mode appears after line 1 and disappears later, the revision lost a requirement. If it is absent after line 1, compare the live transcript and typed result to narrow down whether recognition or the initial revision missed it.

## Automated file replay

From the repository root in PowerShell (`pwsh`), run:

```powershell
pwsh -NoProfile -Command {
    $env:SPEAKAS_TEST_AUDIO = '1'
    swift test --filter SpokenRevisionIntegrationTests
    exit $LASTEXITCODE
}
```

The test reads the fixture directly with Apple's on-device SpeechAnalyzer, splits the transcript at the spoken cues, and sends each phrase through the production revision engine. It reports each checkpoint and checks that the original dark-mode item keeps its ID and text. Australian or US English speech assets and a ready Apple Intelligence model are required. To let Apple install the speech asset on the first run, add `$env:SPEAKAS_INSTALL_SPEECH_ASSET = '1'` before `swift test` inside the command block.

Plain `swift test` skips file replay. The app uses a different recogniser for live capture, so microphone input, partial results and pause detection still need the manual check above.
