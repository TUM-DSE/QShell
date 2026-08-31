"""Generate QShell evaluation figures from the immutable result bundle.

The visual style is adapted from the paper plotting script, but this QShell-owned
copy reads only generated simulator results and does not modify the paper tree.
"""

import json
import os
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib import font_manager

from common import (
    BAR_ALPHA,
    BAR_EDGECOLOR,
    BORDER_LINE_WIDTH,
    GRID_ALPHA,
    GRID_LINE_WIDTH,
    HATCHES,
    LINE_WIDTH,
    PALETTE_PASTEL,
    create_figure,
)

RESULT_ROOT = Path(os.environ["QSHELL_EVALUATION_RESULTS"])
OUTPUT_DIR = Path(os.environ.get("QSHELL_EVALUATION_OUTPUT", "."))
OUTPUT_DIR.mkdir(parents=True, exist_ok=True)

pastel = PALETTE_PASTEL
fixed_metadata = {"CreationDate": None}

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


def load_plot_data(name):
    with (RESULT_ROOT / "plot-data" / name).open(encoding="utf-8") as source:
        return json.load(source)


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


def add_direction_label(ax, text):
    ax.text(
        0.5,
        1.005,
        text,
        transform=ax.transAxes,
        ha="center",
        va="bottom",
        color="#1155cc",
        fontsize=5,
        fontweight="bold",
    )


def save_pdf(fig, filename):
    fig.savefig(OUTPUT_DIR / filename, bbox_inches="tight", metadata=fixed_metadata)
    plt.close(fig)


def result_index(bundle, *keys):
    index = {}
    for result in bundle["results"]:
        identity = tuple(result[key] for key in keys)
        if identity in index:
            raise ValueError(f"duplicate result identity: {identity}")
        index[identity] = result
    return index


workload_names = ["low", "nominal", "overload"]
workload_titles = ["Low (0.5×)", "Nominal (1×)", "Overload (2×)"]
policy_order = ["static", "generic", "qshell", "qshell-timeshare", "qshell-fallback"]
policy_labels = ["Static", "Generic", "QShell", "+Timeshare", "+Fallback"]
policy_colors = {
    "static": pastel[0],
    "generic": pastel[4],
    "qshell": pastel[1],
    "qshell-timeshare": pastel[2],
    "qshell-fallback": pastel[3],
}
policy_hatches = {
    "static": HATCHES[1],
    "generic": HATCHES[4],
    "qshell": HATCHES[2],
    "qshell-timeshare": HATCHES[3],
    "qshell-fallback": HATCHES[0],
}

dynamic = result_index(load_plot_data("dynamic.json"), "workload", "policy")

# QEC-path latency under dynamic load. A logarithmic axis keeps the admitted
# low-latency paths visible next to overloaded Static tails.
fig, axes = plt.subplots(1, 3, figsize=(6.8, 1.25), sharey=True)
fig.subplots_adjust(left=0.075, right=0.99, bottom=0.40, top=0.86, wspace=0.10)
for ax, workload, title in zip(axes, workload_names, workload_titles):
    x_positions = list(range(len(policy_order)))
    means = [
        dynamic[(workload, policy)]["latency_ns"]["mean"] / 1000
        for policy in policy_order
    ]
    p99s = [
        dynamic[(workload, policy)]["latency_ns"]["p99"] / 1000
        for policy in policy_order
    ]
    for offset, series, values in [
        (-0.18, "Average", means),
        (0.18, "p99", p99s),
    ]:
        ax.bar(
            [x + offset for x in x_positions],
            values,
            width=0.34,
            label=series,
            color=pastel[2] if series == "Average" else pastel[3],
            hatch=HATCHES[2] if series == "Average" else HATCHES[3],
            edgecolor=BAR_EDGECOLOR,
            linewidth=BORDER_LINE_WIDTH,
            alpha=BAR_ALPHA,
        )
    ax.axhline(1, color="red", linestyle=":", linewidth=LINE_WIDTH)
    ax.set_yscale("log")
    ax.set_ylim(0.1, 200)
    apply_paper_axis_style(
        ax,
        ylabel="Latency (µs)" if workload == "low" else None,
        grid_axis="y",
    )
    ax.spines["top"].set_visible(False)
    ax.spines["right"].set_visible(False)
    ax.set_title(title, fontsize=7, pad=2, y=1.13)
    ax.set_xticks(x_positions)
    ax.set_xticklabels(policy_labels, rotation=25, ha="right")
axes[0].legend(loc="upper left", frameon=False, fontsize=5, handlelength=0.9)
axes[-1].text(4.45, 1.08, "1 µs", color="red", ha="right", va="bottom", fontsize=6)
add_direction_label(axes[1], r"Lower is better $\downarrow$")
save_pdf(fig, "dynamic_workload_latency.pdf")

# Offered-work deadline miss rate, including rejected or otherwise unserved
# rounds, uses the denominator recorded by each generated scenario.
fig, ax = create_figure(
    ax_width=3.25, ax_height=1.10, top_margin=0.22, bottom_margin=0.42
)
bar_width = 0.15
scenario_positions = list(range(len(workload_names)))
for policy_index, policy in enumerate(policy_order):
    values = []
    for workload in workload_names:
        result = dynamic[(workload, policy)]
        values.append(
            100 * result["rounds"]["deadline_misses"] / result["rounds"]["offered"]
        )
    offset = (policy_index - 2) * bar_width
    ax.bar(
        [x + offset for x in scenario_positions],
        values,
        width=bar_width,
        label=policy_labels[policy_index],
        color=policy_colors[policy],
        hatch=policy_hatches[policy],
        edgecolor=BAR_EDGECOLOR,
        linewidth=BORDER_LINE_WIDTH,
        alpha=BAR_ALPHA,
    )
apply_paper_axis_style(ax, ylabel="Deadline misses (%)", grid_axis="y")
ax.spines["top"].set_visible(False)
ax.spines["right"].set_visible(False)
ax.set_xticks(scenario_positions)
ax.set_xticklabels(workload_titles)
ax.set_ylim(0, 100)
ax.set_yticks(range(0, 101, 20))
ax.legend(
    loc="lower center",
    bbox_to_anchor=(0.5, 1.10),
    ncol=5,
    frameon=False,
    fontsize=5,
    handlelength=0.9,
    columnspacing=0.7,
)
add_direction_label(ax, r"Lower is better $\downarrow$")
save_pdf(fig, "dynamic_workload_deadline_misses.pdf")

# Waiting-record backlog for the common overload trace.
backlog = result_index(load_plot_data("backlog.json"), "policy")
line_markers = {
    "static": "o",
    "generic": "v",
    "qshell": "s",
    "qshell-timeshare": "^",
    "qshell-fallback": "D",
}
line_styles = {
    "static": "-",
    "generic": "--",
    "qshell": "-.",
    "qshell-timeshare": ":",
    "qshell-fallback": "-",
}
backlog_lines = {}
for policy in policy_order:
    samples = backlog[(policy,)]["backlog"]
    peak_by_round = {}
    for sample in samples:
        round_index = sample["time_ns"] // 1000
        peak_by_round[round_index] = max(
            peak_by_round.get(round_index, 0), sample["queued_rounds"]
        )
    rounds = sorted(peak_by_round)
    backlog_lines[policy] = (
        rounds,
        [peak_by_round[round_index] for round_index in rounds],
    )

fig, (ax_high, ax_low) = plt.subplots(
    2,
    1,
    figsize=(3.35, 1.85),
    sharex=True,
    gridspec_kw={"height_ratios": [1.15, 0.75]},
)
fig.subplots_adjust(left=0.16, right=0.99, bottom=0.24, top=0.84, hspace=0.08)
for ax in (ax_high, ax_low):
    for policy, label in zip(policy_order, policy_labels):
        rounds, queued = backlog_lines[policy]
        ax.plot(
            rounds,
            queued,
            label=label,
            color=policy_colors[policy],
            marker=line_markers[policy],
            markevery=max(1, len(rounds) // 18),
            linestyle=line_styles[policy],
            linewidth=LINE_WIDTH,
            markersize=2.4,
            markeredgecolor="black",
            markeredgewidth=0.35,
        )
    apply_paper_axis_style(ax, grid_axis="both")
    ax.set_xlim(left=0)

ax_high.set_yscale("log")
ax_high.set_ylim(10, 2000)
ax_high.set_yticks([10, 100, 1000])
ax_high.spines["bottom"].set_visible(False)
ax_high.tick_params(axis="x", which="both", bottom=False, labelbottom=False)
ax_low.set_ylim(-0.1, 2)
ax_low.set_yticks([0, 1, 2])
ax_low.spines["top"].set_visible(False)
ax_low.set_xlabel("QEC rounds")
fig.text(
    0.035,
    0.52,
    "Queued syndrome rounds",
    rotation="vertical",
    va="center",
    fontsize=7,
)
add_direction_label(ax_high, r"Lower is better $\downarrow$")
ax_high.legend(
    loc="lower center",
    bbox_to_anchor=(0.5, 1.10),
    ncol=5,
    frameon=False,
    fontsize=5,
    handlelength=1.0,
    columnspacing=0.45,
)
ax_low.text(
    0.98,
    0.12,
    "Generic/QShell/Timeshare: 0",
    transform=ax_low.transAxes,
    ha="right",
    va="bottom",
    fontsize=5,
)
break_size = 0.012
break_style = {"color": "black", "clip_on": False, "linewidth": 0.6}
ax_high.plot(
    (-break_size, +break_size),
    (-break_size, +break_size),
    transform=ax_high.transAxes,
    **break_style,
)
ax_high.plot(
    (1 - break_size, 1 + break_size),
    (-break_size, +break_size),
    transform=ax_high.transAxes,
    **break_style,
)
ax_low.plot(
    (-break_size, +break_size),
    (1 - break_size, 1 + break_size),
    transform=ax_low.transAxes,
    **break_style,
)
ax_low.plot(
    (1 - break_size, 1 + break_size),
    (1 - break_size, 1 + break_size),
    transform=ax_low.transAxes,
    **break_style,
)
save_pdf(fig, "dynamic_workload_backlog.pdf")

# Fixed-capacity admission and fallback protection under offered load. Rejected
# work remains visible in both panels instead of disappearing from a
# completed-work latency percentile.
routing = result_index(load_plot_data("routing.json"), "experiment", "contexts")
routed_contexts = [1, 2, 4, 8, 16, 32, 64]
admission_series = {
    "Dedicated": "dedicated",
    "Time-shared": "timeshared",
    "Fallback": "fallback",
}
runtime_colors = {
    "Dedicated": pastel[1],
    "Time-shared": pastel[3],
    "Fallback": pastel[2],
}
runtime_markers = {"Dedicated": "s", "Time-shared": "D", "Fallback": "^"}
runtime_linestyles = {"Dedicated": "--", "Time-shared": ":", "Fallback": "-."}
fallback_contexts = [8, 16, 32, 48, 64]

fig, (ax_admission, ax_fallback) = plt.subplots(1, 2, figsize=(3.4, 1.35), sharey=True)
fig.subplots_adjust(left=0.125, right=0.99, bottom=0.28, top=0.78, wspace=0.10)
for label, experiment in admission_series.items():
    values = [
        100
        * routing[(experiment, contexts)]["requests"]["admitted"]
        / routing[(experiment, contexts)]["requests"]["total"]
        for contexts in routed_contexts
    ]
    ax_admission.plot(
        routed_contexts,
        values,
        label=label,
        color=runtime_colors[label],
        marker=runtime_markers[label],
        linestyle=runtime_linestyles[label],
        linewidth=LINE_WIDTH,
        markersize=2.2,
        markeredgecolor="black",
        markeredgewidth=0.35,
    )
for label, experiment, color, marker, linestyle in [
    ("Without fallback", "without-fallback", pastel[3], "D", ":"),
    ("With fallback", "with-fallback", pastel[2], "^", "-."),
]:
    values = []
    for contexts in fallback_contexts:
        result = routing[(experiment, contexts)]
        values.append(
            100
            * (result["rounds"]["offered"] - result["rounds"]["deadline_misses"])
            / result["rounds"]["offered"]
        )
    ax_fallback.plot(
        fallback_contexts,
        values,
        label=label,
        color=color,
        marker=marker,
        linestyle=linestyle,
        linewidth=LINE_WIDTH,
        markersize=2.2,
        markeredgecolor="black",
        markeredgewidth=0.35,
    )
for ax in (ax_admission, ax_fallback):
    apply_paper_axis_style(
        ax,
        xlabel="Offered decode contexts",
        ylabel="Fraction of offered load (%)" if ax is ax_admission else None,
        grid_axis="both",
    )
    ax.set_xscale("log", base=2)
    ax.set_ylim(0, 105)
    ax.set_yticks(range(0, 101, 25))
    ax.legend(
        loc="lower center",
        bbox_to_anchor=(0.5, 1.25),
        ncol=3 if ax is ax_admission else 2,
        frameon=False,
        fontsize=4.5,
        handlelength=1.2,
        columnspacing=0.5,
    )
ax_admission.set_xlim(0.9, 72)
ax_admission.set_xticks([1, 4, 16, 64])
ax_admission.set_xticklabels(["1", "4", "16", "64"])
ax_admission.set_title("Admitted contexts (10 slots)", fontsize=6, pad=2, y=1.13)
ax_fallback.set_xlim(7, 72)
ax_fallback.set_xticks([8, 16, 32, 64])
ax_fallback.set_xticklabels(["8", "16", "32", "64"])
ax_fallback.set_title(
    "Deadline satisfaction after primary failure", fontsize=6, pad=2, y=1.13
)
add_direction_label(ax_admission, r"Higher is better $\uparrow$")
add_direction_label(ax_fallback, r"Higher is better $\uparrow$")
save_pdf(fig, "routing_fallback.pdf")
