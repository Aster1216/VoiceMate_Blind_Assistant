import json
import time
from pathlib import Path

import numpy as np
import sounddevice as sd
import onnxruntime as ort
from scipy.signal import resample_poly
from math import gcd
from transformers import AutoProcessor

# Project files
MODEL_DIR = Path("models/hohe")
MODEL_FILE = MODEL_DIR / "model.onnx"
META_FILE = MODEL_DIR / "assets" / "meta.json"

# Recording settings
MICROPHONE_DEVICE = 1
RECORD_SECONDS = 8
TARGET_SAMPLE_RATE = 16000

def main():
    print("\nLoading Amharic speech processor...")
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

    # Use the microphone's supported default sample rate
    device_info = sd.query_devices(MICROPHONE_DEVICE, "input")
    source_rate = int(device_info["default_samplerate"])

    print(f"\nMicrophone: {device_info['name']}")
    print(f"Recording at {source_rate} Hz...")
    print(f"Speak Amharic for {RECORD_SECONDS} seconds.")
    print("Starting in 3 seconds...")

    time.sleep(3)

    recording = sd.rec(
        int(RECORD_SECONDS * source_rate),
        samplerate=source_rate,
        channels=1,
        dtype="float32",
        device=MICROPHONE_DEVICE
    )
    sd.wait()

    audio = recording[:, 0]

    # Convert audio to the model's required 16 kHz sample rate
    if source_rate != TARGET_SAMPLE_RATE:
        common = gcd(source_rate, TARGET_SAMPLE_RATE)
        audio = resample_poly(
            audio,
            TARGET_SAMPLE_RATE // common,
            source_rate // common
        ).astype(np.float32)

    # Save the recording for later inspection
    import soundfile as sf
    sf.write("recording.wav", audio, TARGET_SAMPLE_RATE)

    print("\nRecording complete.")
    print("Preparing audio for the Amharic model...")

    inputs = processor(
        audio,
        sampling_rate=TARGET_SAMPLE_RATE,
        return_tensors="np"
    )

    features = inputs["input_features"].astype(np.float32)

    print("Running speech recognition...")
    outputs = session.run(
        ["logits"],
        {"input_features": features}
    )

    predicted_ids = np.argmax(outputs[0][0], axis=-1)

    # Greedy CTC decoding using the model's vocabulary metadata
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

    print("\n" + "=" * 45)
    print("AMHARIC TRANSCRIPTION:")
    print(transcription if transcription else "(No speech recognized)")
    print("=" * 45)
    print("\nRecording saved as recording.wav")

if __name__ == "__main__":
    main()