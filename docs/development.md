# Develop Dr Jay

[Back to Dr Jay](../README.md)

## Setup

1. Install Xcode with the iOS 26+ SDK and install XcodeGen if needed:
   `brew install xcodegen`.
2. Generate the Xcode project with your Apple Developer Team ID:

   ```sh
   DEVELOPMENT_TEAM=YOUR_TEAM_ID xcodegen generate
   ```

   `Roastie.xcodeproj` is generated from `project.yml` and intentionally
   gitignored. Regenerate it after adding or removing source files.
3. Open `Roastie.xcodeproj`. The default bundle IDs are
   `dev.jeyanth.roastie` and `dev.jeyanth.roastie.widgets`. Change
   `bundleIdPrefix` and the matching App Group in `project.yml` for another
   developer account, then regenerate the project.
4. Confirm both targets use the same App Group entitlement.
5. Build and run the `Roastie` scheme on a real device with Apple Intelligence
   enabled for the complete experience.

## Validation

Release configuration, privacy resources, and the enrollment/upload checklist
are documented in [TestFlight preparation](TESTFLIGHT.md). The bundled
[privacy policy](../PRIVACY.md) is available offline in Settings → About, alongside
component licenses. Database files and the automatic JSON backup are marked
for backup exclusion without modifying the protected App Group root. Shared
preferences require a separate backup audit before distribution; exported
copies remain under the user's control.

The project includes unit coverage for goal calculation, streaks, check-in
window selection, snapshot migration, backup import, food scoring and exposure
counter boundaries, learned food-memory matching, daily-report weighting, missing-step
handling, Brain Dump safety routing, and Good/Bad/Ugly report boundaries.
Release checks also cover development-profile expiry and bundled policy resources.
Compile the app and test bundle
without executing tests with:

```sh
xcodebuild -project Roastie.xcodeproj -scheme Roastie \
  -configuration Debug -destination 'generic/platform=iOS' build-for-testing
```

## Data and backups

**Settings → Data** exports version 12 JSON. It includes daily sleep and water
logs, food entries and scores, exercise, Presence, explicit exposures, food
corrections, check-in history, and the weather bonus time and selected food
ideas. Import supports older versions; absent features are not guessed, and
streaks are rebuilt from daily logs. Older manual food corrections are
recovered where possible. Current Health step counts, Brain Dump conversations,
generated commentary, and rounded weather coordinates are not in the export.
A copy leaves the app only if you share the exported file.

## Known constraints

- iOS does not run app code when a local notification is delivered. Its text
  therefore uses the latest values from the most recent foreground or Health
  background refresh. Future check-ins and 10 p.m. fallbacks never repeat stale
  metrics as though they belonged to a new day. The seven-day schedule is
  replenished whenever the app refreshes.
- Background processing is opportunistic and acts as a day-rollover backstop;
  foreground refresh remains the primary update path. Health step observer
  delivery is also opportunistic rather than a real-time pedometer feed.
- A free Apple Developer signing profile normally expires after seven days.
  Export a JSON backup before reinstalling if persistent history matters.
  Signing reminders appear only for an actual development profile, not
  TestFlight or App Store installations.
- Default goals are 6–9 hours of sleep and four 750 ml bottles of water; water
  settings are configurable.
