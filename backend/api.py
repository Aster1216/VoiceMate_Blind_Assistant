
import io
import json
import re
from pathlib import Path
from math import gcd

import numpy as np
import soundfile as sf
import onnxruntime as ort
import edge_tts

from scipy.signal import resample_poly
from fastapi import FastAPI, UploadFile, File, HTTPException
from fastapi.responses import Response
from pydantic import BaseModel, Field
from transformers import AutoProcessor


# ==========================================
# CONFIGURATION
# ==========================================

MODEL_DIR = Path("models/hohe")
MODEL_FILE = MODEL_DIR / "model.onnx"
META_FILE = MODEL_DIR / "assets" / "meta.json"

SAMPLE_RATE = 16000

# Microsoft Edge TTS Amharic voice
AMHARIC_VOICE = "am-ET-MekdesNeural"

# Speak Amharic 10% faster
AMHARIC_TTS_RATE = "+10%"

app = FastAPI(title="VoiceMate Speech API")


# ==========================================
# LOAD AMHARIC SPEECH RECOGNITION MODEL
# ==========================================

print("Loading Amharic processor...")

processor = AutoProcessor.from_pretrained(
    str(MODEL_DIR),
    local_files_only=True
)

with open(META_FILE, "r", encoding="utf-8") as f:
    metadata = json.load(f)

print("Loading ONNX model...")

options = ort.SessionOptions()
options.intra_op_num_threads = 4

session = ort.InferenceSession(
    str(MODEL_FILE),
    sess_options=options,
    providers=["CPUExecutionProvider"]
)

print("VoiceMate Amharic speech recognition model is ready!")


# ==========================================
# TTS REQUEST MODEL
# ==========================================

class SynthesizeRequest(BaseModel):
    text: str = Field(min_length=1, max_length=5000)


# ==========================================
# HOME ENDPOINT
# ==========================================

@app.get("/")
def home():
    return {
        "status": "running",
        "service": "VoiceMate Speech API",
        "features": [
            "Amharic speech recognition",
            "Amharic text-to-speech"
        ],
        "amharic_voice": AMHARIC_VOICE,
        "amharic_speech_rate": AMHARIC_TTS_RATE
    }


# ==========================================
# AMHARIC SPEECH-TO-TEXT
# ==========================================

@app.post("/transcribe")
async def transcribe(audio: UploadFile = File(...)):
    try:
        audio_bytes = await audio.read()

        if not audio_bytes:
            raise HTTPException(
                status_code=400,
                detail="Empty audio file"
            )

        # Read uploaded audio
        samples, source_rate = sf.read(
            io.BytesIO(audio_bytes),
            dtype="float32"
        )

        # Convert stereo to mono
        if samples.ndim == 2:
            samples = np.mean(samples, axis=1)

        # Resample to 16 kHz
        if source_rate != SAMPLE_RATE:
            common = gcd(int(source_rate), SAMPLE_RATE)

            samples = resample_poly(
                samples,
                SAMPLE_RATE // common,
                int(source_rate) // common
            ).astype(np.float32)

        if len(samples) == 0:
            raise HTTPException(
                status_code=400,
                detail="No audio samples"
            )

        # Prepare model input
        inputs = processor(
            samples,
            sampling_rate=SAMPLE_RATE,
            return_tensors="np"
        )

        features = inputs["input_features"].astype(np.float32)

        # Run ONNX recognition
        outputs = session.run(
            ["logits"],
            {"input_features": features}
        )

        predicted_ids = np.argmax(outputs[0][0], axis=-1)

        # Greedy CTC decoding
        tokens = metadata["tokens"]
        blank_id = metadata["blank_id"]
        suppress_ids = set(metadata["suppress_ids"])

        decoded_tokens = []
        previous_id = None

        for token_id in predicted_ids:
            token_id = int(token_id)

            if token_id != previous_id:
                if token_id != blank_id and token_id not in suppress_ids:
                    decoded_tokens.append(tokens[token_id])

            previous_id = token_id

        transcription = "".join(decoded_tokens)
        transcription = transcription.replace("|", " ").strip()

        return {
            "text": transcription,
            "language": "am"
        }

    except HTTPException:
        raise

    except Exception as error:
        print(f"Transcription error: {error}")

        raise HTTPException(
            status_code=500,
            detail=str(error)
        )


# ==========================================
# AMHARIC TEXT-TO-SPEECH USING EDGE TTS
# ==========================================

@app.post("/synthesize")
async def synthesize(request: SynthesizeRequest):
    try:
        # Remove unnecessary repeated spaces and line breaks
        text = " ".join(request.text.split())

        print("VOICEMATE TTS RECEIVED TEXT:", repr(text))
        print("VOICEMATE TTS VOICE:", AMHARIC_VOICE)

        if not text:
            raise HTTPException(
                status_code=400,
                detail="Text cannot be empty"
            )

        print(
            f"Generating Amharic speech "
            f"at {AMHARIC_TTS_RATE} speed..."
        )

        communicate = edge_tts.Communicate(
            text=text,
            voice=AMHARIC_VOICE,
            rate=AMHARIC_TTS_RATE
        )

        audio_buffer = io.BytesIO()

        async for chunk in communicate.stream():
            if chunk["type"] == "audio":
                audio_buffer.write(chunk["data"])

        audio_bytes = audio_buffer.getvalue()

        if not audio_bytes:
            raise HTTPException(
                status_code=500,
                detail="Edge TTS returned empty audio"
            )

        print(
            f"Amharic speech generated successfully "
            f"at {AMHARIC_TTS_RATE} speed!"
        )

        return Response(
            content=audio_bytes,
            media_type="audio/mpeg",
            headers={
                "Content-Disposition":
                    'inline; filename="voicemate_amharic.mp3"'
            }
        )

    except HTTPException:
        raise

    except Exception as error:
        print(f"Edge TTS error: {error}")

        raise HTTPException(
            status_code=502,
            detail=f"Amharic speech generation failed: {str(error)}"
        )


# ==========================================
# START SERVER
# ==========================================

if __name__ == "__main__":
    import uvicorn

    uvicorn.run(
        app,
        host="0.0.0.0",
        port=8000
    )
