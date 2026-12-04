import io
import json
from pathlib import Path
from math import gcd

import numpy as np
import soundfile as sf
import onnxruntime as ort

from scipy.signal import resample_poly
from fastapi import FastAPI, UploadFile, File, HTTPException
from transformers import AutoProcessor

# Model files
MODEL_DIR = Path("models/hohe")
MODEL_FILE = MODEL_DIR / "model.onnx"
META_FILE = MODEL_DIR / "assets" / "meta.json"

SAMPLE_RATE = 16000

app = FastAPI(title="VoiceMate Speech API")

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

print("VoiceMate Amharic model is ready!")


@app.get("/")
def home():
    return {
        "status": "running",
        "service": "VoiceMate Amharic Speech API"
    }


@app.post("/transcribe")
async def transcribe(audio: UploadFile = File(...)):
    try:
        audio_bytes = await audio.read()

        if not audio_bytes:
            raise HTTPException(status_code=400, detail="Empty audio file")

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
            raise HTTPException(status_code=400, detail="No audio samples")

        # Prepare model input
        inputs = processor(
            samples,
            sampling_rate=SAMPLE_RATE,
            return_tensors="np"
        )

        features = inputs["input_features"].astype(np.float32)

        # Run recognition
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
        raise HTTPException(
            status_code=500,
            detail=str(error)
        )


if __name__ == "__main__":
    import uvicorn
    uvicorn.run(app, host="0.0.0.0", port=8000)