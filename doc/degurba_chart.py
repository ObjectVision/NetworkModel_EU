# Bar charts of mean travel time per resident by degree of urbanisation, today vs S1 vs S2,
# summed over all areas, one chart per travel-cost function, for the DEGURBA slide of the
# deck (build_deck.mjs degurbaSlide). Reads doc/degurba_gains.csv (degurba_gains.py).
#
#   python degurba_chart.py
import csv, os
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

HERE = os.path.dirname(os.path.abspath(__file__))
CLASSES = ["Cities", "Towns and suburbs", "Villages", "Sparse rural", "All classes"]
LABEL = {"Cities": "Cities", "Towns and suburbs": "Towns and\nsuburbs", "Villages": "Villages",
         "Sparse rural": "Sparse rural", "All classes": "All\nresidents"}
# today is context (grey); S1 keeps the deck's S1 blue; S2 takes the deck's amber, because the
# deck's S2 purple cannot be told from that blue under deuteranopia (validated pair: blue/amber)
SERIES = [("base", "today", "#B8C2CC"), ("s1", "S1 · same number of locations", "#0B6E99"),
          ("s2", "S2 · same total travel cost", "#E8A33D")]
INK, MUTED, GRID = "#12233A", "#5B6B7B", "#E3E8EE"

plt.rcParams.update({"font.family": "DejaVu Sans", "font.size": 8.5})


def main():
    rows = list(csv.DictReader(open(os.path.join(HERE, "degurba_gains.csv"), encoding="utf-8")))
    for fn in ("LINEAR", "LOGISTIC"):
        r = {x["degurba"]: x for x in rows if x["func"] == fn and x["scope"] == "All areas"}
        fig, ax = plt.subplots(figsize=(5.85, 3.2), dpi=200)
        bw, gap = 0.26, 0.02
        xs = [i + (0.35 if c == "All classes" else 0) for i, c in enumerate(CLASSES)]
        for k, (key, lab, col) in enumerate(SERIES):
            vals = [float(r[c]["mean_t_" + ("base" if key == "base" else key.upper())]) for c in CLASSES]
            pos = [x + (k - 1) * (bw + gap) for x in xs]
            ax.bar(pos, vals, width=bw, color=col, label=lab, zorder=3)
            for p_, v in zip(pos, vals):
                ax.text(p_, v + 0.12, f"{v:.1f}", ha="center", va="bottom", fontsize=6.8, color=INK)
        ax.axvline((xs[3] + xs[4]) / 2, color=GRID, lw=1, zorder=1)
        ax.set_xticks(xs)
        ax.set_xticklabels([LABEL[c] for c in CLASSES], color=INK)
        ax.set_ylabel("mean travel time per resident (min)", color=MUTED, fontsize=8)
        ax.set_ylim(0, max(float(r[c]["mean_t_base"]) for c in CLASSES) * 1.18)
        ax.yaxis.grid(True, color=GRID, lw=0.8, zorder=0)
        for s in ("top", "right", "left"):
            ax.spines[s].set_visible(False)
        ax.spines["bottom"].set_color("#9AA7B4")
        ax.tick_params(axis="y", colors=MUTED, length=0)
        ax.tick_params(axis="x", length=0)
        ax.set_title(f"{fn} travel cost", loc="left", fontsize=10, fontweight="bold", color=INK)
        ax.legend(loc="upper left", frameon=False, fontsize=7.5)
        fig.tight_layout()
        out = os.path.join(HERE, "charts", f"degurba_{fn}.png")
        fig.savefig(out)
        plt.close(fig)
        print("wrote", out)


if __name__ == "__main__":
    main()
