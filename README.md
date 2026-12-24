# FitLog

A personal iPhone app for lifting, runs, volleyball and food, built with SwiftUI and SwiftData.

- Log sets, reps, timed work and notes, with your last three sessions and a suggested weight for each exercise
- Estimate meals from photos (scaled with ARKit), descriptions or barcodes, and correct the evidence behind each number
- Import runs from Strava, steps and weight from Apple Health, and history from a JEFIT export
- See calorie balance, and maintenance calories measured from your own weight trend
- Ask a coach, powered by Claude, that reads your log and suggests changes you can apply or undo

## Build

Open `FitLog.xcodeproj` in Xcode 16.2 or later, set your own team and bundle ID, and run on a device with iOS 18 or later. Logic tests: `cd FitnessCore && swift test`.

Add your Claude API key and Strava API app details in the app's settings. They are stored in the iPhone's Keychain and never belong in this repository.

My own goals and plans live in a private submodule at `App/Resources/Personal`, which you can ignore: a plain `git clone` works, and the app runs without it. To use your own, put `personal.json` (starting goals and body details), `my-plan.json` and `presets.json` (workout plans) in that folder.

## Credits

Exercise names and written steps come from [free-exercise-db](https://github.com/yuhonas/free-exercise-db) (Unlicense). Photos are loaded from that project when you open a guide and are not included here.
