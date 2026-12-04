import json
import numpy as np
import onnxruntime as ort
from pathlib import Path

folder = Path("models/hohe")

print("\n--- MODEL METADATA ---")
meta = json.loads((folder / "assets" / "meta.json").read_text(encoding="utf-8"))
print(json.dumps(meta, indent=2, ensure_ascii=False))

print("\n--- FRONTEND ASSETS ---")
assets = np.load(folder / "assets" / "frontend.npz")
for key in assets.files:
    print(key, assets[key].shape, assets[key].dtype)

print("\n--- ONNX MODEL ---")
options = ort.SessionOptions()
options.intra_op_num_threads = 4

session = ort.InferenceSession(
    str(folder / "model.onnx"),
    sess_options=options,
    providers=["CPUExecutionProvider"]
)

for item in session.get_inputs():
    print("INPUT:", item.name, item.shape, item.type)

for item in session.get_outputs():
    print("OUTPUT:", item.name, item.shape, item.type)

print("\nINSPECTION SUCCESSFUL")
