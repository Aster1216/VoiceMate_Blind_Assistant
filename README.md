# VoiceMate

A bilingual (**Amharic and English**) voice-first Telegram accessibility application for Android, built with **Flutter**, **TDLib**, and a **Python FastAPI** speech backend.

## Current Status

VoiceMate is an **active Android prototype** with real Telegram messaging, bilingual speech recognition and text-to-speech, voice-guided navigation, and image OCR reading.

### Completed Tasks
- **Bilingual UI & Saved Language Preference:** Amharic-first Flutter interface with runtime and voice-driven switching between Amharic and English, persisted securely across restarts using `flutter_secure_storage`.
- **Voice Navigation & App Collections:** Voice and touch navigation across `Chats`, `Unread Messages`, `Groups`, `Channels`, `Contacts`, and `Settings` via `HomeScreen` and `ChatsScreen`, including spoken guidance and `goHome` support.
- **English Speech-to-Text (On-Device):** Integrated using `speech_to_text` with locale detection and live status feedback.
- **Amharic Speech-to-Text (Backend):** Captures 16 kHz mono WAV audio on-device (`record`) and sends it to the FastAPI `POST /transcribe` endpoint running the local `Hohe` ONNX CTC model (`onnxruntime`).
- **Amharic & English Text-to-Speech:** Mixed-language message reading separates Ethiopic (Amharic) and Latin (English) segments—English is spoken on-device via `flutter_tts`, and Amharic is synthesized through the backend `POST /synthesize` endpoint using Edge TTS (`am-ET-MekdesNeural`, `audio/mpeg`) and played via `audioplayers`.
- **Bilingual Command Parser & Safety Layer:** Rule-based Amharic and English command parser supporting `help`, `listChats`, `readMessages`, `readLastMessage`, `readUnreadMessages`, `readChat`, `sendMessage` (with confirmation gate), `changeLanguage`, `goHome`, `cancel`, `stop`, and `repeat`.
- **Real Telegram Integration (TDLib):** Native TDLib client (`handy_tdlib_next`) with an encrypted local database key stored in `flutter_secure_storage`, full login/logout flow (phone number, verification code, and 2FA password), real-time chat list updates, unread message retrieval, sender name resolution, read-state syncing (`markMessagesAsRead`), and media downloads (photos, animations, stickers, voice notes).
- **Text & Voice Messaging Workflows:** Sending text messages (including replies) and recording, previewing, discarding, or sending Telegram voice notes via TDLib, plus voice-guided recipient selection with duplicate-contact disambiguation.
- **Unread Notification Announcements & Review:** Automatic announcement of new unread messages and sequential unread-notification reading with voice reply prompts in `TelegramChatScreen`.
- **Photo OCR Reading:** Downloads Telegram photo messages and extracts embedded Amharic/English text using `tesseract_ocr` (`assets/tessdata/amh.traineddata` and `eng.traineddata`) with a `google_mlkit_text_recognition` Latin-script fallback, then reads the extracted text aloud.
- **Android Configuration & Tests:** Android permissions (`RECORD_AUDIO`, `INTERNET`, Speech/TTS service queries), unit tests for the command parser and confirmation processor, a basic widget smoke test, and a backend preprocessing check script.

### Remaining Tasks
- Wire standalone parser intents (`searchContact`, `searchMessage`, `replyMessage`, `repeat`, and direct single-utterance `sendMessage` dispatch) into `_executeVoiceCommand`.
- Complete end-to-end usability testing with TalkBack enabled on physical Android devices.
- Unify `AMHARIC_API_URL` configuration across speech recognition and speech synthesis, and clean up unused starter files (`local_speech_api.dart`, `mock_telegram_client.dart`).
- Package/host the Python backend reliably and produce a tested Android release APK.

## Prerequisites

- Flutter SDK (stable, Dart `>=3.4.0 <4.0.0`)
- Android Studio / Android SDK and an Android device or emulator
- Python 3.10+ (for the FastAPI speech backend)
- Telegram API credentials (`TELEGRAM_API_ID` and `TELEGRAM_API_HASH`) from https://my.telegram.org
- Git

## Project Structure

```text
assets/
  tessdata_config.json
  tessdata/
    amh.traineddata   # Amharic Tesseract OCR trained data
    eng.traineddata   # English Tesseract OCR trained data
lib/
  app.dart
  main.dart
  core/localization/app_language.dart
  features/
    commands/
      application/command_processor.dart
      data/voice_command_parser.dart
      domain/voice_command.dart
    home/home_screen.dart
    speech/data/
      amharic_speech_api.dart
      local_speech_api.dart
    telegram/
      data/
        mock_telegram_client.dart
        tdlib_service.dart
      domain/telegram_client.dart
      presentation/
        chats_screen.dart
        telegram_chat_screen.dart
        telegram_login_screen.dart
backend/
  api.py              # FastAPI server: /, /transcribe (Hohe ONNX), /synthesize (Edge TTS)
  requirements.txt
  test_processor.py
  transcribe.py
test/
  features/commands/
    command_processor_test.dart
    voice_command_parser_test.dart
  widget_test.dart
```

## How to Run

### 1. Start the Python Speech Backend

```powershell
cd backend
pip install -r requirements.txt
uvicorn api:app --host 0.0.0.0 --port 8000
```

### 2. Run the Flutter App

```powershell
flutter pub get
flutter run `
  --dart-define=TELEGRAM_API_ID=YOUR_API_ID `
  --dart-define=TELEGRAM_API_HASH=YOUR_API_HASH `
  --dart-define=AMHARIC_API_URL=http://YOUR_PC_IP:8000
```

### 3. Run Tests

```powershell
flutter test
```

## Architecture & Security Rules

- TDLib, not the Telegram Bot API, is used to connect to the user's own Telegram account.
- Keep the TDLib session and database encryption key securely on the device.
- Never commit Telegram API credentials or secret keys to Git; pass them via `--dart-define`.
- Keep command interpretation separate from Telegram execution and validate every command before running it.
- Do not send or delete messages without explicit user confirmation.
- Review Telegram API Terms before public release.

## Telegram References

- https://core.telegram.org/tdlib
- https://core.telegram.org/tdlib/getting-started
- https://core.telegram.org/api/obtaining_api_id
- https://core.telegram.org/api/terms
