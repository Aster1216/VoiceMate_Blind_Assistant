import numpy as np
from transformers import AutoProcessor

print("Loading audio processor...")

processor = AutoProcessor.from_pretrained(
    "models/hohe",
    local_files_only=True
)

print("Processor loaded:", type(processor).__name__)

# Temporary 2-second audio sample, just to test preprocessing.
audio = np.zeros(32000, dtype=np.float32)

result = processor(
    audio,
    sampling_rate=16000,
    return_tensors="np"
)

print("\nPROCESSOR OUTPUT:")
for key, value in result.items():
    print(key, value.shape, value.dtype)

print("\nPROCESSOR TEST SUCCESSFUL")
