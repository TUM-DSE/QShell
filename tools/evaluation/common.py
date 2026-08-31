"""Plot styling copied from the QShell paper figure helpers."""

import matplotlib.pyplot as plt
import seaborn as sns

PALETTE_PASTEL = sns.color_palette("pastel")
HATCHES = ["", "//", "\\", "..", "xx"] * 3
LINE_WIDTH = 1.0
GRID_LINE_WIDTH = 0.5
GRID_ALPHA = 0.7
BORDER_LINE_WIDTH = 0.6
BAR_EDGECOLOR = "k"
BAR_ALPHA = 0.9


def create_figure(
    ax_width=2.85,
    ax_height=0.8625,
    left_margin=0.4,
    right_margin=0.05,
    top_margin=0.65,
    bottom_margin=0.5,
):
    """Create a figure with paper-compatible axis dimensions and margins."""
    fig_width = ax_width + left_margin + right_margin
    fig_height = ax_height + top_margin + bottom_margin
    fig = plt.figure(figsize=(fig_width, fig_height))
    left = left_margin / fig_width
    bottom = bottom_margin / fig_height
    width = ax_width / fig_width
    height = ax_height / fig_height
    ax = fig.add_axes([left, bottom, width, height])
    return fig, ax
