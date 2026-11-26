"""Builds the two images used in the README and the portfolio.

    python scripts/make_images.py

Numbers in the chart are the ones measured in the real project (README,
"Results at a glance"), not the reproduction in results/.
"""
from pathlib import Path

import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch

OUT = Path(__file__).resolve().parent.parent / "images"
OUT.mkdir(exist_ok=True)

SURFACE = "#fcfcfb"
INK = "#0b0b0b"
INK_2 = "#52514e"
MUTED = "#8a8984"
GRID = "#e4e3de"
BEFORE = "#2a78d6"  # categorical slot 1
AFTER = "#eb6834"   # categorical slot 2

plt.rcParams.update({
    "font.family": "DejaVu Sans",
    "font.size": 10,
    "text.color": INK,
    "axes.edgecolor": GRID,
    "axes.labelcolor": INK_2,
    "xtick.color": INK_2,
    "ytick.color": INK,
})


# ---------------------------------------------------------------- chart
def chart():
    rows = [  # label, before, after, change
        ("Search by tag", 467.71, 10.18, "46× faster"),
        ("Community feed", 45.65, 0.46, "99× faster"),
        ("Community feed, page 100\n(OFFSET pagination)", 46.37, 5.19, "9× faster"),
        ("Community feed, page 100\n(cursor pagination, new)", None, 0.62, "new"),
    ]
    fig, ax = plt.subplots(figsize=(8, 6), dpi=200)
    fig.patch.set_facecolor(SURFACE)
    ax.set_facecolor(SURFACE)

    ys = list(range(len(rows)))[::-1]
    for y, (label, before, after, change) in zip(ys, rows):
        if before is not None:
            ax.plot([after, before], [y, y], color=GRID, lw=2, zorder=1, solid_capstyle="round")
            ax.scatter(before, y, s=90, color=BEFORE, zorder=3, edgecolors=SURFACE, linewidths=2)
            ax.annotate(f"{before:g} ms", (before, y), xytext=(0, 11), textcoords="offset points",
                        ha="center", fontsize=9, color=INK_2)
        ax.scatter(after, y, s=90, color=AFTER, zorder=3, edgecolors=SURFACE, linewidths=2)
        ax.annotate(f"{after:g} ms", (after, y), xytext=(0, 11), textcoords="offset points",
                    ha="center", fontsize=9, color=INK_2)
        ax.annotate(change, (1, y), xycoords=("axes fraction", "data"), xytext=(10, 0),
                    textcoords="offset points", va="center", fontsize=10, fontweight="bold", color=INK)

    ax.set_xscale("log")
    ax.set_xlim(0.2, 1000)
    ax.set_xticks([0.3, 1, 3, 10, 30, 100, 300, 1000])
    ax.set_xticklabels(["0.3", "1", "3", "10", "30", "100", "300", "1,000"])
    ax.set_xlabel("Milliseconds, median of 8 runs (log scale)")
    ax.set_yticks(ys)
    ax.set_yticklabels([r[0] for r in rows])
    ax.set_ylim(-0.6, len(rows) - 0.4)
    ax.grid(axis="x", color=GRID, lw=0.8)
    ax.set_axisbelow(True)
    for side in ("top", "right", "left"):
        ax.spines[side].set_visible(False)
    ax.tick_params(axis="y", length=0)

    fig.text(0.03, 0.955, "Rewriting row level security: same rows, a fraction of the time",
             fontsize=13, fontweight="bold")
    fig.text(0.03, 0.915, "Read latency as a signed-in user · PostgreSQL · synthetic volume of "
             "15k users, 25k questions, 70k answers", fontsize=9, color=INK_2)
    for x, color, text in ((0.03, BEFORE, "Before (per-row policy functions)"),
                           (0.40, AFTER, "After (sets computed once per statement)")):
        fig.patches.append(FancyBboxPatch((x, 0.868), 0.014, 0.019, boxstyle="round,pad=0,rounding_size=0.004",
                                          transform=fig.transFigure, color=color))
        fig.text(x + 0.022, 0.871, text, fontsize=9, color=INK_2)

    fig.subplots_adjust(left=0.30, right=0.84, top=0.83, bottom=0.10)
    fig.savefig(OUT / "before_after.png", facecolor=SURFACE)
    plt.close(fig)


# ---------------------------------------------------------------- data model
TABLES = {
    # name: (x, y, [(column, type, key)])
    "user_blocks": (0.4, 6.2, [("blocker_id", "uuid", "PK FK"), ("blocked_id", "uuid", "PK FK")]),
    "profiles": (5.0, 5.4, [("id", "uuid", "PK"), ("username", "text", "UK"),
                            ("display_name", "text", ""), ("knowledge_area", "text", "")]),
    "community_members": (9.6, 5.8, [("community_id", "uuid", "PK FK"), ("user_id", "uuid", "PK FK"),
                                     ("role", "enum", "")]),
    "communities": (14.2, 5.4, [("id", "uuid", "PK"), ("slug", "text", "UK"),
                                ("visibility", "enum", ""), ("member_count", "int", "")]),
    "answer_likes": (0.4, 0.9, [("answer_id", "uuid", "PK FK"), ("user_id", "uuid", "PK FK")]),
    "answers": (5.0, 0.6, [("id", "uuid", "PK"), ("question_id", "uuid", "FK"),
                           ("community_id", "uuid", "FK"), ("author_id", "uuid", "FK")]),
    "questions": (9.6, 0.0, [("id", "uuid", "PK"), ("forum_id", "uuid", "FK"),
                             ("community_id", "uuid", "FK"), ("author_id", "uuid", "FK"),
                             ("tags", "text[]", ""), ("last_activity_at", "timestamptz", "")]),
    "forums": (14.2, 0.9, [("id", "uuid", "PK"), ("community_id", "uuid", "FK"), ("slug", "text", "")]),
}
W, HEAD, ROW = 3.9, 0.55, 0.42


def box_geometry(name):
    x, y, cols = TABLES[name]
    h = HEAD + ROW * len(cols) + 0.12
    return x, y, W, h


def anchor(name, side):
    x, y, w, h = box_geometry(name)
    return {"left": (x, y + h / 2), "right": (x + w, y + h / 2),
            "top": (x + w / 2, y + h), "bottom": (x + w / 2, y)}[side]


def data_model():
    fig, ax = plt.subplots(figsize=(9.6, 5.2), dpi=200)
    fig.patch.set_facecolor(SURFACE)
    ax.set_facecolor(SURFACE)
    ax.set_xlim(0, 18.5)
    ax.set_ylim(-0.3, 9.2)
    ax.axis("off")

    edges = [  # (one, side, many, side)
        ("profiles", "left", "user_blocks", "right"),
        ("profiles", "right", "community_members", "left"),
        ("communities", "left", "community_members", "right"),
        ("communities", "bottom", "forums", "top"),
        ("forums", "left", "questions", "right"),
        ("questions", "left", "answers", "right"),
        ("answers", "left", "answer_likes", "right"),
        ("profiles", "bottom", "answers", "top"),
        ("profiles", "bottom", "questions", "top"),
        ("profiles", "bottom", "answer_likes", "top"),
    ]
    for one, s1, many, s2 in edges:
        (x1, y1), (x2, y2) = anchor(one, s1), anchor(many, s2)
        ax.plot([x1, x2], [y1, y2], color=MUTED, lw=1.2, zorder=1)
        # "1" near the parent, "N" near the child
        ax.text(x1 + (x2 - x1) * 0.12, y1 + (y2 - y1) * 0.12 + 0.12, "1", fontsize=7.5, color=INK_2,
                ha="center", zorder=2)
        ax.text(x1 + (x2 - x1) * 0.88, y1 + (y2 - y1) * 0.88 + 0.12, "N", fontsize=7.5, color=INK_2,
                ha="center", zorder=2)

    for name, (x, y, cols) in TABLES.items():
        _, _, w, h = box_geometry(name)
        ax.add_patch(FancyBboxPatch((x, y), w, h, boxstyle="round,pad=0,rounding_size=0.12",
                                    facecolor="white", edgecolor="#c9c8c2", lw=1, zorder=3))
        ax.add_patch(FancyBboxPatch((x, y + h - HEAD), w, HEAD, boxstyle="round,pad=0,rounding_size=0.12",
                                    facecolor=BEFORE, edgecolor=BEFORE, lw=1, zorder=4))
        ax.text(x + 0.18, y + h - HEAD / 2, name, va="center", fontsize=9.5, fontweight="bold",
                color="white", zorder=5)
        for i, (col, typ, key) in enumerate(cols):
            cy = y + h - HEAD - ROW * (i + 0.5) - 0.04
            ax.text(x + 0.18, cy, col, va="center", fontsize=8, color=INK, zorder=5,
                    fontweight="bold" if "PK" in key else "normal")
            ax.text(x + w - 0.18, cy, f"{typ}  {key}".strip(), va="center", ha="right", fontsize=7,
                    color=INK_2, zorder=5)

    ax.text(0.4, 8.75, "Core data model (8 of 20 tables)", fontsize=13, fontweight="bold")
    ax.text(0.4, 8.3, "Every content row carries community_id so read policies need no join; "
            "author_id becomes null when an account is deleted.", fontsize=8.5, color=INK_2)
    fig.subplots_adjust(left=0.01, right=0.99, top=0.99, bottom=0.01)
    fig.savefig(OUT / "data_model.png", facecolor=SURFACE)
    plt.close(fig)


chart()
data_model()
print("Saved:", OUT / "before_after.png", OUT / "data_model.png")
