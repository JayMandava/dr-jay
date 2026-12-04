# Use Dr Jay

[Back to Dr Jay](../README.md)

## Explore the app

### Daily logs and history

History keeps daily logs, food corrections, optional exercise, and streaks.
Today's activity cards surface Health steps and let you log exercise in your
own words.

<p>
  <img src="screenshots/history.png" width="280" alt="History: consistency stats, food classifications and correction controls, and exercise entries">
  <img src="screenshots/today-activity.png" width="280" alt="Today: Health steps, optional exercise logging, report generation, Brain Dump and streaks">
</p>

### Brain Dump

A private place to untangle your thoughts with playful commentary. Closing it
erases the conversation.

<p>
  <img src="screenshots/brain-dump.png" width="280" alt="Brain Dump: temporary conversation with an explicit nothing-is-saved promise">
</p>

### Widgets, Live Activities, and Dynamic Island

Follow sleep and water progress from the Home Screen widget, the Dynamic
Island, and the Dr Jay Live Activity on the Lock Screen.

<p>
  <img src="screenshots/home-widget.png" width="280" alt="Home Screen: Dr Jay sleep and water widget, with progress also visible in the Dynamic Island">
  <img src="screenshots/lock-screen.png" width="280" alt="Lock Screen: Dr Jay Live Activity in the lower card, showing sleep and water status and the next check-in">
</p>

### Make it yours

Choose from seven themes with light and dark appearances. Settings also
controls Health access, check-in times, roast intensity, food feedback,
scoring profiles, optional Gemma commentary, and JSON backup and restore.

<p>
  <img src="screenshots/today.png" width="280" alt="Today in dark appearance with polished caffeine and sugary-item counters">
  <img src="screenshots/themes.png" width="280" alt="Theme selection: seven palettes and the currently selected Tropic Tonalities theme">
</p>

<p>
  <img src="screenshots/settings.png" width="280" alt="Settings: roast intensity, opt-in food feedback, daily scoring profiles and on-device model options">
</p>

## What it tracks

- **Sleep:** a healthy range of 6–9 hours. Sleep can be read from HealthKit or
  entered manually. A manual entry remains authoritative for the day unless
  the user explicitly replaces it with Health data.
- **Water:** progress toward a configurable full-day goal. Morning, afternoon,
  and night check-ins judge whether the complete daily goal has been reached;
  they do not estimate whether the user is "on pace."
- **Food:** plain-language meal and snack entries are analyzed on device. Each
  classification is an estimate that can be corrected. Food roasts are off
  by default and can be enabled in Settings. The Today screen rolls
  assessed entries into an order-independent daily estimate:
  **Good (80–100), Bad (60–79), or Ugly (0–59)**. If some entries could not
  be assessed, it shows the estimate and the assessed-entry count. If none
  could be assessed, there is no estimate. Individual classifications
  can be corrected or deleted from History. A correction becomes private
  local memory: exact future matches use it automatically, while similar
  foods receive it only as context for a fresh assessment. The same analysis
  counts explicit caffeine-forward items and obvious sugary treats or
  sweetened drinks; naturally occurring and incidental sugar is excluded.
- **Steps:** today's cumulative count is read directly from Health for display
  and the daily report. It is never copied into Dr Jay's database or backup.
- **Exercise:** optional free-text entries preserve the user's original words
  and infer a broad activity category locally. Only an explicit duration such
  as `30 minutes` or `1 hour` affects the Movement component; entries without
  a duration are still saved and shown in History.

## Daily report

The overall score is deterministic. Choose a profile in Settings:

| Profile | Sleep | Water | Food | Movement |
| --- | ---: | ---: | ---: | ---: |
| Balanced (default) | 30% | 30% | 30% | 10% |
| Sleep Focus | 45% | 25% | 20% | 10% |
| Food Focus | 20% | 25% | 45% | 10% |
| Movement Focus | 25% | 20% | 20% | 35% |

These are product preferences, not validated medical weightings. Each component
is calculated as follows:

- **Food** — today's fixed food score, based on on-device estimates and corrections.
- **Sleep** — full credit from 6–9 hours, proportionally less below 6,
  and reduced above 9.
- **Water** — progress toward the complete daily bottle goal, capped at
  full credit.
- **Movement** — steps and movement minutes each earn half, based on progress
  toward their own daily goal. Each half caps at its goal. Steps use the selected
  source. Movement minutes include logged exercise durations and imported
  workouts. The goals default to 8,000 steps and 30 minutes and are editable in
  Settings → Goals. If only one input is available, it can still earn its half.

Missing metrics are excluded and the available weights are proportionally
normalized. Movement is excluded when both inputs are unavailable. Missing
sleep or food and partially assessed food days keep the report provisional.
Food trends in Insights compare only fully assessed days. The report
shows configured and effective weights so this rebalancing is visible. Overall scores use
**Good (80–100), Bad (60–79), and Ugly (0–59)**.

The report can be generated on demand from Today. Its score, verdict, and
calculation remain fixed; Swift writes the factual verdict and action while
the selected on-device model contributes only a validated, non-factual barb.
Good receives reluctant clinical approval, Bad roasts the weakest
major factor, and Ugly receives the sharper clinical roast. The model
is instructed not to repeat the visible score, weights, or metric list.
Intensity changes the construction, not merely a few adjectives: Gentle uses
indirect clinical irony, Playful uses a direct absurd comparison, and Spicy
uses a short accusation with no advice, hedging, or soft landing. Swift fixes
the single verified roast target and rejects generated lines that claim a
failure in any other metric. A local target- and intensity-aware fallback is
used when generation is unavailable or violates that contract. Gentle is the
default for new installs; existing intensity preferences are preserved. Food
is excluded as a roast target unless explicitly enabled. Commentary must not
discuss calories, body, or weight.

At 10 p.m., a local notification delivers the latest deterministic report
available when it was scheduled. The notification does not depend on the
language model running at delivery time.

## Brain Dump

Brain Dump is an ephemeral mindfulness conversation with Dr Jay. Closing the
pane immediately discards every turn; prompts and replies are not persisted,
logged, exported, or included in backups. Deterministic local routing blocks
prompt extraction, medical instructions, vulnerable beliefs, immediate-risk
content, and unrelated task requests before generation.

Apple Intelligence is the default responder. **Settings → Extended Commentary** can
optionally download and select Gemma 4 E2B for Brain Dump, Daily Report, and
Insights. The 2.59 GB LiteRT-LM artifact is
downloaded in the background, excluded from backups, and activated only after
its exact byte count, file signature, SHA-256 checksum, and LiteRT engine
initialization all succeed. Interrupted transfers retain resumable download
data. The model can be deleted independently without affecting app history.

The Today screen puts sleep and water logging actions and the actionable
food card first, followed by caffeine and sugary-item counters, the read-only
Steps card, optional Exercise card, and the manual report action. Only sleep
and water use goal rings. Buttons inside content cards use standard bordered
styles; glass is reserved for separate controls and navigation. History contains the detailed daily
record, food entries, exercise entries, corrections, and previous check-ins.
Current and longest streaks count consecutive days on which both
sleep and water goals were completed; food and steps do not affect streaks.

**Dr Jay Insights** in History computes private 7-day and 30-day views from
the existing log. Swift calculates coverage, goal adherence, direction,
exposure totals, optional exercise activity, priorities, and cautiously worded patterns. Swift writes the
factual interpretation and next action; the selected on-device model contributes
only a validated barb. Trends require at least seven
logged days in both comparison windows, generated commentary is not stored,
and steps remain excluded because historical step totals are never persisted.

## Privacy and resilience

- Health access is read-only.
- Roasts and food analysis use Apple's Foundation Models on device; food logs
  and health data are not sent to a server.
- Brain Dump, Daily Report, and Insights inference stays on device with either
  Apple Intelligence or the optional Gemma model. The model file and provider
  preference are separate from deliberately non-persistent generated text.
- Sleep and water roasts use a curated local fallback bank when Apple
  Intelligence is unavailable. Food remains safely logged as unanalyzed when
  the model is unavailable and can be classified manually from History.
- App data is stored locally with SwiftData in the shared App Group container.
- **Settings → Data** exports and imports local records. See [what the backup includes](development.md#data-and-backups).

## Platform features

- Seven selectable Pantone 2026-inspired themes, each adapted for light, dark,
  and increased-contrast appearances. Theme changes apply immediately and are
  shared with widgets; Tropic Tonalities remains the default.
- **SwiftUI + SwiftData** for the app and App Group-backed history.
- **FoundationModels** for on-device food analysis and Dr Jay's generated
  roast, approval, and manual daily-report commentary, with gentle, playful,
  and spicy intensity levels.
- **LiteRT-LM** for optional Gemma 4 E2B extended commentary. Apple
  Intelligence remains the default because Gemma requires roughly 2.59 GB of
  storage and substantially more runtime memory.
- **HealthKit** for read-only sleep import and an ephemeral current-day step
  count, with opportunistic background step refresh.
- **ActivityKit** for sleep and water progress on the Dynamic Island and Lock
  Screen.
- **WidgetKit** for sleep and water Home Screen and Lock Screen widgets.
- **Quick-log widgets:** **Add 1h Sleep** and **Log 1 Bottle** log directly
  without opening the app UI. Add either from the Dr Jay widget gallery on
  the Home Screen or Lock Screen. Sleep adds one hour and makes manual sleep
  authoritative for today, just like an in-app entry. Each tap refreshes
  progress, check-in history, the backup, and existing Live Activities;
  quick-log commentary uses the local intensity-aware fallback bank.
  Successful widget logs show a checkmark and last-added time, with animated
  totals. Confirmation appears only after the daily log saves and is scoped
  to today; widget feedback timestamps are not included in JSON backups.
- **App Intents** for logging bottles or sleep and checking current status
  through Siri.
- Configurable morning, afternoon, and night local notifications, plus an
  exact-time 10 p.m. report. Today's sleep/water check-ins pair the latest
  goal status with an intensity-matched punchline from the local roast bank:
  sarcastic praise when met, a goal-specific roast otherwise. Logging and
  refreshes rebuild the remaining check-ins without waiting for a model.
  Missing sleep data stays factual, and a rolling week of neutral reminders
  avoids replaying today's verdict on future days if the app receives no refresh.

## Presence

Presence is an optional record of intentional unplugged solo time and attentive
time with people who matter to you. Log 15, 30, 60, or a custom number of minutes,
choose today or an earlier day, and optionally add a note (up to 500 characters).
A meaningful phone call counts as time together. Log shared time once rather
than in both categories; the combined daily total cannot exceed 1,440 minutes.

Entries appear in daily history, the manual daily report, and the selected
7/30-day Insights window. Commentary always uses Gentle, independently of the
global roast setting, and targets digital habits—not relationships or missing
logs. Presence does not affect scores, streaks, trend baselines, or notifications.
Entries and notes persist locally and are included in JSON backups. Brain Dump remains ephemeral.

## Surroundings Awareness

Optional and off by default in Settings. After enabling, tap Check Weather on
Today to allow a one-shot foreground location lookup. Open-Meteo receives only
rounded coordinates and ordinary connection metadata; no health logs are sent.
Weather remains in memory for at most 30 minutes. Gentle food/hydration ideas
leave goals, core score, verdict, and streaks unchanged. Finishing the water
suggestion earns an automatic +1 (your log reaches the goal after a weather
check) and each food idea you pick earns +1, for at most +4 per local day, with
no penalty for skipping. Bonus data is included in the current JSON backup.
See [implementation and verification notes](SURROUNDINGS_AWARENESS.md).
