"""Run the real inference graph with synthetic weights, never for listening."""

import gc
import json
import tempfile
import time
from pathlib import Path

import numpy as np
import torch

from engine import RVC
from rvc.lib.algorithm.synthesizers import Synthesizer

torch.set_num_threads(3)
torch.manual_seed(42)
results = []
cfg = [
    1025,
    32,
    192,
    192,
    768,
    2,
    6,
    3,
    0.0,
    "1",
    [3, 7, 11],
    [[1, 3, 5]] * 3,
    [10, 10, 2, 2],
    512,
    [16, 16, 4, 4],
    1,
    256,
    40000,
]
with tempfile.TemporaryDirectory() as d:
    path = Path(d) / "test.pth"
    torch.save(
        dict(
            config=cfg,
            version="v2",
            f0=1,
            weight=Synthesizer(*cfg, use_f0=True).state_dict(),
        ),
        path,
    )
    for n in [4800, 2880, 7680]:
        fx = RVC(path, n, 3)
        elapsed = []
        if torch.cuda.is_available():
            torch.cuda.reset_peak_memory_stats()
        for i in range(14):
            t = time.perf_counter()
            y = fx.run((0.1 * np.sin(np.arange(n) * 0.035)).astype("f"), 3)
            elapsed.append((time.perf_counter() - t) * 1000)
            assert np.isfinite(y).all() and len(y) == n
        assert np.max(np.abs(y)) > 0
        print(n, fx.name, float(np.max(np.abs(y))), flush=True)
        results.append(
            dict(
                block_ms=n // 48,
                device=fx.name,
                median_ms=round(float(np.median(elapsed[2:])), 2),
                max_ms=round(max(elapsed[2:]), 2),
                peak_allocated_MiB=torch.cuda.max_memory_allocated() // 2**20
                if torch.cuda.is_available()
                else 0,
            )
        )
        del fx
        gc.collect()
        if torch.cuda.is_available():
            torch.cuda.empty_cache()
        Path("benchmark.json").write_text(json.dumps(results, indent=2))
print("Saved benchmark.json")
