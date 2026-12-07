# Converts InsightFace's genderage model (buffalo_l, genderage.onnx, about 1.3 MB) to a Core ML package
# for Hope's adult check: a 96 x 96 RGB face crop in (0-255, the model's own input range), and
# "attributes" out: [female score, male score, age / 100]. fp32 (tiny), iOS 17.
# InsightFace's pretrained models are for non-commercial research use; Hope is never released.
import sys, numpy as np, onnx, onnxruntime as ort, torch, coremltools as ct
from onnx2torch import convert

src, out = sys.argv[1], sys.argv[2]
net = convert(onnx.load(src)).eval()

class Wrapped(torch.nn.Module):
    def __init__(self, net):
        super().__init__(); self.net = net
    def forward(self, face):
        return self.net(face)

model = Wrapped(net).eval()
x = (np.random.rand(1, 3, 96, 96) * 255).astype(np.float32)
ref = ort.InferenceSession(src, providers=["CPUExecutionProvider"]).run(None, {"data": x})[0]
with torch.no_grad():
    got = model(torch.from_numpy(x)).numpy()
    traced = torch.jit.trace(model, torch.from_numpy(x))
diff = float(np.abs(ref - got).max())
print("torch vs onnx max diff", diff, "age", float(ref[0, 2]) * 100)
assert diff < 1e-3, "torch conversion doesn't match the onnx model"
ml = ct.convert(
    traced,
    inputs=[ct.ImageType(name="face", shape=(1, 3, 96, 96), scale=1.0, color_layout=ct.colorlayout.RGB)],
    outputs=[ct.TensorType(name="attributes")],
    minimum_deployment_target=ct.target.iOS17,
    compute_precision=ct.precision.FLOAT32,
    convert_to="mlprogram",
)
ml.short_description = "InsightFace genderage (buffalo_l): 96 px face crop to [female, male, age/100]"
ml.save(out)
print("saved", out)
