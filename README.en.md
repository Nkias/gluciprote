# Gluciprote

[![CI](https://github.com/Nkias/gluciprote/actions/workflows/ci.yml/badge.svg)](https://github.com/Nkias/gluciprote/actions/workflows/ci.yml)

An iOS app for people with diabetes who want to count carbohydrates and protein without weighing everything
by hand. You build it yourself. It is based on [Loop](https://loopkit.github.io/loopdocs/) and works with a
FreeStyle Libre sensor and a Medtrum pump.

*[Version française](README.md)*

**Full project story** (in French): why I built it, how it works explained simply, its features and its
results, at [cheu.myspheremedia.com/gluciprote](https://cheu.myspheremedia.com/gluciprote/).

> ## ⚠️ Medical disclaimer: read this first
>
> **Gluciprote is experimental, personal software.** It is **not certified as a medical device**, it has not
> been validated by any authority, and it is provided **without any warranty**. It can be wrong, crash, or
> suggest incorrect insulin doses. It can control a real insulin pump: a mistake can cause severe
> hypoglycemia or hyperglycemia.
>
> - Everyone builds and uses it **at their own risk**, with the advice of their diabetes care team.
> - Meal estimates (photo, search, AI) are **approximate**: check every value.
> - An AI can be wrong. It explains and suggests; it never replaces your care team.
> - Always keep a way to measure and correct without the app (pen, glucose meter).
> - Before installing or updating, read the usage warnings and known limits of the release in the
>   [changelog](CHANGELOG.md) (in French). Version 1.5.0 changes insulin calculation and delivery rules.
> - **We do not distribute any compiled app**: no App Store, no public TestFlight. This repository contains
>   source code only.

## Loop safeguards

- **Semi-closed loop (default mode)**: Loop's automatic bolus (`AutomaticBolus.allowed`) stays closed. Every bolus
  dose, including a meal dose, is **proposed** and then **confirmed by the person**. The "Je vais manger" button of
  a notification opens the app and proposes the dose: it does not send it on its own.
- **Closed loop (since 1.2.0, switched on by the person with Face ID)**: Gluciprote sends corrections and meal
  doses on its own, under locks no setting can bypass (dose caps, recent data, no automatic insulin from midnight
  to 6 a.m.). Every delivery is notified and logged.
- Loop can still adjust **basal** (temporary basals, reductions and suspensions). Automatic basal increases are
  forbidden at night, from midnight to 6 am.
- **Frozen algorithm settings (since 1.5.0)**: the evening review suggests a change, the person applies it with Face ID,
  one change per 7-day period at most. Read the known limits of the release first.
- Changing the loop mode or the algorithm that drives the pump requires Face ID whenever the chosen mode is
  not open loop, even during a sensor failure.
- These rules live in `LoopV4Kit` and in the patches under `gluciprote/patches/`. Read them before relying on them.

## What it does

- **Count carbohydrates and protein** in a meal: food database (Ciqual table, Open Food Facts), recipes,
  plate photo analyzed by an AI, web search for a dish you cannot find.
- **Predict glucose** after a meal and understand what happened (meal coach).
- **A loop with Loop**: semi-closed (Gluciprote prepares, the person confirms) or, since 1.2.0, closed
  (Gluciprote delivers on its own, under locks).
- **A Libre sensor** (through LibreLinkUp) and **a Medtrum pump** (thanks to
  [MedtrumKit](https://github.com/jbr7rr/MedtrumKit)).
- **Boluses in two parts ("duo") or over a period ("carré")** from the meal screen, with Face ID.
- **A dashboard**: carbohydrates covered by active insulin, carbohydrates still active, forecast.
- **An alert messages page** that gathers every message from the app.
- **Follow-up over 14, 30 and 90 days**, with data quality, an incident log and lab results.
- **Reports for your medical team**: charts, PDF, text written by an AI.
- **Optional**: sleep apnea tracking with myAir (ResMed), see below.

## Choose your AI: a Claude key or an OpenAI key

AI features (plate photo, web search, coach, analyses, medical report) use **your own API key**, and you pay
for your own usage. No Gluciprote server is involved.

1. Create a key with the provider of your choice: [console.anthropic.com](https://console.anthropic.com)
   (Claude, key starting with `sk-ant-api…`) or [platform.openai.com](https://platform.openai.com) (OpenAI,
   key starting with `sk-…`).
2. In the app: **Configuration › Intelligence artificielle**. Pick the provider, paste the key and tap
   **Tester la clé** (the test costs nothing).
3. Pick the model level: "Précis" (accurate) or "Rapide" (fast).

**Evening review**: as soon as a key is saved, a summary of the day (glucose, meals, insulin, loop decisions and your
first name if set) is sent automatically to the provider of that key, once a day after 10 pm. Without a saved key,
nothing is sent.

**A Claude, ChatGPT or Codex subscription does not include an API key.** The API is billed separately, by
usage, on the provider's developer account. The key is stored in the **iOS Keychain** and is never written to
the code or to regular backups.

## Install: two ways

### A. With a Mac and Xcode (a free Apple ID works)

You need a Mac, a recent Xcode (the project was built with Xcode 26.6), an iPhone and an Apple ID. With a
**free** Apple ID the app expires after **7 days** and must be reinstalled from Xcode every week. A paid
developer account (99 USD per year) extends this to one year.

1. Get the code with its submodules:
   ```
   git clone --recurse-submodules https://github.com/Nkias/gluciprote.git
   cd gluciprot
   ```
2. Apply Gluciprote's changes to Loop (once):
   ```
   ./gluciprote/appliquer-patchs.sh
   ```
3. Open `LoopConfigOverride.xcconfig` and put your **Team ID** after `LOOP_DEVELOPMENT_TEAM =`. You can find
   it in Xcode under **Settings › Accounts** ("Personal Team" for a free account).
4. Open `LoopWorkspace.xcworkspace` in Xcode, choose the **LoopWorkspace** scheme and your iPhone, then run.
5. On the iPhone: **Settings › General › VPN & Device Management**, trust your profile.

For the Xcode details, Loop's guide remains the reference:
[LoopDocs, build with Xcode](https://loopkit.github.io/loopdocs/build/overview/).

### B. From your browser, without a Mac (GitHub Actions and TestFlight)

Like LoopDocs' "Browser Build", GitHub builds the app and delivers it to **your own** personal TestFlight. You
need a **paid Apple Developer account** (99 USD per year) and a GitHub account.

1. **Fork** this repository to your GitHub account.
2. Follow [`fastlane/testflight.md`](fastlane/testflight.md) (or
   [LoopDocs, Browser Build](https://loopkit.github.io/loopdocs/gh-actions/gh-overview/)) to create your six
   secrets: `TEAMID`, `FASTLANE_ISSUER_ID`, `FASTLANE_KEY_ID`, `FASTLANE_KEY`, `GH_PAT` and `MATCH_PASSWORD`.
3. In the **Actions** tab of your fork, run in order: **Validate Secrets**, **Add Identifiers**,
   **Create Certificates**, then **Build Loop**.
4. When the build is done, the app appears in **TestFlight** on your iPhone.

The workflow automatically applies Gluciprote's patches (`gluciprote/patches/`) before building. **This route
has been prepared but not yet verified end to end**: if it fails for you, open an issue with the log of the
failing step.

## Connect myAir (optional, unofficial)

Gluciprote can read your sleep apnea therapy nights from **myAir** (ResMed) to compare them with your glucose.
**This access is unofficial**: it imitates the myAir app's sign-in, ResMed may change or block it at any time,
and using it is subject to your terms of service with ResMed. It is entirely optional: everything else works
without it.

In **Configuration › Apnée du sommeil (myAir)**, enter **your own** myAir credentials. They stay in your
iPhone's Keychain. Nothing is pre-filled.

Signing in also needs three **technical settings** of the myAir web app (authorization server, client ID,
API key) that Gluciprote **does not provide**: they belong to ResMed. You enter them once under
**Réglages techniques**. Community projects (for example the Home Assistant integration for myAir) document
where to find them. Without them, myAir stays off and the rest of the app works.

## Repository layout

| Folder | Content |
|---|---|
| `GlucoprotKit/` | The app: meals, foods, forecast, reports, AI |
| `LoopV4Kit/` | Loop algorithms and safety checks, with their tests |
| `gluciprote/` | Patches for Loop, scripts, archive reader, oref0 test bench, ghost report |
| `fastlane/`, `.github/` | Browser build |

## Contributing, security, license

- Contributing: see [`CONTRIBUTING.md`](CONTRIBUTING.md).
- Reporting a vulnerability: see [`SECURITY.md`](SECURITY.md).
- MIT license; credits for Loop, LoopKit, MedtrumKit, Ciqual and the other components: see
  [`LICENSE`](LICENSE) and [`NOTICE.md`](NOTICE.md).

Gluciprote is maintained by André YANG and Caroline YANG.
