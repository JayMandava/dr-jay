# Dr Jay Privacy Policy

Effective November 9, 2026. Dr Jay is developed by Jeyanth Mandava. This policy covers the iPhone app, its widgets, Live Activities, and optional on-device models.

## Your entries stay local

Dr Jay has no account system, advertising, tracking, or developer-operated analytics service. Sleep and water logs, food descriptions and assessments, exercise entries, alcohol and cigarette entries, Presence entries and optional notes, learned food corrections, check-in messages, and settings are stored on your device. The app and widgets share local storage so logging actions and displayed progress agree.

Presence is optional. Its categories, minutes, dates, and notes persist in history and JSON backups, unlike ephemeral Brain Dump conversations. Presence summaries are descriptive, do not score relationships, and do not affect daily scores or streaks. Presence commentary uses a fixed local Gentle phrase bank; notes are not sent to a model. Entries can be deleted individually from History.

Activity Map saves a snapshot of day-level goal progress and its interpretation on this device. The on-device model receives group-level goal statistics, without individual day records or free-text logs. The saved map is excluded from backups and cleared by Reset App Data.

The Activity Map deep dive sends the selected on-device Insights model aggregate counts and observations across goals, activity, food, Presence, logged alcohol and cigarette entries, streaks, and device readings. It uses counts of completed checklist actions and Food Ideas followed. Free-text logs and notes are excluded. The generated report stays in the Activity Map view and is absent from exported backups.

Advanced Analysis compares recorded goal progress with daily wearable patterns on this device. The selected on-device models can rank calculated observations and approved checklist actions using goal summaries and paired statistics. Optional place notes in Patterns are entered by you, stored on this device, and excluded from model inputs and exported backups. The optional Improvement Checklist saves model-ranked actions and checkmarks locally, outside exported backups. Optional wearable pattern notifications follow an on-device model review of repeated differences from readings at similar times. Lock-screen notifications contain a generic message. Reset App Data clears the saved checklist and advanced preferences.

Your entries are not uploaded to the developer or sent to a remote AI service. Apple Foundation Models and the optional Gemma model process text on your device. Generated daily-report and insights commentary is not saved; sleep, water, and food feedback associated with logged entries may be saved in history.

When you choose Take Photo in Log Food, Dr Jay requests camera access and uses an on-device model to suggest a description. Dr Jay holds the photo in memory during recognition. The photo is not saved to the app, Photos, or backups. The description you confirm is saved with your food log.

## Apple Health

With your permission, Dr Jay reads sleep and step totals from Apple Health. It does not write to Apple Health. Sleep information used in your daily record can be stored locally and included in a JSON export. Step totals are used for today's progress and daily report. Insights reads up to 60 completed days of step totals to show the 7- and 30-day windows and their comparison periods. Dr Jay does not copy these totals to its history or exports.

The optional Galaxy Fit3 connection reads heart rate and stored readings directly over Bluetooth. Dr Jay remembers your on/off preference and the selected band’s Bluetooth identifier so it can reconnect. Daily History and JSON exports keep synced step counts, one heart rate and one blood oxygen reading per half-hour when available, and up to one stress reading each morning, afternoon, and night. If you enable band water logging, they also keep the number of glasses synced each day. Every two glasses count as one bottle on the day they were recorded. Imported sleep and workouts remain in the regular daily log and JSON backup when their imports are enabled. Workout summaries can include duration, distance, calories, and average heart rate.

The wearable sync cache keeps up to seven days of recent readings and a limited set of undecoded batches. Dr Jay excludes the sync cache from backups. The first live heart-rate reading received in a half-hour can fill its slot, and a later stored reading can update it. Turning the connection off disconnects Dr Jay. Reset App Data erases local wearable history.

You can stop sleep syncing in Settings. To revoke Health permissions, use the Health app's access controls for Dr Jay. Turning off access does not delete previously saved sleep entries; use Reset App Data to erase them. Dr Jay is an accountability and wellbeing tool, not medical care, diagnosis, or treatment.

## Optional Location for Food Ideas

Location is off by default. Food Ideas uses logged meals and wellness history on the device through your selected Insights model, with or without Location. Enabling it does not request location or contact a weather service. With Location on, tapping Food Ideas on Today requests foreground location permission and sends coordinates rounded to 0.1 degree (roughly a neighborhood or wider area) directly to Open-Meteo over HTTPS. Open-Meteo also receives ordinary connection information such as your IP address. No health logs, food text, notes, or identifiers from Dr Jay are included. The app matches the same rounded coordinates to a broad region and summarizes the returned conditions into a short list of possible foods. The list is optional context for the on-device model and stays on the device. Weather data by [Open-Meteo](https://open-meteo.com/) is provided under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). See [Open-Meteo's privacy policy](https://open-meteo.com/en/terms#privacy).

The app does not track background location. Coordinates and weather are kept only in memory; the app uses an ephemeral network session without a disk cache. Weather expires after 30 minutes. Turning the feature off cancels pending requests and clears its in-memory weather, but cannot undo requests already sent. iOS location permission remains under your control in Settings. The weather provider handles received requests under its own policy.

Food Ideas are general wellness suggestions. They do not alter goals, core scores, verdicts, or streaks. With Location on, reaching your water goal after opening Food Ideas can earn a separate +1. Checking off any food idea earns one Food Ideas bonus point per day. Food Ideas saves the latest set on the device so you can reopen it. This set is excluded from backups. The water bonus time and ideas you mark as followed are also saved in the daily log and JSON backups. Turning Location off keeps Food Ideas and previously earned bonuses available. Reset App Data removes them with the rest of your logs.

## Suggestion feedback

Food Ideas and the Improvement Checklist record which suggestions you saw, your ratings, and check-offs or reversals. Dr Jay uses recent feedback on your device to personalize suggested actions and show follow-through patterns. These patterns describe reported actions and preferences. Feedback is included in Dr Jay’s JSON export and restored on import. You can clear the learning history in Advanced Analysis settings.

## Brain Dump

Brain Dump messages and responses exist only in memory for the open conversation. Closing the pane discards them. They are not saved to history, logged by Dr Jay, exported, or used to train a model. The pane obscures its contents when the app becomes inactive. This is not a guarantee against screenshots you take or records created outside the app.

Hidden alcohol and cigarette logging is separate from the temporary conversation. Entries explicitly saved there persist in daily logs and JSON backups and affect daily scores and report/notification commentary. They can be corrected or deleted from that hidden ledger by selecting the day. The ledger uses fixed local feedback and does not send these entries to a model.

## Downloads and external links

If you choose to download Gemma E2B or E4B, Dr Jay gets the model from Hugging Face and its delivery providers. Experimental MedGemma is available after accepting Google’s terms on Hugging Face. You can import the file from Files or enter a read token to authorize an in-app download. Dr Jay sends the token only to Hugging Face for authorization and doesn’t store it. Download requests transmit ordinary connection information, such as your IP address and requested file. They don’t include your health records or Brain Dump text. Downloaded models, temporary download files, and local model caches are stored separately from your entries and excluded from device backups where controlled by the app.

Opening the public policy, source repository, or other external links connects to the relevant website under that site's privacy practices. No personal entries are attached to those links.

## Backups and deletion

Dr Jay maintains a local JSON backup of logged history and learned food corrections. It is not encrypted by the app. Dr Jay marks its database files and automatic JSON backup for exclusion from system backups. If iOS rejects a database file's metadata update, Dr Jay logs the failure without blocking access to your entries. The app does not provide cloud sync. Shared preferences, including the current widget snapshot and learned food corrections, may be included in system backups according to your device settings; this policy does not promise that every copy of app data is excluded.

A backup leaves the app only when you explicitly export or share it. If you save that export to iCloud Drive or another provider, that provider handles your copy. Protect exported files because they contain personal information. Brain Dump conversations, historical step totals read from Apple Health, model files, and generated report or insights commentary are not included in the JSON backup.

Settings → Reset App Data deletes Dr Jay's stored history, learned corrections, settings, automatic JSON backup, and optional Gemma installation. This does not erase Apple Health's records or backup files you previously exported. Delete those exported copies separately wherever you saved them.

## Notifications and diagnostics

Notifications, widgets, and Live Activities can display your progress or commentary outside the app. Manage notification previews and Lock Screen visibility in iOS Settings if you prefer to keep them private. Dr Jay keeps local operational error logs; it does not intentionally log personal entry text, and error details are marked private.

Apple may collect diagnostics according to your device settings. TestFlight also provides Apple and the developer with beta crash reports and feedback under Apple's TestFlight privacy terms. Feedback, screenshots, and emails you send may contain personal data, so avoid including sensitive entries. Brain Dump is not a feedback collection channel.

## Contact and changes

For privacy questions, contact the developer through the [Dr Jay repository](https://github.com/JayMandava/dr-jay). Do not post health information or Brain Dump text in public issues. A direct privacy contact will be added before external beta distribution. Future policy changes will update the effective date and the policy bundled with the app.
