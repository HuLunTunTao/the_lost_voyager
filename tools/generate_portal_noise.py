#!/usr/bin/env python3
"""生成星门能量面用的无缝噪声贴图（512×512）。

portal_noise.png：灰度周期 FBM 噪声，供 swirl portal（读 R 通道）使用。
portal_cloud.png：着色后的无缝星云噪声，供 2D Swirling Vortex Portal 使用。
两份贴图均为四边可平铺（周期采样），由本脚本确定性生成，无外部素材。
"""

from pathlib import Path

import numpy as np
from PIL import Image

SIZE = 512
OUT_DIR = Path(__file__).resolve().parents[1] / "resource" / "sprite" / "jump_gate"


def periodic_value_noise(u: np.ndarray, v: np.ndarray, period: int, seed: int) -> np.ndarray:
	rng = np.random.default_rng(seed)
	grid = rng.random((period, period)).astype(np.float64)
	x = u * period
	y = v * period
	x0 = np.floor(x).astype(np.int64)
	y0 = np.floor(y).astype(np.int64)
	fx = x - x0
	fy = y - y0
	# 五次平滑插值，避免周期网格上的方向性折痕。
	sx = fx * fx * fx * (fx * (fx * 6.0 - 15.0) + 10.0)
	sy = fy * fy * fy * (fy * (fy * 6.0 - 15.0) + 10.0)
	x0 %= period
	y0 %= period
	x1 = (x0 + 1) % period
	y1 = (y0 + 1) % period
	a = grid[y0, x0]
	b = grid[y0, x1]
	c = grid[y1, x0]
	d = grid[y1, x1]
	top = a + (b - a) * sx
	bottom = c + (d - c) * sx
	return top + (bottom - top) * sy


def periodic_fbm(u: np.ndarray, v: np.ndarray, base_period: int, octaves: int, gain: float, seed: int) -> np.ndarray:
	total = np.zeros_like(u, dtype=np.float64)
	amplitude = 1.0
	norm = 0.0
	period = base_period
	for octave in range(octaves):
		total += amplitude * periodic_value_noise(u, v, period, seed + octave * 101)
		norm += amplitude
		amplitude *= gain
		period *= 2
	return total / norm


def normalize(field: np.ndarray, low_pct: float = 2.0, high_pct: float = 98.0) -> np.ndarray:
	lo, hi = np.percentile(field, [low_pct, high_pct])
	return np.clip((field - lo) / max(hi - lo, 1e-9), 0.0, 1.0)


def ramp(values: np.ndarray, stops: list[tuple[float, tuple[float, float, float]]]) -> np.ndarray:
	out = np.zeros(values.shape + (3,), dtype=np.float64)
	for index in range(len(stops) - 1):
		pos0, col0 = stops[index]
		pos1, col1 = stops[index + 1]
		t = np.clip((values - pos0) / max(pos1 - pos0, 1e-9), 0.0, 1.0)
		t = t * t * (3.0 - 2.0 * t)
		mask = (values >= pos0) & (values <= pos1)
		blend = np.array(col0)[None, None, :] * (1.0 - t[..., None]) + np.array(col1)[None, None, :] * t[..., None]
		out = np.where(mask[..., None], blend, out)
	out = np.where((values > stops[-1][0])[..., None], np.array(stops[-1][1])[None, None, :], out)
	return out


def build():
	lin = (np.arange(SIZE, dtype=np.float64) + 0.5) / SIZE
	u, v = np.meshgrid(lin, lin)

	# 灰度噪声：用于极坐标采样，周期网格保证绕圆心与径向都无接缝。
	gray = periodic_fbm(u, v, base_period=4, octaves=5, gain=0.55, seed=20261227)
	gray = normalize(gray, 1.0, 99.0)
	gray_img = (np.repeat((gray ** 1.15)[..., None], 3, axis=2) * 255.0 + 0.5).astype(np.uint8)
	Image.fromarray(gray_img, "RGB").save(OUT_DIR / "portal_noise.png", optimize=True)

	# 星云：域扭曲让云团带出旋涡感，颜色从深蓝过渡到青白高光。
	warp_u = periodic_fbm(u, v, base_period=3, octaves=4, gain=0.5, seed=911) - 0.5
	warp_v = periodic_fbm(u, v, base_period=3, octaves=4, gain=0.5, seed=577) - 0.5
	wu = (u + warp_u * 0.22) % 1.0
	wv = (v + warp_v * 0.22) % 1.0
	base = periodic_fbm(wu, wv, base_period=3, octaves=6, gain=0.56, seed=4242)
	detail = periodic_fbm(wu * 1.0, wv * 1.0, base_period=8, octaves=4, gain=0.5, seed=808)
	mix = normalize(base * 0.82 + detail * 0.18, 2.0, 98.0)
	stops = [
		(0.00, (0.015, 0.020, 0.080)),
		(0.28, (0.120, 0.050, 0.360)),
		(0.50, (0.180, 0.220, 0.760)),
		(0.72, (0.160, 0.620, 0.960)),
		(0.90, (0.560, 0.930, 1.000)),
		(1.00, (0.960, 0.990, 1.000)),
	]
	cloud = np.clip(ramp(mix, stops), 0.0, 1.0)
	# 加少量细碎亮点，让快速滚动时有颗粒感。
	rng = np.random.default_rng(77)
	speck = rng.random((SIZE, SIZE)) > 0.9975
	cloud = np.where(speck[..., None], np.minimum(cloud + 0.55, 1.0), cloud)
	cloud_img = (cloud * 255.0 + 0.5).astype(np.uint8)
	Image.fromarray(cloud_img, "RGB").save(OUT_DIR / "portal_cloud.png", optimize=True)
	print("wrote", OUT_DIR / "portal_noise.png")
	print("wrote", OUT_DIR / "portal_cloud.png")


if __name__ == "__main__":
	build()
