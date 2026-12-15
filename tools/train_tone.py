"""Fit a bounded equalizer on synthetic speech-like spectral envelopes. No recordings."""

from pathlib import Path
import numpy as np
import coremltools as ct
from coremltools.models import datatypes
from coremltools.models.neural_network import NeuralNetworkBuilder

rng = np.random.default_rng(403)
bands = np.arange(8)
# Relative energies in 8 octave bands. Random tilt and 3 broad resonances.
x = rng.normal(0, 0.12, (16000, 8)) - rng.uniform(0, 0.28, (16000, 1)) * bands
for _ in range(3):
    x += rng.uniform(0.1, 1, (len(x), 1)) * np.exp(
        -((bands - rng.uniform(0, 7, (len(x), 1))) ** 2) / 1.4
    )
x = np.clip(x - x.mean(axis=1, keepdims=True), -1, 1)
profile = rng.choice([-1, 1], size=(len(x), 1))
inputs = np.column_stack([x, profile])
# Tilt without further boosting already dominant bands. Protect the sibilant range.
curve = np.array([-1.8, -2.8, -2, -0.7, 0.5, 2.1, 2.7, 0.8])
target = np.clip(profile * curve - 1.6 * x - 1.5 * np.maximum(x - 0.5, 0), -4, 3.5)
w = rng.normal(0, 0.45, (64, 9))
b = rng.uniform(-0.6, 0.6, 64)
h = np.maximum(inputs @ w.T + b, 0)
design = np.column_stack([h, np.ones(len(x))])
fit = np.linalg.lstsq(design[:15000], target[:15000], rcond=None)[0]
err = np.mean(np.abs(design[15000:] @ fit - target[15000:]))
print(f"held-out synthetic EQ MAE {err:.3f} dB")
assert err < 0.25
model = NeuralNetworkBuilder(
    [("features", datatypes.Array(9))], [("gains", datatypes.Array(8))]
)
model.add_inner_product("projection", w, b, 9, 64, True, "features", "hidden")
model.add_activation("relu", "RELU", "hidden", "active")
model.add_inner_product("output", fit[:-1].T, fit[-1], 64, 8, True, "active", "gains")
model.spec.description.metadata.shortDescription = (
    "VoiceShift adaptive 8-band EQ trained on synthetic envelopes"
)
path = Path(__file__).resolve().parents[1] / "ios/VoiceShiftLab/Tone.mlmodel"
ct.utils.save_spec(model.spec, str(path))
print(path.name, path.stat().st_size)
