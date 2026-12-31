# VoiceMate Backend

FastAPI backend providing **Amharic Speech-to-Text (STT)** and **Amharic Text-to-Speech (TTS)**.

- **STT:** Local ONNX Runtime inference (`models/hohe/model.onnx`) with greedy CTC decoding.
- **TTS:** Microsoft Edge TTS using the `am-ET-MekdesNeural` voice at `+10%` rate.

## Project Structure

```text
voicemate_backend/
├── api.py              # FastAPI server (/ , /transcribe , /synthesize)
├── transcribe.py       # Local microphone recording & transcription script
├── inspect_model.py    # Inspect ONNX model metadata, inputs, and outputs
├── test_processor.py   # Sanity test for the local audio processor
├── requirements.txt    # Python dependencies
└── models/hohe/        # Local Amharic STT model & assets (model.onnx gitignored)
```

## Setup

1. Create and activate a virtual environment:

   ```bash
   python -m venv .venv
   # Windows (PowerShell)
   .venv\Scripts\Activate.ps1
   # macOS / Linux
   source .venv/bin/activate
   ```

2. Install dependencies:

   ```bash
   pip install -r requirements.txt
   pip install edge-tts
   ```

   > **Note:** `edge-tts` is imported by `api.py` and must be installed if it is not already in `requirements.txt`.

3. Place the ONNX model file at:

   ```text
   models/hohe/model.onnx
   ```

   (`model.onnx` is excluded from Git because of its size, ~878 MB. The accompanying processor config and `assets/meta.json` are expected inside `models/hohe/`.)

## Running the Server

```bash
python api.py
```

Or with Uvicorn directly:

```bash
uvicorn api:app --host 0.0.0.0 --port 8000
```

The API will be available at `http://localhost:8000` (interactive docs at `http://localhost:8000/docs`).

## API Endpoints

### `GET /`

Health and configuration check.

```json
{
  "status": "running",
  "service": "VoiceMate Speech API",
  "features": [
    "Amharic speech recognition",
    "Amharic text-to-speech"
  ],
  "amharic_voice": "am-ET-MekdesNeural",
  "amharic_speech_rate": "+10%"
}
```

### `POST /transcribe`

Transcribes an uploaded audio file (converted to mono and resampled to 16 kHz automatically) into Amharic text.

- **Form field:** `audio` (file)
- **Example:**
  ```bash
  curl -X POST http://localhost:8000/transcribe -F "audio=@recording.wav"
  ```
- **Response:**
  ```json
  {
    "text": "...",
    "language": "am"
  }
  ```

### `POST /synthesize`

Synthesizes Amharic text into MP3 audio (`audio/mpeg`) using Edge TTS.

- **JSON body:** `{ "text": "..." }` (1 to 5000 characters)
- **Example:**
  ```bash
  curl -X POST http://localhost:8000/synthesize \
    -H "Content-Type: application/json" \
    -d '{"text": "ሰላም እንደምን አለህ?"}' \
    --output out.mp3
  ```

## Utility Scripts

- **`transcribe.py`** — Records 8 seconds from `MICROPHONE_DEVICE = 1`, saves `recording.wav`, and prints the Amharic transcription.
- **`inspect_model.py`** — Prints `assets/meta.json`, `assets/frontend.npz` shapes/dtypes, and ONNX model input/output specs.
- **`test_processor.py`** — Verifies that `AutoProcessor` loads locally from `models/hohe` and processes a 2-second dummy audio buffer.
