# Easy2See

Easy2See is an independent fork of [MentraOS](https://github.com/Mentra-Community/MentraOS) for live captions, translation, and hands-free prompting on supported display glasses. Captions and translation also have a phone interface.

## Features

- **Captions:** display speech as text and select the languages to recognize.
- **Translation:** display translated text. Local processing and cloud translation have different privacy implications: enabling a cloud provider sends its input to that provider. Do not embed provider credentials in source, fixtures, or distributed app bundles.
- **Teleprompter:** import a script and follow it while speaking. Supply presentation content separately from the program.
- **Recorder:** record audio and export a WAV file.
- **Easy2Say:** review conversations and use on-device AI cues on supported devices.

## Source and support

For an account-free mobile build, build the miniapp SDK (`bun run build` in `mobile/modules/miniapp`), then run `bun run prepare:easy2see` in `mobile/`. This packages the five miniapps from source for Metro. Build the mobile app with `EASY2SEE=1`. Generated ZIPs and the variant's Metro catalog are local build products and do not belong in Git.

The mobile app lives in `mobile/`, the miniapps in `miniapps/`, and the product website in `cloud-v2/websites/easy2see/`. Read [AGENTS.md](AGENTS.md) for repository and build guidance. For support, visit [easy2see.app/support](https://easy2see.app/support/). Please do not attach recordings, transcripts, or credentials to public reports.

This fork tracks the MentraOS `dev` branch. Mentra Labs and the MentraOS contributors created the upstream platform; this independent fork is not affiliated with or endorsed by Mentra Labs. See [LICENSE](LICENSE) for the Apache 2.0 license.
