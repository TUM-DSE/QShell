"""Paper figures, reproduced from paper/figures/plots.py (paper master 77adf57).

Each function draws one figure of the paper from the data passed in; styles,
sizes and axis limits are unchanged from the paper. Only the data source differs.
"""


import os
import json
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib import font_manager
from matplotlib.patches import Patch

from plot_style import (
    BAR_ALPHA,
    BAR_EDGECOLOR,
    BORDER_LINE_WIDTH,
    GRID_ALPHA,
    GRID_LINE_WIDTH,
    HATCHES,
    LINE_WIDTH,
    PALETTE_PASTEL,
    PALETTE_REGULAR,
    create_figure,
)

pastel = PALETTE_PASTEL
fixedMeta = {"CreationDate": None}

# Match the paper font.
libertine_font_dir = os.environ.get("LIBERTINE_FONT_DIR")
if libertine_font_dir:
    for font in os.listdir(libertine_font_dir):
        if font.lower().startswith("linlibertine") and font.lower().endswith(
            (".otf", ".ttf")
        ):
            font_manager.fontManager.addfont(os.path.join(libertine_font_dir, font))

plt.rcParams["font.family"] = "Linux Libertine O"
plt.rcParams.update(
    {
        "mathtext.fontset": "custom",
        "mathtext.rm": "Linux Libertine O",
        "mathtext.it": "Linux Libertine O:italic",
        "mathtext.bf": "Linux Libertine O:bold",
        "mathtext.bfit": "Linux Libertine O:italic:bold",
        "mathtext.sf": "Linux Libertine O",
        "mathtext.cal": "Linux Libertine O:italic",
        "font.size": 7,
        "axes.titlesize": 7,
        "axes.labelsize": 7,
        "xtick.labelsize": 6,
        "ytick.labelsize": 6,
        "legend.fontsize": 6,
        "pdf.fonttype": 42,
        "ps.fonttype": 42,
    }
)


def paper_figure():
    return create_figure(ax_width=2.85, ax_height=0.95, top_margin=0.36, bottom_margin=0.40)


def capacity_paper_figure():
    return create_figure(ax_width=2.85, ax_height=0.78, top_margin=0.28, bottom_margin=0.36)


def short_paper_figure():
    return create_figure(ax_width=2.85, ax_height=0.72, top_margin=0.22, bottom_margin=0.34)


def paired_evaluation_figure():
    fig, axes = plt.subplots(1, 2, figsize=(3.4, 1.85))
    fig.subplots_adjust(left=0.15, right=0.98, bottom=0.30, top=0.83, wspace=0.30)
    for ax in axes:
        for spine in ax.spines.values():
            spine.set_visible(True)
            spine.set_linewidth(BORDER_LINE_WIDTH)
    return fig, axes


def paired_evaluation_legend(fig, ax):
    handles, labels = ax.get_legend_handles_labels()
    fig.legend(handles, labels, loc="lower center",
               bbox_to_anchor=(0.55, 0.06), ncol=len(labels), frameon=False, fontsize=6,
               handlelength=1.5, columnspacing=1.0)


def apply_paper_axis_style(ax, xlabel=None, ylabel=None, grid_axis="both"):
    if xlabel:
        ax.set_xlabel(xlabel)
    if ylabel:
        ax.set_ylabel(ylabel)

    ax.tick_params(
        axis="both",
        which="major",
        pad=2,
        length=2.5,
        width=BORDER_LINE_WIDTH,
        direction="in",
    )
    ax.tick_params(axis="both", which="minor", length=1.5, width=0.4, direction="in")

    if grid_axis:
        ax.grid(
            True,
            axis=grid_axis,
            linestyle="--",
            alpha=GRID_ALPHA,
            linewidth=GRID_LINE_WIDTH,
        )

    ax.set_axisbelow(True)
    for spine in ax.spines.values():
        spine.set_linewidth(BORDER_LINE_WIDTH)


def save_pdf(fig, filename, *, fixed_canvas=False):
    if fixed_canvas:
        # Preserve paired panels' shared width, trimming only empty vertical margins.
        from matplotlib.transforms import Bbox
        fig.canvas.draw()
        bounds = fig.get_tightbbox(fig.canvas.get_renderer())
        crop = Bbox.from_extents(0, bounds.y0 - 0.02,
                                fig.get_figwidth(), bounds.y1 + 0.02)
        fig.savefig(filename, bbox_inches=crop, pad_inches=0, metadata=fixedMeta)
    else:
        fig.savefig(filename, bbox_inches="tight", pad_inches=0.02, metadata=fixedMeta)
    plt.close(fig)




def motivation_gap(constants, out):
    """Fig. 1 (stated values, see reference/stated_values.json)."""
    gap_labels = ["Decoder kernel", "Host-managed path", "Shell-managed path"]
    gap_values_ns = constants["gap_values_ns"]
    gap_annotations = ["120 ns", "22 µs", "150 ns"]
    gap_colors = [PALETTE_REGULAR[2], PALETTE_REGULAR[3], PALETTE_REGULAR[0]]

    strand_distances = [rf"$d{{=}}{d}$" for d in (3, 5, 7, 9, 13, 17, 21)]
    strand_luts = constants["strand_luts"]

    fig, axes = plt.subplots(2, 1, figsize=(3.3, 1.7),
                             gridspec_kw={"height_ratios": [1, 0.8]})
    fig.subplots_adjust(left=0.24, right=0.97, top=0.91, bottom=0.12, hspace=0.52)

    # Panel (b): lollipop plot on a log axis, with the round budget as a shaded region.
    ax = axes[1]
    y_positions = list(range(len(gap_labels)))
    ax.axvspan(10, 1_000, color=pastel[2], alpha=0.20, zorder=0)
    ax.axvline(1_000, color="red", linestyle=":", linewidth=LINE_WIDTH, zorder=1)
    ax.text(
        1_400,
        -0.45,
        "1 µs budget",
        color="red",
        fontsize=5,
        ha="left",
        va="center",
    )
    for y_pos, value, color, note in zip(y_positions, gap_values_ns, gap_colors, gap_annotations):
        ax.hlines(y_pos, 10, value, color="0.65", linewidth=0.7, zorder=2)
        ax.plot(
            value,
            y_pos,
            marker="o",
            markersize=4.2,
            color=color,
            markeredgecolor="black",
            markeredgewidth=0.45,
            zorder=3,
        )
        ax.text(value * 2.6, y_pos, note, va="center", fontsize=5)
    apply_paper_axis_style(ax, grid_axis="x")
    ax.set_title("(b) Shell management preserves the round budget", fontsize=6, pad=3)
    ax.set_xscale("log")
    ax.set_xlim(10, 1e5)
    ax.set_xticks([1e2, 1e3, 1e4, 1e5])
    ax.set_xticklabels(["100 ns", "1 µs", "10 µs", "100 µs"])
    ax.set_xticks([], minor=True)
    ax.set_ylim(-0.8, len(gap_labels) - 0.4)
    ax.set_yticks(y_positions)
    ax.set_yticklabels(gap_labels)
    ax.invert_yaxis()
    ax.spines["top"].set_visible(False)
    ax.spines["right"].set_visible(False)

    # Panel (a): stacked used/stranded bars, so the stranded mass is the visual message.
    ax = axes[0]
    x_positions = list(range(len(strand_distances)))
    stranded = [100 - value for value in strand_luts]
    ax.bar(
        x_positions,
        strand_luts,
        width=0.6,
        color=pastel[0],
        hatch=HATCHES[1],
        label="Used by decoder",
        edgecolor=BAR_EDGECOLOR,
        linewidth=BORDER_LINE_WIDTH,
        alpha=BAR_ALPHA,
    )
    ax.bar(
        x_positions,
        stranded,
        bottom=strand_luts,
        width=0.6,
        color=pastel[7],
        label="Stranded",
        edgecolor=BAR_EDGECOLOR,
        linewidth=BORDER_LINE_WIDTH,
        alpha=0.55,
    )
    for x_pos, used_value, stranded_value in zip(x_positions, strand_luts, stranded):
        ax.text(
            x_pos,
            used_value + 50 - used_value / 2,
            f"{stranded_value:.0f}%",
            ha="center",
            va="center",
            fontsize=5,
            color="0.25",
        )
    apply_paper_axis_style(ax, ylabel="V80 LUTs (%)", grid_axis="y")
    ax.set_title("(a) Static full-device allocation strands the fabric", fontsize=6, pad=3)
    ax.set_ylim(0, 100)
    ax.set_yticks(range(0, 101, 25))
    ax.set_xticks(x_positions)
    ax.set_xticklabels(strand_distances)
    ax.spines["top"].set_visible(False)
    ax.spines["right"].set_visible(False)
    ax.legend(
        loc="upper left",
        frameon=True,
        framealpha=0.95,
        edgecolor="0.8",
        fontsize=5,
        handlelength=0.9,
        borderpad=0.3,
    )
    save_pdf(fig, out / "motivation_gap.pdf")




def capacity_overview(capacity_data, out):
    """Fig. 6 from the capacity model."""
    categories = ["Static", "+Slots", "+Timesharing"]
    space = capacity_data["space_components"]
    components = {
        "Decoders": [100*v for v in space["Decoders"]],
        "Unusable": [100*(shell + unused) for shell, unused in
                     zip(space["Shell"], space["Unused reserved"])],
        "Free": [100*v for v in space["Free"]],
    }
    component_colors = {"Decoders": pastel[0], "Unusable": pastel[1], "Free": pastel[2]}
    component_hatches = {"Decoders": HATCHES[1], "Unusable": HATCHES[2], "Free": HATCHES[4]}

    # %% Single-distance capacity scaling
    decoder_services = {
        "Static Helios": ([100], [1]),
        "QShell (Helios)": (capacity_data["single"]["QShell (Helios)"]["x"], capacity_data["single"]["QShell (Helios)"]["y"]),
        "QShell (MicroBlossom)": (capacity_data["single"]["QShell (MicroBlossom)"]["x"], capacity_data["single"]["QShell (MicroBlossom)"]["y"]),
    }
    curve_colors = {
        "Static Helios": pastel[0],
        "QShell (Helios)": pastel[1],
        "QShell (MicroBlossom)": pastel[2],
    }
    curve_markers = {"Static Helios": "o", "QShell (Helios)": "s", "QShell (MicroBlossom)": "^"}
    curve_linestyles = {"Static Helios": "-", "QShell (Helios)": "--", "QShell (MicroBlossom)": "-."}

    # %% Mixed-distance capacity scaling
    resources = capacity_data["available_budget_percent"]
    mixed_capacity_curves = {
        "Ideal packing": capacity_data["mixed"]["Ideal packing"],
        "QShell (slots)": capacity_data["mixed"]["Fixed slots"],
    }
    mixed_capacity_colors = {"Ideal packing": pastel[1], "QShell (slots)": pastel[2]}
    mixed_capacity_markers = {"Ideal packing": "s", "QShell (slots)": "^"}
    mixed_capacity_linestyles = {"Ideal packing": "--", "QShell (slots)": "-."}

    # %% Capacity overview: scaling, mixed distances, and utilization in one row
    fig, cap_axes = plt.subplots(1, 3, figsize=(6.8, 1.30))
    fig.subplots_adjust(left=0.055, right=0.99, bottom=0.30, top=0.86, wspace=0.28)

    ax = cap_axes[0]
    for label, (x_values, y_values) in decoder_services.items():
        ax.plot(
            x_values,
            y_values,
            label=label,
            color=curve_colors[label],
            marker=curve_markers[label],
            linestyle=curve_linestyles[label],
            linewidth=LINE_WIDTH,
            markersize=2.4,
            markeredgecolor="black",
            markeredgewidth=0.4,
        )
    apply_paper_axis_style(
        ax,
        xlabel="Reserved LUT share (%)",
        ylabel="Decoders",
        grid_axis="both",
    )
    ax.set_title("(a) Single distance", fontsize=7, pad=12)
    ax.text(0.5, 1.005, r"Higher is better $\uparrow$", transform=ax.transAxes,
            ha="center", va="bottom", fontsize=5.5, color="#1155cc", fontweight="bold")
    ax.set_xlim(0, 100)
    ax.set_ylim(0, 11)
    ax.set_xticks(range(0, 101, 25))
    ax.set_yticks(range(0, 11, 2))
    ax.legend(
        loc="lower right",
        frameon=False,
        fontsize=5,
        handlelength=1.2,
        labelspacing=0.25,
    )
    ax.legend_.set_frame_on(True)
    ax.legend_.get_frame().set(facecolor="white", edgecolor="none", alpha=1.0)

    ax = cap_axes[1]
    for label, values in mixed_capacity_curves.items():
        ax.plot(
            resources,
            values,
            label=label,
            color=mixed_capacity_colors[label],
            marker=mixed_capacity_markers[label],
            linestyle=mixed_capacity_linestyles[label],
            linewidth=LINE_WIDTH,
            markersize=2.4,
            markeredgecolor="black",
            markeredgewidth=0.4,
        )
    apply_paper_axis_style(ax, xlabel="FPGA budget (%)", grid_axis="both")
    ax.set_title("(b) Mixed distances", fontsize=7, pad=12)
    ax.text(0.5, 1.005, r"Higher is better $\uparrow$", transform=ax.transAxes,
            ha="center", va="bottom", fontsize=5.5, color="#1155cc", fontweight="bold")
    ax.set_xlim(0, 100)
    ax.set_ylim(0, 11)
    ax.set_xticks(range(0, 101, 25))
    ax.set_yticks(range(0, 11, 2))
    ax.legend(
        loc="lower right",
        frameon=False,
        fontsize=5,
        handlelength=1.2,
        labelspacing=0.25,
    )
    ax.legend_.set_frame_on(True)
    ax.legend_.get_frame().set(facecolor="white", edgecolor="none", alpha=1.0)

    ax = cap_axes[2]
    y_positions = list(range(len(categories)))
    lefts = [0] * len(categories)
    for label, values in components.items():
        ax.barh(
            y_positions,
            values,
            left=lefts,
            height=0.48,
            label=label,
            color=component_colors[label],
            hatch=component_hatches[label],
            edgecolor=BAR_EDGECOLOR,
            linewidth=BORDER_LINE_WIDTH,
            alpha=BAR_ALPHA,
        )
        lefts = [left + value for left, value in zip(lefts, values)]
    for y_pos, streams in zip(y_positions, capacity_data["stream_labels"]):
        ax.text(1.03, y_pos, streams, transform=ax.get_yaxis_transform(),
                ha="left", va="center", fontsize=6, fontweight="bold")
    ax.text(1.03, -0.65, "Logical-qubit\n$d{=}9$ streams", transform=ax.get_yaxis_transform(),
            ha="left", va="bottom", fontsize=5)
    apply_paper_axis_style(ax, xlabel="FPGA space reserved (LUT %)", grid_axis="x")
    ax.set_title("(c) V80 space and work", fontsize=7, pad=12)
    ax.text(0.5, 1.005, r"More streams $\uparrow$", transform=ax.transAxes,
            ha="center", va="bottom", fontsize=5.5, color="#1155cc", fontweight="bold")
    ax.set_xlim(0, 100)
    ax.set_xticks(range(0, 101, 25))
    ax.set_yticks(y_positions)
    ax.set_yticklabels(categories, fontsize=5.5)
    ax.set_ylim(3.8, -0.55)
    ax.spines["top"].set_visible(False)
    ax.spines["right"].set_visible(False)
    ax.legend(
        loc="lower center",
        ncol=3,
        frameon=False,
        fontsize=5,
        handlelength=0.9,
        columnspacing=0.6,
    )
    ax.legend_.set_frame_on(True)
    ax.legend_.get_frame().set(facecolor="white", edgecolor="none", alpha=1.0)
    save_pdf(fig, out / "capacity_overview.pdf")




def latency_breakdown(figure7_latency, figure7_r5_latency, out):
    """Fig. 7 from the shipped XSim/Verilator latency measurements.

    The submitted figure also shows the two MicroBlossom V80-R5 service-interface
    simulations; their bars are placed after the corresponding V80 host-driven bars.
    """
    # None means measurement pending, never zero overhead. Each tuple is
    # (decoder family, distance, FPGA); d3 is available on both platforms.
    overhead_configs = [
        ("Helios", 3, "U280"), ("Helios", 3, "V80"), ("Helios", 9, "V80"),
        ("MicroBlossom", 3, "U280"), ("MicroBlossom", 3, "V80"),
        ("MicroBlossom", 3, "V80-R5"), ("MicroBlossom", 9, "V80"),
        ("MicroBlossom", 9, "V80-R5"),
    ]
    # Matched RTL from the routed application sources, including native interfaces.
    # MicroBlossom covers the complete primal-driven MBQ1 command sequence; CPU
    # computation and PCIe/peer transport are excluded from both paths.
    # Shared slot interconnect, configured routing and scheduling are also excluded.
    figure7_points = {
        (point["family"], point["distance"], point["board"]): point["cases"]
        for point in figure7_latency["points"]
    }
    for point in figure7_r5_latency["points"]:
        figure7_points[(point["family"], point["distance"], "V80-R5")] = point["cases"]
    latency_cases = {"Zero syndrome": "zero", "Tested nonzero syndrome": "nonzero"}
    intra_shell_overhead_ns = {
        config: {label: figure7_points[config][case]["added_ns"]
                 for label, case in latency_cases.items()}
        for config in overhead_configs
    }
    decoder_latency_ns = {
        config: {label: figure7_points[config][case]["native_ns"]
                 for label, case in latency_cases.items()}
        for config in overhead_configs
    }
    # Nonzero input comparison only; retain zero-input data above for provenance.
    # Contrasting teal and coral, with redundant hatches for grayscale readability.
    distance_styles = {3: ("#66B2A5", "//"), 9: ("#EF927B", "oo")}
    fig, ax = plt.subplots(figsize=(3.4, 1.96))
    fig.subplots_adjust(left=0.37, right=0.97, bottom=0.20, top=0.84)
    y_positions = [0, 1, 2, 3.2, 4.2, 5.2, 6.2, 7.2]
    for y, config in zip(y_positions, overhead_configs):
        family, distance, fpga = config
        case = "Tested nonzero syndrome"
        value = 1 + intra_shell_overhead_ns[config][case] / decoder_latency_ns[config][case]
        color, hatch = distance_styles[distance]
        ax.barh(y, value, height=0.65, color=color, hatch=hatch, hatch_linewidth=0.4,
                alpha=BAR_ALPHA, edgecolor=BAR_EDGECOLOR, linewidth=BORDER_LINE_WIDTH)
        # Two decimals; the submitted figure prints the exact R5 d=3 ratio 1.125 in full.
        label = f"{value:.3f}" if fpga == "V80-R5" and abs(value * 1000 - round(value * 1000)) < 1e-9 \
            and round(value * 1000) % 10 else f"{value:.2f}"
        ax.text(value + 0.035, y, f"{label}×", ha="left", va="center", fontsize=5.5)
    ax.set_yticks(y_positions, [f"{family}  {fpga}  $d{{=}}{distance}$"
                              for family, distance, fpga in overhead_configs])
    ax.invert_yaxis()
    ax.set_xlim(0, 1.65)
    ax.set_xticks([0, 0.5, 1, 1.5])
    ax.axvline(1, color="black", linestyle=":", linewidth=LINE_WIDTH)
    apply_paper_axis_style(ax, xlabel="Relative FPGA-side latency (×)", grid_axis="x")
    ax.text(0.5, 1.015, r"Lower is better $\leftarrow$", transform=ax.transAxes,
            ha="center", va="bottom", fontsize=5.5, color="#1155cc", fontweight="bold")
    ax.spines["top"].set_visible(False)
    ax.spines["right"].set_visible(False)
    fig.legend(handles=[Patch(facecolor=color, edgecolor=BAR_EDGECOLOR, hatch=hatch,
                              hatch_linewidth=0.4, alpha=BAR_ALPHA, linewidth=BORDER_LINE_WIDTH,
                              label=rf"$d{{=}}{distance}$")
                        for distance, (color, hatch) in distance_styles.items()],
               loc="upper center", bbox_to_anchor=(ax.get_position().x0 + ax.get_position().width / 2, 1),
               ncol=2, frameon=False, fontsize=6)
    save_pdf(fig, out / "qshell_latency_breakdown.pdf")




def routing_fallback(figure9_data, out):
    """Fig. 9 from the queueing model."""
    figure9_rows = {
        label: sorted((r for r in figure9_data["rows"] if r["policy"] == policy), key=lambda r: r["patches"])
        for label, policy in [("Static Helios", "Static"), ("QShell", "QShell")]
    }
    routed_streams = [r["patches"] for r in figure9_rows["Static Helios"]]
    qec_path_latency = {
        label: [r["p99_latency_ns"] for r in rows] for label, rows in figure9_rows.items()
    }
    runtime_colors = {"Static Helios": pastel[0], "QShell": pastel[1]}
    runtime_markers = {"Static Helios": "o", "QShell": "s"}
    runtime_linestyles = {"Static Helios": "-", "QShell": "--"}

    fallback_streams = routed_streams
    backlog_growth_jobs = {
        label: [r["unfinished_jobs"] for r in rows]
        for label, rows in figure9_rows.items()
    }

    fig, (ax_routes, ax_fallback) = paired_evaluation_figure()
    fig.subplots_adjust(wspace=0.45)

    for label, values in qec_path_latency.items():
        ax_routes.plot(
            routed_streams,
            [value / 1000 for value in values],
            label=label,
            color=runtime_colors[label],
            marker=runtime_markers[label],
            linestyle=runtime_linestyles[label],
            linewidth=LINE_WIDTH,
            markersize=2.4,
            markeredgecolor="black",
            markeredgewidth=0.35,
        )
    for label in backlog_growth_jobs:
        color = runtime_colors[label]
        marker = runtime_markers[label]
        linestyle = runtime_linestyles[label]
        values = [float("nan") if value is None else value
                  for value in backlog_growth_jobs[label]]
        ax_fallback.plot(
            fallback_streams,
            values,
            label=label,
            color=color,
            marker=marker,
            markevery=[i for i, value in enumerate(values) if -25 <= value <= 400],
            linestyle=linestyle,
            linewidth=LINE_WIDTH,
            markersize=2.4,
            markeredgecolor="black",
            markeredgewidth=0.35,
        )

    for ax in (ax_routes, ax_fallback):
        apply_paper_axis_style(
            ax,
            xlabel="Logical qubits",
            ylabel="p99 latency (µs)" if ax is ax_routes else "Backlog",
            grid_axis="both",
        )
        ax.set_xscale("log", base=2)

    ax_routes.set_xlim(0.9, 288)
    ax_routes.set_xticks([1, 4, 16, 64, 256])
    ax_routes.set_xticklabels(["1", "4", "16", "64", "256"])
    ax_fallback.set_xlim(0.9, 288)
    ax_fallback.set_xticks([1, 4, 16, 64, 256])
    ax_fallback.set_xticklabels(["1", "4", "16", "64", "256"])
    ax_routes.set_yscale("log")
    ax_routes.set_ylim(0.1, 20000)
    ax_routes.set_yticks([0.1, 1, 10, 100, 1000, 10000])
    ax_fallback.set_ylim(-25, 200)
    ax_fallback.set_yticks([0, 100, 200])
    # Split the backlog axis, retaining the actual high-load values above the detail view.
    backlog_box = ax_fallback.get_position()
    gap = 0.06 * backlog_box.height
    upper_height = 0.40 * backlog_box.height
    lower_height = backlog_box.height - upper_height - gap
    ax_fallback.set_position([backlog_box.x0, backlog_box.y0, backlog_box.width, lower_height])
    ax_backlog_high = fig.add_axes([backlog_box.x0, backlog_box.y0 + lower_height + gap,
                                   backlog_box.width, upper_height], sharex=ax_fallback)
    for label, values in backlog_growth_jobs.items():
        ax_backlog_high.plot(fallback_streams, values, color=runtime_colors[label],
                             linestyle=runtime_linestyles[label], linewidth=LINE_WIDTH)
        visible = [(x, value) for x, value in zip(fallback_streams, values)
                   if value is not None and 250 <= value <= 25000]
        ax_backlog_high.plot([x for x, _ in visible], [value for _, value in visible],
                             color=runtime_colors[label], marker=runtime_markers[label],
                             linestyle="none", markersize=2.4, clip_on=False, zorder=5,
                             markeredgecolor="black", markeredgewidth=0.35)
    apply_paper_axis_style(ax_backlog_high, grid_axis="both")
    ax_backlog_high.set_ylim(250, 25000)
    ax_backlog_high.set_yticks([10000, 20000])
    ax_backlog_high.set_yticklabels(["10k", "20k"])
    ax_backlog_high.tick_params(axis="x", which="both", bottom=False, top=False, labelbottom=False)
    ax_fallback.set_yticks([0, 100, 200])
    ax_fallback.set_ylabel("Backlog", labelpad=1)
    # Center the label over the full panel, including both sections and the gap.
    ax_fallback.yaxis.set_label_coords(-0.18, 0.5 * backlog_box.height / lower_height)
    ax_fallback.spines["top"].set_visible(False)
    ax_backlog_high.spines["bottom"].set_visible(False)
    # Point-sized markers keep both breaks identical despite unequal panel heights.
    # The omitted interval is 200–250 jobs; no data values are changed.
    for axis, y in [(ax_fallback, 1), (ax_backlog_high, 0)]:
        axis.plot([0.025, 0.975], [y, y], transform=axis.transAxes,
                  color="black", linewidth=0.4, clip_on=False, zorder=9)
        axis.plot([0, 1], [y, y], transform=axis.transAxes, linestyle="none",
                  marker=[(-1, -0.5), (1, 0.5)], markersize=4,
                  markeredgecolor="black", markeredgewidth=0.6,
                  clip_on=False, zorder=10)
    ax_routes.set_title("(a) p99 latency", pad=5, y=1.0)
    ax_backlog_high.set_title("(b) Backlog", pad=5, y=1.0)
    paired_evaluation_legend(fig, ax_routes)
    save_pdf(fig, out / "routing_fallback.pdf", fixed_canvas=True)




def logical_error_rate(figure8_data, decoder_only, out):
    """Fig. 8 from the workload model and the decoder-only LER."""
    capacity_styles = [
        ("Static", "Static Helios", pastel[0], "-", "o"),
        ("QShell", "QShell", pastel[1], "--", "s"),
        ("Ideal capacity", "Optimal", "black", ":", None),
    ]

    decoder_ci = {float(row["p"]): row for row in decoder_only["rows"]}


    def plot_decoder_confidence(ax, rows, xkey, log_floor):
        intervals = [decoder_ci[float(row["p"])] for row in rows]
        for row, interval in zip(rows, intervals):
            if (row["shots"] != interval["shots"] or
                    row["logical_failures"] != interval["failures"]):
                raise ValueError("decoder-only confidence interval does not match plotted outcomes")
        # Zero remains zero in the dataset; its confidence band extends to the
        # visible log-axis floor. No positive point estimate is substituted.
        ax.fill_between([row[xkey] for row in rows],
                        [max(log_floor, float(row["wilson95_lower"])) for row in intervals],
                        [float(row["wilson95_upper"]) for row in intervals],
                        color="black", alpha=0.18, linewidth=0, zorder=1)


    fig, axes = paired_evaluation_figure()
    for policy, label, color, linestyle, marker in capacity_styles:
        rows = sorted((r for r in figure8_data["top"]
                       if r["policy"] == policy and 1e-3 <= r["p"] <= 1e-2),
                      key=lambda r: r["p"])
        x = [r["p"] for r in rows]
        y = [r["ler_per_shot"] if r["logical_failures"] else float("nan") for r in rows]
        axes[0].plot(x, y,
            label=label, color=color, linestyle=linestyle, marker=marker, markersize=2.4,
            markeredgecolor="black", markeredgewidth=0.35, linewidth=LINE_WIDTH,
            clip_on=False)
        if policy == "Ideal capacity":
            plot_decoder_confidence(axes[0], rows, "p", 1e-5)
    axes[0].set_xscale("log")
    axes[0].set_yscale("log")
    axes[0].set_xlim(1e-3, 1e-2)
    axes[0].set_ylim(1e-5, 1)
    apply_paper_axis_style(axes[0], xlabel="Physical error rate", ylabel="LER per shot",
                           grid_axis="both")
    axes[0].set_title(r"(a) $d{=}9$, 64 logical qubits", pad=5, y=1.0)
    from matplotlib.ticker import FixedLocator, FixedFormatter, LogFormatterMathtext, LogLocator, NullFormatter
    axes[0].xaxis.set_major_locator(FixedLocator([1e-3, 3e-3, 1e-2]))
    axes[0].xaxis.set_major_formatter(FixedFormatter(
        [r"$10^{-3}$", r"$3\times10^{-3}$", r"$10^{-2}$"]))
    axes[0].xaxis.set_minor_formatter(NullFormatter())
    axes[0].yaxis.set_major_locator(FixedLocator([1e-5, 1e-4, 1e-3, 1e-2, 1e-1, 1]))
    axes[0].yaxis.set_major_formatter(LogFormatterMathtext(base=10))
    axes[0].yaxis.set_minor_formatter(NullFormatter())
    for policy, label, color, linestyle, marker in capacity_styles:
        rows = sorted((r for r in figure8_data["bottom"] if r["policy"] == policy), key=lambda r: r["patches"])
        axes[1].plot([r["patches"] for r in rows],
                     [r["ler_per_shot"] if r["logical_failures"] else float("nan") for r in rows], label=label,
                     color=color, linestyle=linestyle, linewidth=LINE_WIDTH,
                     marker=marker, markersize=2.4,
                     markeredgecolor="black", markeredgewidth=0.35)
        if policy == "Ideal capacity":
            plot_decoder_confidence(axes[1], rows, "patches", 0.1)
    axes[1].set_yscale("log")
    axes[1].set_ylim(0.1, 1.05)
    axes[1].yaxis.set_major_locator(FixedLocator([1e-1, 1]))
    axes[1].yaxis.set_major_formatter(LogFormatterMathtext(base=10))
    axes[1].yaxis.set_minor_locator(LogLocator(base=10, subs=range(2, 10)))
    axes[1].yaxis.set_minor_formatter(NullFormatter())
    apply_paper_axis_style(axes[1], xlabel="Logical qubits", grid_axis="both")
    axes[1].set_title(r"(b) $p=0.005$", pad=5, y=1.0)
    axes[1].set_xscale("log", base=2)
    axes[1].set_xlim(1, 256)
    axes[1].set_xticks([1, 4, 16, 64, 256])
    axes[1].set_xticklabels(["1", "4", "16", "64", "256"])
    axes[1].xaxis.set_minor_formatter(NullFormatter())
    qshell_load_rows = sorted((r for r in figure8_data["bottom"] if r["policy"] == "QShell"),
                              key=lambda r: r["patches"])
    qshell_rise = next((r["patches"] for r in qshell_load_rows
                        if r["ler_per_shot"] > decoder_ci[float(r["p"])]["ler_per_shot"]), None)
    if qshell_rise is not None:
        axes[1].axvline(qshell_rise, color="black", linestyle="--", linewidth=1.25, zorder=4)
        axes[1].annotate(f"{qshell_rise:g}", xy=(qshell_rise, 0.96),
                         xycoords=axes[1].get_xaxis_transform(), xytext=(-3, 0),
                         textcoords="offset points", ha="right", va="top", fontsize=6,
                         fontweight="bold", color="black")
    paired_evaluation_legend(fig, axes[1])
    save_pdf(fig, out / "logical_error_rate.pdf", fixed_canvas=True)
