"""Convert model weights for Apple Silicon (CoreML execution provider).

Inswapper ships fp16 weights behind Cast nodes. CoreML cannot place that graph,
so it falls back to a slow CPU path (~900ms/frame). Rewriting the weights to
fp32 and the Casts to no-ops lets CoreML run it (~75ms). Output goes to
``model_assets_mac/`` beside the models directory; hashed originals are never
modified, so the startup integrity gate is unaffected.

    python tools/convert_models_mac.py [models_dir]
"""
from __future__ import annotations

import sys
from pathlib import Path

import numpy as np
import onnx
from onnx import TensorProto, numpy_helper

SRC = "inswapper_128.fp16.onnx"
DST = "inswapper_128.fp32.onnx"


def fp16_to_fp32(model: onnx.ModelProto) -> None:
    for init in model.graph.initializer:
        if init.data_type == TensorProto.FLOAT16:
            init.CopyFrom(numpy_helper.from_array(numpy_helper.to_array(init).astype(np.float32), init.name))
    for node in model.graph.node:
        for attr in node.attribute:
            if node.op_type == "Cast" and attr.name == "to" and attr.i == TensorProto.FLOAT16:
                attr.i = TensorProto.FLOAT
            elif attr.name == "value" and attr.t.data_type == TensorProto.FLOAT16:
                attr.t.CopyFrom(numpy_helper.from_array(numpy_helper.to_array(attr.t).astype(np.float32), attr.t.name))
    for vi in list(model.graph.value_info) + list(model.graph.output):
        if vi.type.tensor_type.elem_type == TensorProto.FLOAT16:
            vi.type.tensor_type.elem_type = TensorProto.FLOAT


def main() -> None:
    root = Path(__file__).resolve().parent.parent
    models_dir = Path(sys.argv[1]) if len(sys.argv) > 1 else root / "model_assets_owned"
    out_dir = models_dir.parent / "model_assets_mac"
    out_dir.mkdir(exist_ok=True)
    model = onnx.load(str(models_dir / SRC))
    fp16_to_fp32(model)
    onnx.save(model, str(out_dir / DST))
    print("wrote", out_dir / DST)


if __name__ == "__main__":
    main()
