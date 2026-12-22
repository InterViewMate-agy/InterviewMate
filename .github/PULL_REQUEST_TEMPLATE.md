## Summary

<!-- Briefly describe what this PR changes and why. -->

## Type of Change

- [ ] Bug fix
- [ ] New feature or preset
- [ ] Model / Gemini API update
- [ ] Stealth / platform / audio / vision improvement
- [ ] Documentation / website / packaging

## Verification

- [ ] `swift test` passes with 0 warnings and 0 failures
- [ ] `./Scripts/bundle_app.sh release` builds and passes `codesign --verify --deep --strict build/InterviewMate.app`
- [ ] `build/InterviewMate.app/Contents/MacOS/InterviewMate --e2e-interactive-check` passes (18/18)
- [ ] `--stealth-self-check --surface matte` and `--surface frosted` both exit `0` (`allWindowsCompliant: true`, `windowCount: 1`, `nsSharingTypeRaw: 0`)
- [ ] `node --check site/app.js` passes (if `site/` was modified)

## Invariants Checklist

- [ ] Preserves screen-sharing invisibility (`sharingType = .none`, `.transient`, `hasShadow = false`, zero child windows in Interview Mode, zero Menu Bar/Dock icons)
- [ ] Adheres to Gemini 4+ policy (no legacy Gemini 1.x/2.x/3.x or retired `gemini-4-argon`; no `thinkingLevel: "MINIMAL"`)
- [ ] Compatible with GitHub Actions `macos-15` (Xcode 16.4 / Swift 6.1)
- [ ] Contains no secrets, API keys, or personal paths
