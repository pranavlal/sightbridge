"""Export the official Depth Anything V2 Small metric checkpoint to fixed-shape ONNX.

Usage: python export_depth_anything_v2_metric.py PATH_TO_OFFICIAL_REPO PATH_TO_HYPERSIM_VITS_PTH OUTPUT_ONNX
Requires PyTorch and ONNX. Validate the exported model before bundling it.
"""

import pathlib
import sys

import torch


def main() -> None:
    upstream, checkpoint, output = map(pathlib.Path, sys.argv[1:4])
    sys.path.insert(0, str(upstream / "metric_depth"))
    from depth_anything_v2.dpt import DepthAnythingV2

    model = DepthAnythingV2(
        encoder="vits", features=64, out_channels=[48, 96, 192, 384], max_depth=20.0
    )
    model.load_state_dict(torch.load(checkpoint, map_location="cpu", weights_only=True))
    model.eval()
    with torch.inference_mode():
        sample = torch.zeros(1, 3, 252, 252)
        torch.onnx.export(
            model, sample, output, input_names=["image"], output_names=["depth_m"],
            opset_version=17, dynamo=False,
        )


if __name__ == "__main__":
    main()
