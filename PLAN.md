# Teleprompter camera app: plan (native iPhone app, waiting for Banks's OK)

## What it is
A private iPhone app, installed through TestFlight and never published. It films you on the front camera at full quality, shows your script in a tiny box under the camera, follows your voice, and sends each take to Google Drive.

## How it's built
- Written in Swift with SwiftUI, using Apple's own camera framework (AVFoundation) and on-device speech recognition (free, no limit).
- Code lives in a GitHub repo on your account. Codemagic builds it in the cloud, which means no Mac needed, and sends it to TestFlight.
- Scripts are plain text files in that repo. The app downloads them each time it opens, so a new script needs no new app build. The repo is public, so the scripts are public (your choice).

## Screen
- Full-screen camera preview with the text box under the Dynamic Island. Scrolling at a true 120 Hz.
- Box settings: text size (down to very tiny), number of lines (default 3), width (down to the size of the camera pill), height and position, font (4 or 5 choices), text colour, background (solid, see-through, or clear).
- Small red dot and timer while recording.
- All settings saved on the phone.

## Scripts
- Pick a reel, then pick Body or Hook 1 to 10. Each one is its own take.
- The script layout stays the same (KEY TERMS in caps, "--" between cause and effect).
- HOW-TO-ADD-SCRIPT.md gives the main session the exact push steps.

## Voice follow
- Stays on the first line until you say the opening words. Chatting about dinner doesn't move it.
- Then it follows roughly in order and ignores ad-libs.
- It jumps ahead only on strong matches: rare KEY TERMS, several words together. Example: you skip zonulin and start on LPS, and it jumps to LPS.
- You can drag the text with a finger at any time.

## Recording
- Tap to record, with an optional 3 s countdown. Tap to stop.
- In-app choices:
  - resolution (1080p or 4K)
  - fps (24, 30 or 60)
  - HDR on or off
  - codec (HEVC, or ProRes if your phone allows it on the front camera)
- Mirror is a toggle, applied while recording, at no quality cost.
- Files are named like `microglia_body_take2.mov` and `microglia_hook3_take1.mov`.
- After a take you choose Keep or Retake:
  - Keep uploads it to a Drive folder "Reels Raw", which Drive for Desktop syncs to your PC, then deletes the copy on the phone.
  - Retake deletes it.
  - Nothing goes into Photos.
- Colour (brightness, contrast, saturation, warmth) shows live in the preview. The file is left at full quality, and a small settings file uploaded next to each take lets your edit pipeline apply the same colour on the PC.

## Stages (each ends with a test on your phone through TestFlight)
1. Build pipeline and core check: repo, Codemagic, first TestFlight build. Includes the camera at full quality, voice recognition running while recording, and a list of the resolutions, fps and codecs your front camera offers.
2. Prompter screen: the text box, all its settings, 120 Hz scrolling, the Body/Hook picker, and the microglia script loaded from GitHub.
3. Voice follow: the start lock, following along, jumping ahead.
4. Recording and export: the full camera settings, countdown, timer, mirror, Google Drive upload, and the colour settings file.
5. HOW-TO-ADD-SCRIPT.md, then a full run-through on your phone.

## Needs you
- Stage 1: let Codemagic see the new GitHub repo, and confirm your App Store Connect key is set up in Codemagic (I'll guide you). Creating the app entry in App Store Connect may take you one click.
- Stage 4: a free Google Cloud login key so the app can upload to Drive (I'll guide you).
- Nothing paid beyond the Apple membership you already have.
- Later, for the main session (not this one): teach the edit pipeline to read each take's colour settings file.

## Trade-offs
- Each app change means a cloud build of about 10 to 15 minutes, then an update in TestFlight. Script changes need no build.
- TestFlight builds expire after 90 days; you rebuild in one click.
- Testing only happens on your phone, because there's no iPhone simulator on Windows.
