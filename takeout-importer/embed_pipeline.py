"""MobileFaceNet embedding pipeline using tflite-runtime.

Input:  256×256 JPEG bytes (face crop)
Output: float32[N] L2-normalised embedding (N read from model; typically 192 or 512)
"""

import io

import numpy as np
from PIL import Image


class MobileFaceNetEmbedder:
    """Run MobileFaceNet inference on a face crop and return an L2-normalised embedding."""

    def __init__(self, model_path: str):
        try:
            from ai_edge_litert.interpreter import Interpreter
        except ImportError:
            try:
                from tflite_runtime.interpreter import Interpreter
            except ImportError as exc:
                raise ImportError(
                    "No TFLite runtime found. "
                    "Install with: pip install ai-edge-litert  (Python 3.12+) "
                    "or: pip install tflite-runtime  (Python <=3.11)"
                ) from exc

        if not __import__("os").path.isfile(model_path):
            raise FileNotFoundError(
                f"MobileFaceNet model not found: {model_path}\n"
                "Download mobilefacenet.tflite and place it in the takeout-importer/ directory."
            )

        self._interpreter = Interpreter(model_path=model_path)
        self._interpreter.allocate_tensors()

        input_details = self._interpreter.get_input_details()
        output_details = self._interpreter.get_output_details()

        assert input_details[0]["shape"].tolist() == [1, 112, 112, 3], (
            f"Unexpected input shape: {input_details[0]['shape']}"
        )
        out_shape = output_details[0]["shape"].tolist()
        assert len(out_shape) == 2 and out_shape[0] == 1, (
            f"Unexpected output shape: {out_shape}"
        )
        self._embedding_dim = out_shape[1]
        self._input_index = input_details[0]["index"]
        self._output_index = output_details[0]["index"]
        print(f"MobileFaceNetEmbedder: embedding dim = {self._embedding_dim}")

    def embed(self, face_crop_jpeg: bytes) -> np.ndarray:
        """Return an L2-normalised float32[512] embedding for the given face crop JPEG."""
        # Decode JPEG, resize to 112×112, convert to float32 in [-1, 1]
        img = Image.open(io.BytesIO(face_crop_jpeg)).convert("RGB")
        img = img.resize((112, 112), Image.LANCZOS)
        arr = np.array(img, dtype=np.float32)  # [112, 112, 3] in [0, 255]
        arr = (arr / 127.5) - 1.0              # normalise to [-1.0, 1.0]
        arr = arr[np.newaxis, ...]              # [1, 112, 112, 3]

        self._interpreter.set_tensor(self._input_index, arr)
        self._interpreter.invoke()

        output = self._interpreter.get_tensor(self._output_index)  # [1, 512]
        vec = output[0].astype(np.float32)                         # [512]

        # L2 normalise
        norm = np.linalg.norm(vec)
        if norm > 0.0:
            vec = vec / norm

        return vec

    def close(self):
        """Release interpreter resources."""
        # tflite_runtime Interpreter has no explicit close; set to None to allow GC.
        self._interpreter = None
