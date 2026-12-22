"""Style constants of the paper figures (paper/figures/common.py).

The two palettes are seaborn's "pastel" and "deep" palettes, written out so that
plotting does not depend on seaborn.
"""

from matplotlib.colors import to_rgb

PALETTE_PASTEL = [to_rgb(c) for c in (
    "#a1c9f4", "#ffb482", "#8de5a1", "#ff9f9b", "#d0bbff",
    "#debb9b", "#fab0e4", "#cfcfcf", "#fffea3", "#b9f2f0")]
PALETTE_REGULAR = [to_rgb(c) for c in (
    "#4c72b0", "#dd8452", "#55a868", "#c44e52", "#8172b3",
    "#937860", "#da8bc3", "#8c8c8c", "#ccb974", "#64b5cd")]
HATCHES = ["", "//", "\\\\", "..", "xx"] * 3
LINE_WIDTH = 1.0
GRID_LINE_WIDTH = 0.5
GRID_ALPHA = 0.7
BORDER_LINE_WIDTH = 0.6
BAR_EDGECOLOR = "k"
BAR_ALPHA = 0.9


def create_figure(*args, **kwargs):  # imported by the paper's plots; unused here
    raise NotImplementedError
