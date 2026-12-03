#!/usr/bin/env python3
"""Convert GMNet real-world weights to the fixed-shape Core ML model used by HDRViewer.

Development-only tool. Run with a Python env containing:
  torch, numpy, coremltools, onnx (optional), onnxruntime (optional)

The original GMNet graph has two Core ML/ONNX-unfriendly operations:
  * AdaptiveAvgPool2d(3) on a non-divisible 64x64 condition map
  * dynamic depthwise convolution whose kernel is produced at runtime

This script keeps the model numerically equivalent while replacing:
  * adaptive pool with explicit PyTorch-equivalent slice means
  * dynamic depthwise conv with nine shifted, per-channel multiply-adds

The app consumes fixed 2048x2048 (long edge >2048) or 1024x1024 (long edge
≤2048) float32 inputs and pads/crops in Swift.
"""

import argparse
import sys
from pathlib import Path

import numpy as np
import torch
import torch.onnx


def adaptive_pool_3x3(x):
    """Exact equivalent of AdaptiveAvgPool2d((3, 3)) for any H/W."""
    h, w = x.shape[-2:]
    cells = []
    for i in range(3):
        y0, y1 = (i * h) // 3, ((i + 1) * h + 2) // 3
        row = []
        for j in range(3):
            x0, x1 = (j * w) // 3, ((j + 1) * w + 2) // 3
            row.append(x[..., y0:y1, x0:x1].mean(dim=(-2, -1), keepdim=True))
        cells.append(torch.cat(row, dim=-1))
    return torch.cat(cells, dim=-2)


def sq_forward_export(self, x):
    out = self.pool.output_size
    out = tuple(out) if isinstance(out, (list, tuple)) else (out, out)
    if out == (3, 3):
        pooled = adaptive_pool_3x3(x)
    elif out == (1, 1):
        pooled = x.mean(dim=(-2, -1), keepdim=True)
    else:
        pooled = self.pool(x)
    return self.conv(pooled)


def dynamic_depthwise_conv_3x3(x, kernel):
    """Equivalent to F.conv2d(x, kernel, groups=C, padding=1), batch=1.

    Zero padding is required for parity with the original conv. Reflect
    padding changes border outputs (~5.7e-3 in the gain map).
    """
    b, c, h, w = x.shape
    pad = torch.nn.functional.pad(x, (1, 1, 1, 1), mode="constant", value=0.0)
    out = None
    for dy in range(3):
        for dx in range(3):
            term = pad[..., dy:dy + h, dx:dx + w] * kernel[..., dy, dx].view(b, c, 1, 1)
            out = term if out is None else out + term
    return out


def make_export_model(gmnet_module, checkpoint):
    from models.modules.GMNet import GMNet

    class GMNetExport(GMNet):
        def forward(self, x):
            y = x[1]
            y = self.down1(y)
            y = self.down2(y)
            y = self.res_y(y)
            kernel = self.sq_ker(y)
            cse = self.sq_chn(y)

            x = x[0]
            x = self.down_x(x)
            x = self.res1(x)
            mask = self.mask_est(dynamic_depthwise_conv_3x3(x, kernel))
            x = x * mask
            x = self.res2(x)
            x = x * self.att_est(cse)
            x = self.res3(x)
            out = self.act(self.upsampler(self.upconv(x)))
            out = self.conv_last(self.act(self.HRconv(out)))
            return out, self.sq_qmax(y) * out

    gmnet_module.SQ_Module.forward = sq_forward_export
    net = GMNetExport(in_nc=3, out_nc=1, nf=64, nb=16, act_type="relu").eval()
    net.load_state_dict(torch.load(checkpoint, map_location="cpu"), strict=True)

    class GainOnly(torch.nn.Module):
        def __init__(self):
            super().__init__()
            self.net = net

        def forward(self, x, cond):
            return self.net((x, cond))[0]

    return GainOnly().eval()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gmnet-root", required=True, type=Path,
                        help="Path to GMNet_git/codes (contains models/modules/GMNet.py)")
    parser.add_argument("--checkpoint", type=Path, default=None,
                        help="G_realworld.pth; defaults to ../checkpoints/G_realworld.pth")
    parser.add_argument("--size", type=int, default=2048,
                        help="Fixed square input dimension; app uses 1024 and 2048")
    parser.add_argument("--output", type=Path, required=True,
                        help="Output .mlpackage path")
    parser.add_argument("--onnx", type=Path, default=None,
                        help="Optional ONNX output path for numerical comparison")
    args = parser.parse_args()

    checkpoint = args.checkpoint or (args.gmnet_root.parent / "checkpoints" / "G_realworld.pth")
    sys.path.insert(0, str(args.gmnet_root))
    import models.modules.GMNet as gmnet_module

    net = make_export_model(gmnet_module, checkpoint)
    x = torch.rand(1, 3, args.size, args.size)
    cond = torch.rand(1, 3, 256, 256)
    with torch.no_grad():
        reference = net(x, cond)

    if args.onnx:
        import onnx
        import onnxruntime as ort

        torch.onnx.export(
            net,
            (x, cond),
            args.onnx,
            input_names=["sdr_half", "cond"],
            output_names=["gain"],
            opset_version=17,
            do_constant_folding=True,
            dynamo=False,
        )
        graph = onnx.load(str(args.onnx))
        onnx.checker.check_model(graph)
        session = ort.InferenceSession(str(args.onnx), providers=["CPUExecutionProvider"])
        actual = session.run(None, {"sdr_half": x.numpy(), "cond": cond.numpy()})[0]
        print("onnx maxdiff", float(np.abs(actual - reference.numpy()).max()))

    import coremltools as ct

    traced = torch.jit.trace(net, (x, cond), strict=False)
    mlmodel = ct.convert(
        traced,
        inputs=[
            ct.TensorType(name="sdr_half", shape=(1, 3, args.size, args.size), dtype=np.float32),
            ct.TensorType(name="cond", shape=(1, 3, 256, 256), dtype=np.float32),
        ],
        outputs=[ct.TensorType(name="gain", dtype=np.float32)],
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.macOS15,
        compute_precision=ct.precision.FLOAT32,
    )
    args.output.parent.mkdir(parents=True, exist_ok=True)
    mlmodel.save(str(args.output))
    print("saved", args.output)


if __name__ == "__main__":
    main()
