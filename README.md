# VoiceMate starter project

A Flutter starter shell for the bilingual Amharic-English Telegram accessibility project.

## Important status

This is **Phase 1 scaffolding**, not a completed Telegram client. The home screen and language switch are implemented. The microphone button is deliberately marked as not connected. `MockTelegramClient` is a development placeholder and does not access real contacts or send messages.

## Prerequisites

- Flutter SDK (stable)
- Android Studio with Android SDK, or VS Code with Flutter/Dart extensions
- Android phone or emulator for testing
- Git

## Run

```bash
flutter doctor
flutter pub get
flutter run
```

If Android licenses are pending:

```bash
flutter doctor --android-licenses
```

## Project structure

```text
lib/
  app.dart
  main.dart
  core/localization/app_language.dart
  features/home/home_screen.dart
  features/commands/domain/voice_command.dart
  features/telegram/domain/telegram_client.dart
  features/telegram/data/mock_telegram_client.dart
```

## Implementation roadmap

1. **Foundation (this starter):** Flutter shell, Amharic-first UI, language switch, accessible large controls.
2. **Speech proof of concept:** record audio; benchmark Google Cloud STT `am-ET` and English; retain transcription for user correction.
3. **Bilingual AI parser:** Gemini returns a constrained `VoiceCommand` JSON object. The model must never call TDLib directly.
4. **Amharic TTS:** benchmark Google Cloud TTS / Gemini TTS Amharic against native-device options; add stop/repeat/slow controls.
5. **TDLib proof of concept:** register Telegram app credentials at https://my.telegram.org; build and integrate TDLib for Android; authenticate a test account; retrieve chats and contacts.
6. **Safe messaging:** resolve recipients by Telegram numeric ID; ask user to disambiguate duplicates; read exact recipient and message aloud; require explicit confirmation; send; report only the actual TDLib result.
7. **Reading and context:** unread/latest messages, reply context, next/repeat/skip/stop, short-lived conversation state.
8. **Notifications and camera:** permissions, privacy defaults, explicit camera activation.
9. **Security and evaluation:** secure session storage, no secrets in logs, consent for cloud AI, Amharic/English/mixed-language test corpus, TalkBack tests, poor-network tests.

## Architecture rules

- TDLib, not Telegram Bot API, is the intended integration for the user's own Telegram account.
- Keep the TDLib session and Telegram account state on the device where practical.
- Keep AI interpretation separate from command execution.
- Validate every model output against an allow-listed schema in Dart.
- Never expose a Gemini API key inside the mobile application. Put AI calls behind a secured backend or an appropriately secured Google Cloud service.
- Do not send full Telegram histories to an AI service. Minimize data and obtain informed consent before any cloud processing of message content.
- Do not send or delete anything until the user explicitly confirms.
- Review Telegram API Terms before release, especially restrictions on processing Telegram data with AI/ML.

## Next integration packages (add only when their phase begins)

- Speech input: evaluate `speech_to_text` / recorded-audio upload to a backend using Google Cloud Speech-to-Text.
- Audio recording/playback: evaluate `record` and `just_audio`.
- Secure local storage: `flutter_secure_storage`.
- Permissions: `permission_handler`.
- TDLib: native Android TDLib integration through Kotlin/JNI or a maintained, verified Flutter bridge. Prove this independently before choosing a wrapper.

## Telegram references

- https://core.telegram.org/tdlib
- https://core.telegram.org/tdlib/getting-started
- https://core.telegram.org/api/obtaining_api_id
- https://core.telegram.org/api/terms
