"""The fast channel-reversal copy gives the same pixels as numpy's."""

from __future__ import annotations

import numpy as np
import pytest

engine = pytest.importorskip("visoswap.engine")


@pytest.mark.parametrize("view", [
    lambda a: a[..., ::-1],
    lambda a: a[3:50, 5:61][..., ::-1],  # rows that are not adjacent in memory
    lambda a: a[::2, :][..., ::-1],
    lambda a: a[:, ::2][..., ::-1],
    lambda a: a[::-1, :, ::-1],
    lambda a: a,
    lambda a: a[..., ::-1].astype(np.float32),
])
def test_it_matches_numpy(view):
    source = view(np.random.default_rng(1).integers(0, 256, (72, 128, 3), dtype=np.uint8))
    result = engine._contiguous(source)
    assert result.flags["C_CONTIGUOUS"] and result.flags["WRITEABLE"]
    assert result.dtype == source.dtype
    np.testing.assert_array_equal(result, np.ascontiguousarray(source))
