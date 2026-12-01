# Ember

A private, on-device roleplay chat app for iPhone. It shows on the home screen as **Calculator** with a calculator icon. It runs GGUF models with llama.cpp (Metal GPU), imports SillyTavern/Chub character cards, and has Chai-style and Janitor-style reply presets with no limits on reply length or settings.

## Features

- **Calculator lock.** The app opens as a working calculator. Type the code (default `2221`) and press **=** to open the chats. It locks again when you leave the app, the app switcher only shows the calculator, and you can change or turn off the code in Settings.
- **Uncensored models, one tap.** The Models tab installs uncensored builds (Lumimaid 8B, Mag-Mell 12B Uncensored, Stheno 8B Abliterated, Hermes 3 3B Abliterated) and configures them.
- **Runs fully on the phone.** Load any `.gguf` model: download it in the app, import it from Files, or drop it into *Files › On My iPhone › Ember*.
- **Character cards.** Import PNG (v1/v2/v3 `chara`/`ccv3` chunks) or JSON cards, including greetings, alternate greetings, example messages, system prompt, post-history instructions and lorebooks.
- **Chai-style chat.** Texting-style bubbles, *actions* in italics, swipe left/right through rerolls, edit/delete/continue any message. Sending an empty message makes the character keep talking.
- **Style presets.** "Chai (short texting)" and "Janitor (long roleplay)" are built in; edit them or add your own (system prompt, author's note, reply length, temperature).
- **Per-chat author's note**, sent right before every reply (small models follow this best).
- **Full sampling control.** Min-P, Top-P, Top-K, repetition penalty, DRY (stops repeated closing lines), context size up to 32k, chat template override, GPU toggle.
- **Stop strings.** The reply is cut before any phrase you list (e.g. `What do you say`). Lines that start your turn (`YourName:`) and template junk (`<|eot_id|>`, `<|im_end|>`) are always stopped.
- **Fast rerolls.** The app reuses the model's memory of the unchanged part of the chat, so it doesn't re-read everything each time.

## Build it without a Mac (GitHub Actions)

1. Create a new GitHub repository (it can be private) and push this folder to the `main` branch.
2. GitHub Actions runs **Build iPhone app** automatically. It downloads llama.cpp `b12774`, generates the Xcode project with XcodeGen, and builds an unsigned `Calculator.ipa` on a macOS runner (about 5–10 minutes).
3. When it finishes, the IPA is in the repo's **Releases › latest** (easy to open on your phone) and in the run's **Artifacts**.

If the build fails, open the failed run: the **Errors** group lists the compiler errors, and `build.log` is attached as an artifact.

## Install on your iPhone

Sign `Calculator.ipa` with your own certificate (.p12 + .mobileprovision) in your signing app, or use one of these:

- **SideStore** (best if you're mostly on your phone): needs a computer (Windows, Linux or Mac) once to set up, then installs and refreshes apps from the iPhone itself. Open `Calculator.ipa` from Releases and share it to SideStore.
- **Sideloadly** or **AltStore** (Windows or Mac): plug in the iPhone and install `Calculator.ipa`.

Then on the iPhone:

1. Turn on **Settings › Privacy & Security › Developer Mode** and restart.
2. With a free Apple ID, the app works for **7 days** and then needs a refresh (SideStore/AltStore can do it automatically). A paid Apple Developer account ($99/yr) lasts a year.

## First run

1. **Models tab:** tap **Install** on a model (Lumimaid 8B feels closest to Chai) and keep the app open until it finishes. When it's done the app switches to it and sets up Chai-style replies and the right chat template automatically.
2. **Chats tab:** tap **+ › Import card from Files** and tap a PNG or JSON card saved from Chub. The chat opens right away. **Import card from Photos** also works if the PNG was saved to Photos with its data intact.
3. Open the chat and say hi. The first message after launching loads the model (10–30 seconds).

## Tips

- If the model keeps ending with the same line, add it to **Settings › Stop strings** and raise **DRY strength**.
- If replies show `<|eot_id|>`, `assistant`, or the bot talks as you, set **Settings › Chat template** to **Llama 3** (Stheno, Lumimaid) or **ChatML** (Mag-Mell, Lyra, Hermes).
- If a model crashes on load, it's too big for the memory iOS gives one app: use an 8B, or a smaller quant (Q3_K_M).
- 4096–8192 context is the sweet spot on a phone. Bigger context is slower and uses more memory.

## Fonts

Bundled fonts are open source: Adwaita Sans (GNOME, SIL OFL), Nunito, Quicksand, Lexend, Fredoka and Outfit (SIL OFL, via Google Fonts). They're converted to static Regular/Bold/Italic files; licenses are in `Ember/Fonts/Licenses`.

## Project layout

```
project.yml                  XcodeGen project (the .xcodeproj is generated in CI)
.github/workflows/build.yml  Builds the unsigned IPA
Ember/App                    App entry and tabs
Ember/Engine                 llama.cpp wrapper, prompt building, generation
Ember/Import                 Character card reader
Ember/Models                 Data types, saving, model files and downloads
Ember/Views                  SwiftUI screens
```

To build on a Mac instead: download `llama-b12774-xcframework.zip` from the llama.cpp releases, put `llama.xcframework` in `Frameworks/`, run `xcodegen generate`, open `Ember.xcodeproj`, choose your team under Signing, and run on your iPhone.
