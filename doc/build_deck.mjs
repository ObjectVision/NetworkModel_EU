// Assemble the lambda-sweep region slides from doc/deck_data.json + the matplotlib
// charts in doc/charts/ (rendered by build_charts.py).
// Each region slide: header, baseline strip, two embedded charts (LINEAR | LOGISTIC),
// an S1/S2 stats table, and a closing LINEAR-vs-LOGISTIC summary slide.
//
//   node build_deck.mjs [--only FR1] [--no-summary] [--out region_summary.pptx]
//
import pptxgen from "pptxgenjs";
import { readFileSync, existsSync, writeFileSync } from "fs";
import { fileURLToPath } from "url";
import { dirname, join } from "path";

const __dir = dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const only = args.includes("--only") ? args[args.indexOf("--only") + 1] : null;
const outName = args.includes("--out") ? args[args.indexOf("--out") + 1] : "region_summary.pptx";
const data = JSON.parse(readFileSync(join(__dir, "deck_data.json"), "utf-8"));
// frontier_metrics.py interp3: per region and function the cross-lambda (the λ at the
// balanced-improvement crossing), for the two λ tables
const metricsPath = join(__dir, "frontier_metrics_interp3.json");
const METRICS = existsSync(metricsPath) ? JSON.parse(readFileSync(metricsPath, "utf-8")) : {};
const crossLambda = (reg, fn) => { const m = METRICS[reg] && METRICS[reg][fn]; return m && m.lambda_cross != null ? m.lambda_cross : null; };
// all-areas aggregate (build_charts.py) and the travel time per degree of urbanisation (degurba_gains.py)
const aggPath = join(__dir, "agg_data.json");
const AGG = existsSync(aggPath) ? JSON.parse(readFileSync(aggPath, "utf-8")) : null;
const degPath = join(__dir, "degurba_gains.csv");
const DEG = existsSync(degPath) ? readFileSync(degPath, "utf-8").split(/\r?\n/).filter((l) => l.trim()).slice(1).map((l) => {
  const [func, scope, degurba, pop, base, s1, s2] = l.split(",");
  return { func, scope, degurba, pop: +pop, base: +base, s1: +s1, s2: +s2 };
}) : null;

// The areas: every entry with sweeps of its own (an entry summed from NUTS-1 regions has
// none), and the disjoint ones the aggregate sums (country-level Poland overlaps its regions).
const SWEPT = data.filter((e) => !e.aggregated_from);
const DISJOINT = SWEPT.filter((e) => e.region !== "Poland_sweep");
const SUMMED = data.filter((e) => e.aggregated_from);                      // France, Italy, ... as sums of their NUTS-1 regions
const listAnd = (xs) => (xs.length < 2 ? xs.join("") : xs.slice(0, -1).join(", ") + " and " + xs[xs.length - 1]);
const DECK_MONTH = new Date().toLocaleString("en-GB", { month: "long", year: "numeric" });
const nf0 = (v) => Math.round(v).toLocaleString("en-US");
// S1/S2 pinning (#52), over every sweep: S1 against today's count, S2 against today's travel
const SWEEPS = SWEPT.flatMap((e) => Object.values(e.func)).filter((F) => F.scen && F.scen.S1 && F.scen.S2);
const s1off = (F) => Math.abs(F.scen.S1.n_open - F.baseline.cells), s2off = (F) => Math.abs(F.scen.S2.multi / F.baseline.cost - 1);
const PIN = {
  n: SWEEPS.length,
  s1tight: SWEEPS.filter((F) => s1off(F) <= Math.max(1, 0.002 * F.baseline.cells)).length,
  s1pct: SWEEPS.filter((F) => s1off(F) <= Math.max(1, 0.01 * F.baseline.cells)).length,   // check_s1s2.py's rule
  s2tight: SWEEPS.filter((F) => s2off(F) <= 0.002).length,
  s2pct: SWEEPS.filter((F) => s2off(F) <= 0.01).length,
};
const pinText = () => (PIN.s1pct === PIN.n && PIN.s2pct === PIN.n
  ? `in all ${PIN.n} sweeps S1 is within 1% (or one location) of today's count and S2 within 1% of today's travel (within max(1, 0.2%) and 0.2% in ${PIN.s1tight} and ${PIN.s2tight} of them)`
  : `S1 is within 1% (or one location) of today's count in ${PIN.s1pct} of ${PIN.n} sweeps and S2 within 1% of today's travel in ${PIN.s2pct}`);

// ---- page numbers ------------------------------------------------------------
// The texts refer to this deck's own slides by page. merge_deck.ps1 orders the slides as:
// title, agenda, the descriptive tables, four model slides, the base deck's scenario slide,
// multistart, the base deck's Pareto and integrality slides, the cap ladder; then the region
// slides and the rest in the order of the calls at the bottom of this file, and
// rebuild_analysis_slides.ps1 appends its 14 analysis slides after the terminology slide.
// The numbers, and the markers merge_deck.ps1 moves the slides by, go to deck_pages.json.
const DESC_MAX_ROWS = 26;   // rows of one descriptives table that still read at 8.5 pt
const DESC_COUNTRIES = new Set(["Austria", "Belgium", "Bulgaria", "Croatia", "Czechia", "Denmark", "Estonia", "Finland", "France", "Hungary", "Iceland", "Ireland", "Italy", "Latvia", "Lithuania", "Luxembourg", "Netherlands", "Norway", "Poland", "Portugal", "Romania", "Slovenia", "Spain", "Sweden"]);
// A descriptives CSV as parts of whole countries (a country row and its NUTS1 rows) of at most
// DESC_MAX_ROWS rows each; a part's subtitle names the NUTS1 prefixes in it.
// PGEU, the source of the Spanish pharmacy data, requires this disclaimer, verbatim, with every
// result that uses them (OECD mail of 18 Dec 2026); it goes top right on each such slide,
// on the eyebrow line, where every generated slide has room.
const PGEU_NOTE = "Spanish pharmacy data (PGEU): “Although this information is based on public sources, it is the result of cross-referencing various databases at a specific point in time and therefore represents a snapshot; as such, we cannot guarantee that it is fully up to date.”";
const isES = (name) => name === "Spain" || /^ES\d$/.test(name || "");
function pgeuNote(slide, dark = false) {
  slide.addText(PGEU_NOTE, { x: 5.9, y: 0.06, w: 7.1, h: 0.36, fontSize: 6.5, italic: true, align: "right", valign: "top",
    color: dark ? "AEB8C2" : "7A8794", fontFace: "Calibri", margin: 0 });
}

function descParts(csvName) {
  const csv = join(__dir, csvName);
  if (!existsSync(csv)) return [];
  const lines = readFileSync(csv, "utf-8").split(/\r?\n/).filter((l) => l.trim());
  if (lines.length < 2) return [];
  const ix = {}; lines[0].split(",").forEach((h, i) => (ix[h] = i));
  const blocks = [];
  for (const r of lines.slice(1).map((l) => l.split(","))) {
    if (DESC_COUNTRIES.has(r[ix.study_area]) || !blocks.length) blocks.push([r]); else blocks[blocks.length - 1].push(r);
  }
  const parts = [];
  for (const bl of blocks) {
    const last = parts[parts.length - 1];
    if (last && last.length + bl.length <= DESC_MAX_ROWS) last.push(...bl); else parts.push([...bl]);
  }
  return parts.map((rows) => {
    const codes = [...new Set(rows.map((r) => r[ix.study_area]).filter((s) => !DESC_COUNTRIES.has(s)).map((s) => s.slice(0, 2)))];
    return { csvName, ix, rows, subtitle: codes.length ? `— key NUTS1 regions (${codes.join(" / ")})` : "— per country" };
  });
}
const DESC = ["pharm", "loc"].flatMap((view) => ["pharmacy_descriptives.csv", "pharmacy_descriptives_nuts1.csv"].flatMap((f) => descParts(f).map((part) => ({ view, part }))));
const DESC_EYEBROW = { pharm: "BASELINE · RESIDENTS PER PHARMACY", loc: "BASELINE · RESIDENTS PER 1 KM² LOCATION" };
// the NUTS-1 λ tables: the summed countries in data order, packed into slides of at most 24 rows
const NUTS_TABLES = [];
for (const c of SUMMED) {
  const last = NUTS_TABLES[NUTS_TABLES.length - 1];
  if (last && last.n + c.aggregated_from.length <= 24) { last.parts.push(...c.aggregated_from); last.n += c.aggregated_from.length; last.codes.push(c.aggregated_from[0].slice(0, 2)); }
  else NUTS_TABLES.push({ parts: [...c.aggregated_from], n: c.aggregated_from.length, codes: [c.aggregated_from[0].slice(0, 2)] });
}
const mapsPath = (e) => join(__dir, "charts", `maps_${e.region}_LINEAR.png`);
const PG = {};
{
  let pg = 1;
  PG.title = pg++; PG.agenda = pg++;
  PG.desc = [pg, pg + DESC.length - 1]; pg += DESC.length;
  PG.opt = pg++; PG.scope = pg++; PG.choice = pg++; PG.tangent = pg++;
  PG.scenBase = pg++; PG.multistart = pg++; PG.pareto = pg++; PG.integrality = pg++;
  PG.cap = pg; if (existsSync(join(__dir, "cap_results_Netherlands.csv"))) pg++;
  const nReg = SWEPT.length + SWEPT.filter((e) => existsSync(mapsPath(e))).length;
  PG.regions = [pg, pg + nReg - 1]; pg += nReg;
  PG.agg = pg; if (AGG && AGG.LINEAR && AGG.LOGISTIC) pg++;
  PG.degurba = [pg, pg + 1]; if (DEG) pg += 2;
  PG.tables = [pg, pg + NUTS_TABLES.length]; pg += 1 + NUTS_TABLES.length;
  PG.summary = pg++; PG.roadmap = pg++; PG.logistic = pg++; PG.term = pg++;
  const a = pg;   // the analysis slides, in the order of rebuild_analysis_slides.ps1
  PG.laxis = [a, a + 1]; PG.cloud = [a + 2, a + 3]; PG.rankCross = [a + 4, a + 5]; PG.xmap = [a + 6, a + 7];
  PG.scatter = [a + 8, a + 9]; PG.rect = [a + 10, a + 13]; PG.last = a + 13;
}
const pr = (r) => (Array.isArray(r) ? (r[0] === r[1] ? `p${r[0]}` : `p${r[0]}–${r[1]}`) : `p${r}`);

// ---- palette ----------------------------------------------------------------
const INK = "12233A", NAVY = "1C3D5A", MULTI = "0B6E99", RELAX = "9AA7B4";
const BASE = "5B6B7B", PANEL = "F2F5F8", MUTED = "5B6B7B", TOPP = "E8A33D";

const pptx = new pptxgen();
pptx.defineLayout({ name: "W", width: 13.333, height: 7.5 });
pptx.layout = "W";
pptx.theme = { headFontFace: "Georgia", bodyFontFace: "Calibri" };

const fmtCost = (v) => {
  if (v == null) return "—";
  if (v >= 1e8) return (v / 1e6).toFixed(0) + "M";
  if (v >= 1e6) return (v / 1e6).toFixed(1) + "M";
  if (v >= 1e3) return (v / 1e3).toFixed(0) + "k";
  return v.toFixed(0);
};
const pct = (a, b) => (b ? (100 * (a - b) / b) : 0);
// #55: the gap of a rounded set is taken against the Lagrangian bound at its integer count,
// lb = relax + λ·(Σy − n_open) (build_deck_data.py); older deck_data.json rows fall back to relax.
const lbOf = (d) => (d.lb ?? d.relax);
const spct = (v) => (v >= 0 ? "+" : "") + v.toFixed(0) + "%";
// a multistart-vs-bound gap: two decimals below 1%, so a pinned S1/S2 does not read as "+0%"
const gpct = (v) => (v >= 0 ? "+" : "−") + Math.abs(v).toFixed(Math.abs(v) < 1 ? 2 : Math.abs(v) < 10 ? 1 : 0) + "%";

// the five disjoint areas with the largest relative improvement potential (rect_rel, LINEAR)
const TOP_REL = DISJOINT.map((e) => [e.region, METRICS[e.region] && METRICS[e.region].LINEAR ? METRICS[e.region].LINEAR.rect_rel : null])
  .filter((x) => x[1] != null).sort((p, q) => q[1] - p[1]).slice(0, 5).map((x) => x[0]);
// residents with no existing pharmacy within t_max (the sweep logs' baseline), over the disjoint areas
const UNREACH = (() => {
  const B = DISJOINT.map((e) => ({ e, b: e.func.LINEAR.baseline })).filter((x) => x.b.unreach_pop != null);
  if (B.length !== DISJOINT.length) return { text: "a small share of residents." };
  const tot = B.reduce((a, x) => a + x.b.unreach_pop, 0), pop = B.reduce((a, x) => a + x.b.pop, 0);
  const top = B.filter((x) => x.b.unreach_pop > 0).sort((a, b) => b.b.unreach_pop - a.b.unreach_pop).slice(0, 3);
  const one = (x) => `${x.e.region} (${nf0(x.b.unreach_pop)}, ${(100 * x.b.unreach_pop / x.b.pop).toFixed(2)}%`
    + (x.e.region === "Portugal" ? ": Azores and Madeira cells the #49 exclusion misses)" : ")");
  return { text: `${(100 * tot / pop).toFixed(3)}% of residents (${nf0(tot)}); ${B.filter((x) => !x.b.unreach_pop).length} of ${B.length} areas have none. Largest: ${top.map(one).join(", ")}.` };
})();
// multistart over the Lagrangian bound: over every swept point, and the largest at S1/S2
const ROWGAP = {}, SCENGAP = {};
for (const fn of ["LINEAR", "LOGISTIC"]) {
  const g = SWEPT.flatMap((e) => (e.func[fn] ? e.func[fn].rows : []).filter((r) => r.w > 0).map((r) => pct(r.multi, lbOf(r))));
  ROWGAP[fn] = { lo: Math.min(...g), hi: Math.max(...g) };
  SCENGAP[fn] = Math.max(...SWEPT.flatMap((e) => ["S1", "S2"].map((s) => e.func[fn] && e.func[fn].scen[s]).filter(Boolean).map((d) => pct(d.multi, lbOf(d)))));
}

function regionSlide(e) {
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText(e.title, { x: 0.45, y: 0.26, w: 9, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  if (isES(e.region)) pgeuNote(slide);
  slide.addText([
    { text: e.name + "  ", options: { bold: true, color: INK } },
    { text: "— multistart vs the LP-relax frontier", options: { color: NAVY } },
  ], { x: 0.45, y: 0.52, w: 12.4, h: 0.5, fontSize: 22, fontFace: "Georgia" });

  const bl = e.func.LINEAR.baseline, bg = e.func.LOGISTIC.baseline;
  slide.addText([
    { text: "baseline (current)  ", options: { bold: true, color: NAVY } },
    { text: `${bl.cells.toLocaleString()} cells · ${bl.mean_t.toFixed(2)} min mean · `, options: { color: INK } },
    { text: `travel (stranded at BIG)  LIN ${fmtCost(bl.cost)} · LOG ${fmtCost(bg.cost)}`, options: { color: MUTED } },
  ], { x: 0.45, y: 1.16, w: 12.4, h: 0.3, fontSize: 10, fontFace: "Calibri" });

  // two embedded charts
  const cy = 1.6, cw = 5.85, chh = 3.44;
  for (const [fn, x] of [["LINEAR", 0.32], ["LOGISTIC", 6.42]]) {
    const p = join(__dir, "charts", `${e.region}_${fn}.png`);
    if (existsSync(p)) slide.addImage({ path: p, x, y: cy, w: cw, h: chh });
    else slide.addText(`${fn}: chart missing`, { x, y: cy, w: cw, h: chh, align: "center", valign: "middle", italic: true, color: MUTED });
  }

  // S1/S2 stats table (top-p / greedy dropped)
  const head = ["", "scenario", "w", "n_open", "frac", "multi vs relax", "stranded (multi)"];
  const body = [head];
  const mk = (fn, fd) => {
    for (const pt of ["S1", "S2"]) {
      const d = fd.scen[pt];
      if (!d) continue;
      body.push([pt === "S1" ? fn : "", pt, (+d.w).toPrecision(3), String(d.n_open), String(d.frac),
        gpct(pct(d.multi, lbOf(d))), String((d.st || [0, 0, 0])[2])]);
    }
  };
  mk("LINEAR", e.func.LINEAR);
  mk("LOGISTIC", e.func.LOGISTIC);
  const tRows = body.map((row, ri) => row.map((c, ci) => ({
    text: c, options: {
      fontSize: ri === 0 ? 9 : 10, bold: ri === 0, align: ci <= 1 ? "left" : "center",
      color: ri === 0 ? "FFFFFF" : INK, fill: ri === 0 ? NAVY : (ri % 2 ? PANEL : "FFFFFF"),
      fontFace: "Calibri", valign: "middle",
    },
  })));
  slide.addTable(tRows, {
    x: 0.5, y: 5.5, w: 12.33, colW: [1.5, 1.1, 1.5, 1.6, 1.4, 2.6, 2.63],
    rowH: 0.3, border: { type: "solid", color: "D9E0E7", pt: 0.5 }, valign: "middle",
  });
  slide.addText("Charts: cost lowerbound (LP relaxation, dashed grey — drawn on top) & cost upperbound (multistart integer solution, solid blue) on the left; log₁₀(facility cost weight €) on the right, vs sum_y; ★ baseline, ◆ S1, ■ S2.  Lower ≤ integer optimum ≤ upper; stranded clients priced at BIG (120 min linear / 1.0 logistic) — in the baseline too (coverage-consistent).",
    { x: 0.5, y: 7.12, w: 12.33, h: 0.3, fontSize: 8.5, italic: true, color: MUTED, fontFace: "Calibri" });
}

// Aggregate frontier over all disjoint areas (doc/agg_data.json, written by
// build_charts.py render_aggregate): per common w, #facilities and travel are SUMMED
// across areas — exact for the combined problem because the objective separates by
// area at a common λ. Shown right after the individual region slides.
function aggregateSlide() {
  const p = join(__dir, "agg_data.json");
  if (!existsSync(p)) { console.log("(no agg_data.json — skipping aggregate slide)"); return; }
  const agg = JSON.parse(readFileSync(p, "utf-8"));
  const L = agg.LINEAR, G = agg.LOGISTIC;
  if (!L || !G) { console.log("(agg_data incomplete — skipping aggregate slide)"); return; }

  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText(`ALL AREAS COMBINED · ${L.n_regions} DISJOINT AREAS`, { x: 0.45, y: 0.26, w: 9, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  if (DISJOINT.some((e) => isES(e.region))) pgeuNote(slide);
  slide.addText([
    { text: "The aggregated frontier  ", options: { bold: true, color: INK } },
    { text: "— facilities and travel cost summed per λ", options: { color: NAVY } },
  ], { x: 0.45, y: 0.52, w: 12.4, h: 0.5, fontSize: 22, fontFace: "Georgia" });

  slide.addText([
    { text: "aggregate baseline (current)  ", options: { bold: true, color: NAVY } },
    { text: `${L.baseline.cells.toLocaleString()} pharmacy cells · `, options: { color: INK } },
    { text: `travel  LIN ${fmtCost(L.baseline.cost)} · LOG ${fmtCost(G.baseline.cost)}`, options: { color: MUTED } },
  ], { x: 0.45, y: 1.16, w: 12.4, h: 0.3, fontSize: 10, fontFace: "Calibri" });

  const cy = 1.5, cw = 5.19, chh = 3.05;   // 9 table rows + footnote must fit below
  for (const [fn, x] of [["LINEAR", 0.62], ["LOGISTIC", 6.9]]) {
    const cp = join(__dir, "charts", `AGGREGATE_${fn}.png`);
    if (existsSync(cp)) slide.addImage({ path: cp, x, y: cy, w: cw, h: chh });
  }

  const head = ["", "point", "w", "n_open", "Δ facilities", "multi vs relax", "Δ travel (multi)"];
  const body = [head];
  for (const [fn, A] of [["LINEAR", L], ["LOGISTIC", G]]) {
    const pts = [];
    if (A.S1) pts.push(["S1 (same count)", A.S1]);
    if (A.S2) pts.push(["S2 (same travel)", A.S2]);
    pts.push(["fewest facilities swept", A.few]);
    pts.push(["most facilities swept", A.many]);
    pts.forEach(([lab, d], i) => {
      body.push([i === 0 ? fn : "", lab, (+d.w).toPrecision(3), Math.round(d.n_open).toLocaleString("en-US"),
        spct(pct(d.n_open, A.baseline.cells)), gpct(pct(d.multi, lbOf(d))), spct(pct(d.multi, A.baseline.cost))]);
    });
  }
  const tRows = body.map((row, ri) => row.map((c, ci) => ({
    text: c, options: {
      fontSize: ri === 0 ? 8.5 : 9, bold: ri === 0, align: ci <= 1 ? "left" : "center",
      color: ri === 0 ? "FFFFFF" : INK, fill: ri === 0 ? NAVY : (ri % 2 ? PANEL : "FFFFFF"),
      fontFace: "Calibri", valign: "middle",
    },
  })));
  slide.addTable(tRows, {
    x: 0.5, y: 4.7, w: 12.33, colW: [1.2, 2.5, 1.3, 1.5, 1.6, 2.1, 2.13],
    rowH: 0.235, border: { type: "solid", color: "D9E0E7", pt: 0.5 }, valign: "middle",
  });
  // where a function's aggregate misses S1 or S2: the areas without an LP solution around the
  // first w it skips (build_charts.py: an area is not interpolated across a failed LP)
  const gapNote = ["LINEAR", "LOGISTIC"].map((fn) => {
    const A = agg[fn], miss = [!A.S1 && "S1", !A.S2 && "S2"].filter(Boolean).join(" and ");
    if (!miss) return "";
    const bl = (A.blockers || []).map((x) => `${x.region} (no LP solution between w = ${+x.w_lo.toPrecision(3)} and ${+x.w_hi.toPrecision(3)}, time limit)`);
    return ` ${fn} reaches no ${miss}: ` + (bl.length ? `the computed aggregate stops at w = ${+A.few.w.toPrecision(3)} because of ${listAnd(bl)}.` : "the aggregate baseline (★) lies outside the λ range every area covers.");
  }).join("");
  const whole = DISJOINT.filter((e) => !/^[A-Z]{2}[0-9A-Z]$/.test(e.region)).length;
  slide.addText(`Exact-by-separability aggregation over ${L.n_regions} disjoint areas (${whole} countries + the NUTS-1 regions of ${listAnd(SUMMED.map((e) => e.name))}; country-level Poland excluded in favour of its NUTS-1 regions): at a common λ the sum of the regional optima IS the combined optimum. Summed at the union of swept w-values inside the range every area covers (${L.n_w} points under LINEAR; an area without that exact λ is log-interpolated between its adjacent sweep points, never across a λ where its LP did not solve).` +
    ` The Δ columns state the aggregate S1/S2 gain in native units and need no λ; λ only prices them (placeholder €100,000 per location).` + gapNote,
    { x: 0.5, y: 6.9, w: 12.33, h: 0.55, fontSize: 8.3, italic: true, color: MUTED, fontFace: "Calibri" });
}

function summarySlide() {
  const slide = pptx.addSlide();
  slide.background = { color: INK };
  slide.addText("LINEAR vs LOGISTIC", { x: 0.5, y: 0.32, w: 9, h: 0.3, fontSize: 12, bold: true, color: TOPP, charSpacing: 2 });
  if (SWEPT.some((e) => isES(e.region))) pgeuNote(slide, true);
  // the multistart gap over the Lagrangian bound, at S1/S2 and over every swept point
  const gapAt = (F, s) => (F && F.scen && F.scen[s] ? pct(F.scen[s].multi, lbOf(F.scen[s])) : null);
  const scenGaps = (fn) => SWEPT.flatMap((e) => ["S1", "S2"].map((s) => ({ g: gapAt(e.func[fn], s), e, s }))).filter((x) => x.g != null);
  const rowGaps = (fn) => SWEPT.flatMap((e) => (e.func[fn] ? e.func[fn].rows : []).filter((r) => r.w > 0).map((r) => ({ g: pct(r.multi, lbOf(r)), e, w: r.w })));
  const span = (xs) => xs.reduce((a, x) => ({ lo: Math.min(a.lo, x.g), hi: x.g > a.hi.g ? x : a.hi }), { lo: Infinity, hi: { g: -Infinity } });
  const SG = { LINEAR: span(scenGaps("LINEAR")), LOGISTIC: span(scenGaps("LOGISTIC")) };
  const RG = { LINEAR: span(rowGaps("LINEAR")), LOGISTIC: span(rowGaps("LOGISTIC")) };
  const worst = Math.max(SG.LINEAR.hi.g, SG.LOGISTIC.hi.g);
  slide.addText(`multistart tracks the LP-relax lower bound — within ${gpct(worst)} at S1 and S2 in all ${SWEPT.length} areas`,
    { x: 0.5, y: 0.6, w: 12.3, h: 0.7, fontSize: 24, color: "FFFFFF", fontFace: "Georgia" });

  const card = (x, head, big, sub, tint) => {
    slide.addShape(pptx.ShapeType.roundRect, { x, y: 1.5, w: 6.0, h: 1.35, rectRadius: 0.06, fill: { color: "1B3350" }, line: { color: tint, width: 1 } });
    slide.addText(head, { x: x + 0.25, y: 1.62, w: 5.5, h: 0.3, fontSize: 13, bold: true, color: tint, fontFace: "Calibri" });
    slide.addText(big, { x: x + 0.25, y: 1.92, w: 5.5, h: 0.5, fontSize: 19, bold: true, color: "FFFFFF", fontFace: "Georgia" });
    slide.addText(sub, { x: x + 0.25, y: 2.4, w: 5.55, h: 0.4, fontSize: 10.5, color: "C7D2DD", fontFace: "Calibri" });
  };
  const sub = (fn) => `over the LP bound at S1/S2; over every swept point up to ${gpct(RG[fn].hi.g)} (${RG[fn].hi.e.region}, w = ${+RG[fn].hi.w.toPrecision(3)}, few locations)`;
  card(0.5, "LINEAR  c(t) — unbounded, stranding expensive", `multistart ${gpct(SG.LINEAR.lo)} to ${gpct(SG.LINEAR.hi.g)}`, sub("LINEAR"), TOPP);
  card(6.83, "LOGISTIC  c(t) — saturates ≈1, stranding cheap", `multistart ${gpct(SG.LOGISTIC.lo)} to ${gpct(SG.LOGISTIC.hi.g)}`, sub("LOGISTIC"), MULTI);

  // condensed comparison: cell = multi-vs-bound %  (multistart stranded), three blocks
  const head = ["area", "LIN S1", "LIN S2", "LOG S1", "LOG S2"];
  const cell = (scen) => scen ? `${gpct(pct(scen.multi, lbOf(scen)))} (${(scen.st || [0, 0, 0])[2]})` : "—";
  const mkBlock = (slice) => {
    const body = [head.map((h) => ({ text: h, options: { bold: true, color: "FFFFFF", fill: NAVY, fontSize: 8, align: h === "area" ? "left" : "center", fontFace: "Calibri", margin: [1, 2, 1, 3] } }))];
    slice.forEach((e, i) => {
      const L = e.func.LINEAR, G = e.func.LOGISTIC;
      const cells = [e.region === "Poland_sweep" ? "Poland" : e.region, cell(L?.scen?.S1), cell(L?.scen?.S2), cell(G?.scen?.S1), cell(G?.scen?.S2)];
      body.push(cells.map((c, ci) => ({
        text: c, options: {
          fontSize: 7.6, align: ci === 0 ? "left" : "center", bold: ci === 0,
          color: ci === 0 ? "FFFFFF" : "DDE6EF", fill: i % 2 ? "163052" : "12233A", fontFace: "Calibri", valign: "middle", margin: [1, 2, 1, 3],
        },
      })));
    });
    return body;
  };
  const third = Math.ceil(SWEPT.length / 3);
  const colW = [0.9, 0.78, 0.78, 0.78, 0.78];
  [0, 1, 2].forEach((k) => slide.addTable(mkBlock(SWEPT.slice(k * third, (k + 1) * third)),
    { x: 0.5 + k * 4.17, y: 3.05, w: 4.02, colW, rowH: 0.19, border: { type: "solid", color: "2A4565", pt: 0.5 }, valign: "middle" }));
  const wl = SG.LINEAR.hi.g >= SG.LOGISTIC.hi.g ? ["LINEAR", SG.LINEAR.hi] : ["LOGISTIC", SG.LOGISTIC.hi];
  slide.addText(`cell = multistart travel above the Lagrangian bound at the multistart's own count (multistart clients stranded by rounding, priced at BIG).  Largest at S1/S2: ${wl[1].e.region} ${wl[0]} ${wl[1].s}. "Poland" = the country-level sweep.`,
    { x: 0.5, y: 7.12, w: 12.33, h: 0.3, fontSize: 8.5, italic: true, color: "9FB0C2", fontFace: "Calibri" });
}

function statusSlide() {
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText("ROADMAP", { x: 0.45, y: 0.28, w: 9, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  if (TOP_REL.some(isES)) pgeuNote(slide);   // the ranking of the Implemented column names Spanish regions
  slide.addText([
    { text: "Status against Lewis's & Bernhard's framing  ", options: { bold: true, color: INK } },
    { text: "— implemented · remaining · not pursued", options: { color: NAVY } },
  ], { x: 0.45, y: 0.54, w: 12.5, h: 0.42, fontSize: 21, fontFace: "Georgia" });
  slide.addText([
    { text: "The λ-sweep is the working general method. ", options: { bold: true, color: INK } },
    { text: "Landbody-complete networks and NUTS region exclusion make these figures NOT comparable with earlier decks. The REGIO review (Moreno Monroy, Brons, Nöbauer) is worked in where it asked for answers and listed below where it asked for work. Status confirmed 4 Sep 2026, in priority order; items marked ▸ came from the seminar decks of Lewis and Rosa (16 Sep 2026) as proposals, not results; items marked ✚ were added in December 2026.", options: { color: MUTED } },
  ], { x: 0.45, y: 0.96, w: 12.5, h: 0.44, fontSize: 8.6, fontFace: "Calibri", valign: "top" });

  const GREEN = "1E7A52", SLATE = "5B6B7B", AMBER = "B9791C";
  const col = (x, w, tint, fill, title, items, fs = 9) => {
    slide.addShape(pptx.ShapeType.roundRect, { x, y: 1.42, w, h: 4.7, rectRadius: 0.05, fill: { color: fill }, line: { color: tint, width: 1 } });
    slide.addText(title, { x: x + 0.18, y: 1.5, w: w - 0.36, h: 0.3, fontSize: 13, bold: true, color: tint, fontFace: "Calibri" });
    slide.addText(items.map((t) => ({ text: t, options: { bullet: { indent: 12 }, breakLine: true } })),
      { x: x + 0.2, y: 1.86, w: w - 0.4, h: 4.2, fontSize: fs, color: INK, fontFace: "Calibri", lineSpacingMultiple: 0.98, paraSpaceAfter: 4, valign: "top" });
  };
  // Status as confirmed item by item on 4 Sep 2026: nothing is in progress except the
  // λ-communication thread, so two columns — done, and remaining in priority order — and
  // a one-line record of what was dropped, so the reviewers who asked for it see the answer.
  col(0.4, 6.2, GREEN, "F0F6F2", "Implemented ✓", [
    "NETWORK per landbody + REGION EXCLUSION (>50% of inhabitant locations unreachable → NUTS region dropped, population AND candidates): ITG mean travel 22.3 → 4.9 min; Azores/Madeira out, Portugal baseline travel −62%. A DATA gap no longer ranks as headroom (" + pr(PG.scope) + ")",
    "OECD-checked pharmacy lists (7 Sep): Italy 20,635 geolocated (was ESPON 12,991; ITF 1,951 → 4,955), Hungary new (3,094), Finland back in (797; the June reader issue is gone on GeoDMS 20.19) — 44 areas swept, Italy's five rebuilt from the network up",
    `✚ Bulgaria, Croatia, Romania (${(SUMMED.find((e) => e.region === "Romania") || { aggregated_from: [] }).aggregated_from.length} NUTS-1) and Spain (${(SUMMED.find((e) => e.region === "Spain") || { aggregated_from: [] }).aggregated_from.length} NUTS-1, no Canary Islands) added, Romania and Spain also as sums of their regions: ${DISJOINT.length} disjoint areas`,
    `S1/S2 pinned by bisection (#52): ${pinText()}; country-level Poland LINEAR re-pinned in December (S1 ${nf0(SWEPT.find((e) => e.region === "Poland_sweep").func.LINEAR.scen.S1.n_open)})`,
    `✚ No frontier drawn across a λ where the LP hit its time limit; the aggregate is not interpolated across it`,
    "Tabula-rasa LP allocation + λ-sweep → Pareto curve of #locations vs travel (Option D), p-median notation; S1 (same #, ↓travel) · S2 (same travel, ↓#) · S3 full frontier, in NATIVE units first, € second (" + pr(PG.tables) + ")",
    "Lewis's 6 descriptive indicators per country and key NUTS1, catchments by ROAD travel time — ahead of the model (" + pr(PG.desc) + ")",
    "Candidates = ≥50-pop cells ∪ pharmacy cells, the FULL set in every area (the stride subsample of the July FRI/PL8 sweeps is retired, #54) · clients = FULL population · adapted logit (25/10) · soft coverage (Σx ≤ 1, unserved at BIG on BOTH sides): every area brackets S1 & S2",
    `Aggregated frontier over ${AGG ? AGG.LINEAR.n_regions : DISJOINT.length} disjoint areas (exact by separability)` + (AGG ? `, bracketing ${(() => { const b = (fn) => [AGG[fn].S1 && "S1", AGG[fn].S2 && "S2"].filter(Boolean).join(" and "); return b("LINEAR") === b("LOGISTIC") ? `${b("LINEAR")} under both LINEAR and LOGISTIC` : ["LINEAR", "LOGISTIC"].map((fn) => `${b(fn)} under ${fn}`).join(", "); })()}` : "") + ` (${pr(PG.agg)})`,
    `✚ S1/S2 travel by degree of urbanisation (DEGURBA 2021, four classes), all ${DISJOINT.length} areas (${pr(PG.degurba)})`,
    "Improvement rectangle (raw + relative), diagonal crossing + λ — Lewis's “cross-lambda” (his p21) —, point-cloud with projections; ranked lists by policy typology — by relative potential (LINEAR) " + listAnd(TOP_REL) + " lead now; the Italian lead of earlier decks was missing data",
    "REGIO review worked in: choice set (" + pr(PG.choice) + "), λ-tangency (" + pr(PG.tangent) + "), logistic parametrised (" + pr(PG.logistic) + "), bounds on TOTAL cost only (" + pr(PG.multistart) + "), €100,000 a placeholder everywhere",
  ], 7.7);
  col(6.75, 6.2, SLATE, "F2F5F8", "Remaining ○ — in priority order  (◐ = in progress)", [
    "◐ Communicate λ intuitively (person-minutes per location): the tangency slide (" + pr(PG.tangent) + ") and the native-unit S1/S2 tables (" + pr(PG.tables) + ") are the first steps; the € labels stay placeholders until a is calibrated",
    "Widen the CANDIDATE radius per client (5 → 10 nearest EXISTING), one area first — measured to bind at S2 (Norway: 18.6% of residents one closure from stranding, SE1 12.7%, SE2 12.0%; " + pr(PG.choice) + ")",
    "RSSV random-sampling spatial-voting matheuristic (Albuquerque, Figueiredo & Genre-Grandpierre 2026, arXiv 2607.22666; Rosa's p12) — the principled way to make the largest LPs tractable (country-level Poland) now that the stride subsample is retired; needs the wider radius first",
    "Exact soft-coverage p-median MIP at p = baseline — S1 is now pinned to ±1 facility by bisection (#52), so this is about the integrality gap, no longer about the snap",
    "Territorial coverage constraints (≥1 pharmacy per NUTS unit; multi-scale nested — Rosa's CpMP with territorial coverage, her p8–9) as a STRUCTURED equity lever alongside the soft-coverage BIG penalty. Her PACA case prices the levels: +0.9% travel at the canton level, +111% at the commune level, +51% nested (her p19; RIC = travel above the p-median optimum at equal p)",
    "DECIDE: rescale the logistic so c(0) and c(60) match the linear (BN, 23 July) — less degeneracy, but it changes the equity weighting the logistic was chosen for (" + pr(PG.logistic) + ")",
    "Calibrate the real pharmacy fixed cost a (schools: 99 699 + 3 277.5x) — only the € labels move, nothing else in the deck",
    "Capacity / max-catchment cap constraint (Rosa's CpMP; her lifted p-cover and location-bound cuts, p11, solve it exactly; her capacities are synthetic — Voronoi cells → demand bins → sampled, her p21)",
    "▸ Counterfactuals anchored at today's network, as the La Poste curves (Rosa's p17–18): closure-only and addition-only frontiers next to the tabula-rasa one, a relocation budget, and the share of today's sites an optimum keeps (her “Actual %”). Lewis's two questions (his p4: subsidy to bring everybody nearby; extra travel if small facilities go) read off these. Closure-only = the sweep on the Existing OD; addition-only = today's cells fixed open. Still listed: −10% pop · replace a known X%",
    "▸ Lewis's next steps (his p25), the DEGURBA split now done: a policy-vs-geography split of today's travel on the frontier (common-λ frontier · today's count · gap to the frontier), and cross-lambda against distance-to-frontier by OECD archetype — post-processing on existing sweep output, no new solves",
  ], 8.0);

  slide.addText([
    { text: "Not pursued (decided 4 Sep 2026):  ", options: { bold: true, color: AMBER } },
    { text: "the catchment-cap / min-threshold ladder (explored on the Netherlands; " + pr(PG.cap) + " kept as the record) · age-weighted demand · candidate cells plus their neighbours · urban/non-urban split and a settlement candidate set · flat-then-linear cost and logit-parameter sensitivity · pharmacist-based and pooled caps, catchment–travel correlation, border cases.", options: { color: MUTED } },
  ], { x: 0.45, y: 6.2, w: 12.5, h: 0.45, fontSize: 9, fontFace: "Calibri", valign: "top" });
  slide.addText([
    { text: "Open questions for the group:  ", options: { bold: true, color: NAVY } },
    { text: "widen the choice set before RSSV (" + pr(PG.choice) + ")?  ·  logistic vs linear, and BN's rescaling (" + pr(PG.logistic) + ")?  ·  territorial coverage constraints (≥1 per zone; Rosa's p19 prices the levels) for equity, or keep soft coverage?", options: { color: MUTED } },
  ], { x: 0.45, y: 6.68, w: 12.5, h: 0.5, fontSize: 10, italic: true, fontFace: "Calibri", valign: "top" });
}

function logisticSlide() {
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  const CUR = "185FA5", ALT = "1D9E75";
  slide.addText("TRAVEL-COST FUNCTION", { x: 0.45, y: 0.28, w: 9, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  slide.addText([
    { text: "Logistic c(t)  ", options: { bold: true, color: INK } },
    { text: "— the adopted Lewis-tuned curve vs the previous one", options: { color: NAVY } },
  ], { x: 0.45, y: 0.54, w: 12.5, h: 0.5, fontSize: 22, fontFace: "Georgia" });

  const p = join(__dir, "charts", "logistic_compare.png");
  if (existsSync(p)) slide.addImage({ path: p, x: 0.35, y: 1.55, w: 7.8, h: 4.21 });

  // right panel: parameters + value table + note
  slide.addText([{ text: "previous", options: { bold: true, color: CUR } }, { text: "   midpoint 30 · scale 15", options: { color: MUTED } }],
    { x: 8.4, y: 1.6, w: 4.6, h: 0.28, fontSize: 12, fontFace: "Calibri" });
  slide.addText([{ text: "adopted", options: { bold: true, color: ALT } }, { text: "   midpoint 25 · scale 10", options: { color: MUTED } }],
    { x: 8.4, y: 1.92, w: 4.6, h: 0.28, fontSize: 12, fontFace: "Calibri" });

  const tbl = [["t (min)", "previous", "adopted"],
    ["0", "0.12", "0.08"], ["5", "0.16", "0.12"], ["15", "0.27", "0.27"],
    ["25", "0.42", "0.50"], ["30", "0.50", "0.62"], ["45", "0.73", "0.88"], ["60", "0.88", "0.97"]];
  const rows = tbl.map((r, ri) => r.map((cval, ci) => ({
    text: cval, options: {
      fontSize: ri === 0 ? 10 : 11, bold: ri === 0, align: "center",
      color: ri === 0 ? "FFFFFF" : (ci === 1 ? CUR : ci === 2 ? ALT : INK),
      fill: ri === 0 ? NAVY : (ri % 2 ? PANEL : "FFFFFF"), fontFace: "Calibri", valign: "middle",
    },
  })));
  slide.addTable(rows, { x: 8.4, y: 2.42, w: 4.55, colW: [1.45, 1.55, 1.55], rowH: 0.3, border: { type: "solid", color: "D9E0E7", pt: 0.5 }, valign: "middle" });

  slide.addText([
    { text: "Both cross at ≈15 min (0.27). ", options: { color: INK } },
    { text: "The adopted curve is lower below ~10 min (ignores minor relocations) and saturates by ~45 min (caps remote weight) — Lewis's 22-May ask; his benchmarking deck (p14) reads it as: short-trip differences matter little, 10–60 min is critical, beyond 60 min equally disliked. Applied in the recalculation (settings.jl defaults; previous variant via LOGISTIC_MIDPOINT=30 LOGISTIC_SCALE=15).", options: { color: MUTED } },
  ], { x: 8.4, y: 4.86, w: 4.6, h: 1.0, fontSize: 8.8, italic: true, fontFace: "Calibri", valign: "top" });

  // Review answers (REGIO comments 28, 35, 36): name the function, its value at 0, and
  // where the degeneracy Brons asks about actually comes from; table BN's rescaling.
  slide.addShape(pptx.ShapeType.roundRect, { x: 0.4, y: 5.9, w: 12.55, h: 1.12, rectRadius: 0.05, fill: { color: "F0F6F2" }, line: { color: "1E7A52", width: 1 } });
  slide.addText([
    { text: "Answers to the review.  ", options: { bold: true, color: "1E7A52" } },
    { text: "It is a plain logistic, not a log-logistic:  c(t) = 1 / (1 + e", options: { color: INK } },
    { text: "−(t−25)/10", options: { color: INK, superscript: true, fontSize: 7.5 } },
    { text: ").  It does not start at zero — c(0) = 0.076 — so a relocation within a few minutes is nearly free but not free; c(60) = 0.971, c(120) ≈ 1.  ", options: { color: INK } },
    { text: "The degeneracy: ", options: { bold: true, color: INK } },
    { text: "both variants sweep the same 1-2-5/decade λ-grid (1e-4 … 5), but c(t) here spans only 0.08–1 where the linear one spans 0–120, so the travel term is ~100× smaller relative to λ·#open. The aggregate’s useful λ-range is 1e-4 … 0.02 for logistic against 1e-4 … 0.5 for linear — that compression is the degeneracy: many λ values map to one solution.  ", options: { color: MUTED } },
    { text: "Open (BN, 23 Jul): ", options: { bold: true, color: "B9791C" } },
    { text: "rescale c(t) so c(0) and c(60) match the linear curve. It would spread the λ-range and reduce degeneracy, but it also changes the equity weighting the group chose the logistic for — a group decision, not a tuning.  ", options: { color: MUTED } },
    { text: "In Rosa's terms: ", options: { bold: true, color: INK } },
    { text: "LINEAR c(t) = t is the p-median (pMP) objective; the saturating logistic is a smooth counterpart of maximal covering (MCLP) with a ~25-min radius, so linear-vs-logistic is the soft version of her pMP-vs-MCLP-5km comparison (her p16).", options: { color: MUTED } },
  ], { x: 0.6, y: 5.95, w: 12.2, h: 1.04, fontSize: 8.4, fontFace: "Calibri", valign: "top", lineSpacingMultiple: 0.98 });

  slide.addText("c(t) is applied to travel time in minutes (raw OD seconds ÷ 60); LINEAR uses c(t)=t. settings.jl c(): logistic_midpoint=25, logistic_scale=10.",
    { x: 0.45, y: 7.05, w: 12.5, h: 0.3, fontSize: 8.5, italic: true, color: MUTED, fontFace: "Calibri" });
}

// view "pharm": residents per individual pharmacy (catchment split among the
// pharmacies sharing a cell). view "loc": residents per unique 1 km² location
// (pharmacies in a cell combined). Each renders the count, residents, the per-X
// mean and the p10..max distribution of the per-X catchment population.
function descriptivesSlide(part, view) {
  const { ix, rows, subtitle } = part, eyebrow = DESC_EYEBROW[view];
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText(eyebrow, { x: 0.45, y: 0.26, w: 11, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  if (rows.some((r) => isES(r[ix.study_area]))) pgeuNote(slide);
  slide.addText([
    { text: (view === "pharm" ? "Residents per pharmacy  " : "Residents per 1 km² location  "), options: { bold: true, color: INK } },
    { text: subtitle, options: { color: NAVY } },
  ], { x: 0.45, y: 0.52, w: 12.5, h: 0.5, fontSize: 21, fontFace: "Georgia" });

  const COUNTRIES = DESC_COUNTRIES;
  const anyNuts = rows.some((r) => !COUNTRIES.has(r[ix.study_area]));  // are NUTS1 rows present?
  const nf = (v) => { const n = Number(v); return isFinite(n) ? Math.round(n).toLocaleString("en-US") : v; };
  const fM = (v) => { const n = Number(v); return isFinite(n) ? (n / 1e6).toFixed(1) + "M" : v; };
  const fs = rows.length <= 8 ? 12 : 8.5;
  const rowH = Math.max(0.205, Math.min(0.45, 5.2 / (rows.length + 1)));

  const P = view === "pharm"
    ? { cnt: "n_pharmacies",    per: "residents_per_pharmacy", d: "pharm_", cntLab: "pharm.",    perLab: "resid/ph" }
    : { cnt: "n_pharmacy_cells", per: "cell_avg",              d: "cell_",  cntLab: "locations", perLab: "resid/loc" };

  const head = ["region", P.cntLab, "residents", P.perLab, "#empty", "min>0", "p10", "p25", "p50", "p75", "p90", "max"];
  const body = [head.map((h) => ({ text: h, options: { bold: true, color: "FFFFFF", fill: NAVY, fontSize: Math.min(fs, 10), align: h === "region" ? "left" : "center", fontFace: "Calibri", margin: [1, 2, 1, 3] } }))];
  rows.forEach((r, i) => {
    const reg = r[ix.study_area]; const isC = COUNTRIES.has(reg); const hi = isC && anyNuts;
    const fill = hi ? "E6EDF4" : (i % 2 ? PANEL : "FFFFFF");
    const c = [(anyNuts && !isC ? "    " : "") + reg, nf(r[ix[P.cnt]]), fM(r[ix.n_residents]), nf(r[ix[P.per]]),
      nf(r[ix[P.d + "n_empty"]]), nf(r[ix[P.d + "min_nz"]]), nf(r[ix[P.d + "p10"]]), nf(r[ix[P.d + "p25"]]), nf(r[ix[P.d + "p50"]]), nf(r[ix[P.d + "p75"]]), nf(r[ix[P.d + "p90"]]), nf(r[ix[P.d + "max"]])];
    body.push(c.map((v, ci) => ({ text: v, options: {
      fontSize: fs, bold: hi, align: ci === 0 ? "left" : "center", color: INK,
      fill, fontFace: "Calibri", valign: "middle", margin: [1, 2, 1, 3] } })));
  });
  slide.addTable(body, { x: 0.5, y: 1.7, w: 12.33, colW: [1.85, 1.05, 1.08, 1.08, 0.9, 0.9, 0.9, 0.9, 0.9, 0.9, 0.9, 0.97], rowH, border: { type: "solid", color: "D9E0E7", pt: 0.5 }, valign: "middle" });
  const empt = view === "pharm" ? "pharmacies" : "locations";
  const note = view === "pharm"
    ? "Catchment = residents whose nearest pharmacy BY ROAD-NETWORK travel time is this one (a cell's catchment split evenly among the pharmacies in it); p10..max = percentiles of that per-pharmacy catchment."
    : "A location = a unique 1 km² cell with ≥1 pharmacy; catchment = residents whose nearest pharmacy cell BY ROAD is this one; p10..max = percentiles of that per-location catchment.";
  const note2 = ` #empty = ${empt} that are never the road-nearest for any populated cell (fully shadowed / disconnected); min>0 = smallest non-zero catchment.`;
  const pooled = rows.map((r) => r[ix.study_area]).filter((s) => s === "Romania" || s === "Spain");
  const note3 = pooled.length ? ` The ${listAnd(pooled)} row${pooled.length > 1 ? "s pool" : " pools"} the cells of ${pooled.length > 1 ? "their" : "its"} NUTS-1 regions${pooled.includes("Spain") ? " (Spain without the Canary Islands)" : ""}.` : "";
  // what collect_descriptives.jl leaves out: regions without pharmacy or population data
  const parts = [["France", "France without its overseas regions"], ["Portugal", "Portugal without the Azores and Madeira"]].filter(([c]) => rows.some((r) => r[ix.study_area] === c)).map(([, t]) => t);
  const note4 = parts.length ? ` ${parts.join("; ")}.` : "";
  slide.addText(note + note2 + note3 + note4 + (anyNuts ? " Country rows bold, NUTS1 indented below." : "") + ` Source: ${part.csvName} (road OD; Lewis, 22 May).`,
    { x: 0.5, y: 7.12, w: 12.33, h: 0.3, fontSize: 8, italic: true, color: MUTED, fontFace: "Calibri" });
}

// Preliminary capacitated-ladder results (rungs A/B/C, no cost function) for one
// country, as one card per rung — real numbers where cap_results_<country>.csv
// (collect_cap.py) has a row, "run pending" otherwise. Placed right before the
// region (Pareto-frontier) slides so it precedes NL's.
function capSlide(csvName) {
  const csv = join(__dir, csvName);
  const lines = existsSync(csv) ? readFileSync(csv, "utf-8").split(/\r?\n/).filter((l) => l.trim()) : [];
  const data = {};
  if (lines.length >= 2) {
    const hdr = lines[0].split(","); const ix = {}; hdr.forEach((h, i) => (ix[h] = i));
    lines.slice(1).forEach((l) => { const f = l.split(","); data[f[ix.scen] + f[ix.rung]] = { f, ix }; });
  }
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText("PRELIMINARY · CATCHMENT-CAP LADDER (NO COST FUNCTION)", { x: 0.45, y: 0.26, w: 12, h: 0.3, fontSize: 12, bold: true, color: TOPP, charSpacing: 2 });
  slide.addText([
    { text: "Netherlands — five rungs, capping catchments instead of a cost function  ", options: { bold: true, color: INK } },
    { text: "— S1 fix #, ↓travel · S2 ↓#, hold travel", options: { color: NAVY } },
  ], { x: 0.45, y: 0.52, w: 12.5, h: 0.5, fontSize: 19, fontFace: "Georgia" });

  const nf = (v) => { const n = Number(v); return isFinite(n) ? Math.round(n).toLocaleString("en-US") : v; };
  const cards = [
    { key: "S1A", title: "S1 · A", rule: "max cap · multiple per cell" },
    { key: "S1B", title: "S1 · B", rule: "max cap · one per cell" },
    { key: "S1C", title: "S1 · C", rule: "urban fixed · model the rest" },
    { key: "S2A", title: "S2 · A", rule: "min + max cap · all facilities" },
    { key: "S2B", title: "S2 · B", rule: "min + max cap · outside urban" },
  ];
  const card = (x, y, w, h, c) => {
    const d = data[c.key];
    slide.addShape(pptx.ShapeType.roundRect, { x, y, w, h, rectRadius: 0.06, fill: { color: "F2F5F8" }, line: { color: d ? MULTI : "C9D2DB", width: 1 } });
    slide.addText(c.title, { x: x + 0.18, y: y + 0.11, w: w - 0.3, h: 0.3, fontSize: 15, bold: true, color: d ? MULTI : "8A98A6", fontFace: "Calibri" });
    slide.addText(c.rule, { x: x + 0.18, y: y + 0.45, w: w - 0.3, h: 0.3, fontSize: 9.5, italic: true, color: MUTED, fontFace: "Calibri" });
    if (!d) {
      slide.addText("full-scale run\npending", { x: x + 0.18, y: y + 0.95, w: w - 0.36, h: 0.9, fontSize: 12, color: "8A98A6", align: "center", valign: "middle", fontFace: "Calibri" });
      return;
    }
    const { f, ix } = d; const dt = Number(f[ix.dtravel_pct]); const scen = f[ix.scen];
    slide.addText([
      { text: (dt >= 0 ? "+" : "") + dt.toFixed(1) + "%", options: { bold: true, fontSize: 25, color: dt < 0 ? "1E7A52" : "B23A2E" } },
      { text: "  travel vs today", options: { fontSize: 10.5, color: MUTED } },
    ], { x: x + 0.18, y: y + 0.85, w: w - 0.3, h: 0.5, fontFace: "Georgia" });
    const lines2 = (scen === "S1"
      ? [`${nf(f[ix.n_pharm])} pharmacies · ${nf(f[ix.n_cells])} cells`,
         `${Number(f[ix.strand_pct]).toFixed(1)}% stranded · cap ${nf(f[ix.max_cap])}`]
      : [`${nf(f[ix.n_pharm])} pharmacies (was ${nf(f[ix.base])})`,
         `${Number(f[ix.strand_pct]).toFixed(1)}% stranded · min ${nf(f[ix.min_cap])}`])
      .concat(f[ix.urban_fx] !== "0" ? [`${nf(f[ix.urban_fx])} urban pharmacies fixed`] : []);
    slide.addText(lines2.map((t) => ({ text: t, options: { breakLine: true } })),
      { x: x + 0.18, y: y + 1.48, w: w - 0.3, h: 0.95, fontSize: 10, color: INK, fontFace: "Calibri", lineSpacingMultiple: 1.05, valign: "top" });
  };
  const cw = 4.07, ch = 2.5, gap = 0.2, x0 = 0.5;
  cards.slice(0, 3).forEach((c, i) => card(x0 + i * (cw + gap), 1.45, cw, ch, c));
  cards.slice(3).forEach((c, i) => card(x0 + i * (cw + gap), 4.15, cw, ch, c));

  slide.addText([
    { text: "S1 ", options: { bold: true, color: MULTI } },
    { text: "keeps today's count, minimises travel under a max catchment cap.  ", options: { color: INK } },
    { text: "S2 ", options: { bold: true, color: MULTI } },
    { text: "minimises the count under a min (viability) + max catchment, holding travel ≈ today.  Cost-function rung (S1-D / S2-C) = the λ-sweep that follows.", options: { color: INK } },
  ], { x: 8.77, y: 4.15, w: 4.05, h: 2.5, fontSize: 11, fontFace: "Calibri", valign: "top" });
  slide.addText([
    { text: "PRELIMINARY — INDICATIVE ONLY. ", options: { bold: true, color: "B23A2E" } },
    { text: "Full-scale ladder run incomplete; S1 (fixed-count) figures are sensitive to LP-relaxation rounding and can shift on re-run (robust multistart rounding still to be ported) — read the direction, not the exact %. LINEAR travel cost; max cap = NL observed cell-catchment max (~35k). 'stranded' = demand the cap can't serve within reach, priced at that run's c(t_max) (the λ-sweep now prices stranding at BIG).", options: { color: MUTED } },
  ], { x: 0.45, y: 6.72, w: 12.5, h: 0.55, fontSize: 8.5, italic: true, fontFace: "Calibri", valign: "top" });
}

// Proposed meeting agenda. Generated as the FIRST slide of region_summary.pptx;
// merge_deck.ps1 then moves it to position 2 (between the title and the rest of
// the concept slides). Marker text "Proposed agenda" is what the merge looks for.
// TITLE slide. Until 2026-09 the title was slide 1 of the base deck (lambda_sweep4.pptx),
// authored by hand and never updated ("what the Netherlands sweep tells us", May 2026).
// merge_deck.ps1 now deletes that base slide by its marker and moves this one to
// position 1 via the marker "how far is today's network from the frontier".
function titleSlide() {
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addShape(pptx.ShapeType.rect, { x: 0.6, y: 1.55, w: 0.1, h: 3.9, fill: { color: MULTI }, line: { width: 0 } });
  slide.addText("NETWORKMODEL_EU  ·  SERVICE ACCESS  ·  PHARMACIES", { x: 1.0, y: 1.55, w: 11.5, h: 0.32, fontSize: 12, bold: true, color: MULTI, charSpacing: 2, fontFace: "Calibri" });
  slide.addText("Pharmacy locations across EU regions: how far is today's network from the frontier?",
    { x: 1.0, y: 1.95, w: 11.5, h: 1.45, fontSize: 32, bold: true, color: INK, fontFace: "Georgia", valign: "top" });
  slide.addText("A λ-sweep over a facility-location LP on the road network — travel time vs number of locations: what exists today, by how much it could improve at equal cost or equal accessibility, and which of " + DISJOINT.length + " study areas have the most to gain",
    { x: 1.0, y: 3.5, w: 11.5, h: 0.95, fontSize: 15, color: NAVY, fontFace: "Calibri", valign: "top" });
  slide.addText([
    { text: "Lola Dekhuijzen  ·  Maarten Hilferink", options: { bold: true, color: INK, breakLine: true } },
    { text: "Object Vision", options: { color: MUTED } },
  ], { x: 1.0, y: 4.75, w: 11.5, h: 0.75, fontSize: 16, fontFace: "Calibri", valign: "top" });
  slide.addText("Draft for discussion  ·  " + DECK_MONTH + "  ·  GeoDMS road-network OD + Julia (JuMP / HiGHS)  ·  NetworkModel_EU / ServiceAccess",
    { x: 1.0, y: 6.6, w: 11.5, h: 0.4, fontSize: 10, italic: true, color: MUTED, fontFace: "Calibri" });
}

function agendaSlide() {
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText("AGENDA", { x: 0.45, y: 0.34, w: 9, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  slide.addText([
    { text: "Proposed agenda  ", options: { bold: true, color: INK } },
    { text: "— assessing the current pharmacy distribution", options: { color: NAVY } },
  ], { x: 0.45, y: 0.62, w: 12.5, h: 0.5, fontSize: 24, fontFace: "Georgia" });

  const items = [
    ["The current distribution", "What exists today: residents per pharmacy and per 1 km² location, per country and key NUTS1, catchments by road (" + pr(PG.desc) + ").", false],
    ["Scope & method", "By how much can accessibility improve at equal cost, or cost fall at equal accessibility? A tabula-rasa LP allocation on the road OD, swept over λ, answers that as a frontier of travel time vs number of locations (" + pr([PG.opt, PG.integrality]) + ") — Lewis's trilemma (travel, operating cost, demand density) with the population distribution taken as given, as his p5 does.", false],
    ["Scenario results", "S1 (same #, less travel) and S2 (same travel, fewer locations) per area, quantified first in native units — locations and person-minutes, which need no λ — and only then in € (" + pr([PG.regions[0], PG.tables[1]]) + ").", false],
    ["Travel-cost function", "Linear vs the logistic (midpoint 25 / scale 10), its compressed λ-range, and BN's proposal to rescale it (" + pr(PG.logistic) + ").", true],
    ["Cap / threshold ladder", "A proposed shortcut to the λ-sweep, explored on the Netherlands — catchments vary so widely that realistic min/max bounds cannot be set. Dropped; " + pr(PG.cap) + " kept as the record.", false],
    ["Choice set, open items & roadmap", "Where the 5-nearest choice set binds and why widening it precedes RSSV (" + pr(PG.choice) + "); exact S1/S2 pinning; what remains, in priority order, and what was dropped (" + pr(PG.roadmap) + "). A terminology bridge to Lewis's benchmarking deck and Rosa Figueiredo's La Poste deck closes the deck (" + pr(PG.term) + ").", false],
  ];
  const y0 = 1.6, dy = 0.86;
  items.forEach((it, i) => {
    const y = y0 + i * dy;
    slide.addShape(pptx.ShapeType.roundRect, { x: 0.5, y, w: 0.44, h: 0.44, rectRadius: 0.22, fill: { color: NAVY }, line: { width: 0 } });
    slide.addText(String(i + 1), { x: 0.5, y, w: 0.44, h: 0.44, align: "center", valign: "middle", fontSize: 16, bold: true, color: "FFFFFF", fontFace: "Calibri" });
    slide.addText([
      { text: it[0], options: { bold: true, color: INK } },
      ...(it[2] ? [{ text: "    ▸ for discussion / decision", options: { color: MULTI, italic: true, fontSize: 11 } }] : []),
    ], { x: 1.12, y: y - 0.03, w: 11.6, h: 0.32, fontSize: 15, fontFace: "Calibri", valign: "middle" });
    slide.addText(it[1], { x: 1.12, y: y + 0.29, w: 11.7, h: 0.46, fontSize: 11.5, color: MUTED, fontFace: "Calibri", valign: "top" });
  });

  slide.addText([
    { text: "Decisions sought:  ", options: { bold: true, color: NAVY } },
    { text: "travel-cost shape (linear vs logistic, and BN's rescaling)  ·  widen the candidate radius before RSSV  ·  territorial coverage constraints (≥1 pharmacy per zone — Rosa's CpMP with territorial coverage) for equity, or keep soft coverage.", options: { color: MUTED } },
  ], { x: 0.45, y: 6.96, w: 12.5, h: 0.4, fontSize: 10, italic: true, fontFace: "Calibri", valign: "top" });
}

// Cross-region table of the λ that hits each scenario target, interpolated from
// the sweep points. S1: λ where the open-facility count equals the baseline #cells.
// S2: λ where the multistart travel cost equals the baseline travel. Per travel-cost
// function (LINEAR / LOGISTIC). λ = w · FACILITY_MIN_COSTS (settings.jl).
// opts: {eyebrow, titleRest, col0, label(e), pick(e), labelWide}.
const COUNTRY_SET = new Set(["Austria", "Belgium", "Bulgaria", "Croatia", "Czechia", "Denmark", "Estonia", "Finland", "France", "Hungary", "Ireland", "Italy", "Latvia", "Lithuania", "Luxembourg", "Netherlands", "Norway", "Poland", "Portugal", "Romania", "Slovenia", "Spain", "Sweden"]);
function lambdaTableSlide(opts) {
  const FMIN = 100000;  // FACILITY_MIN_COSTS (settings.jl); λ = w · FMIN — a PLACEHOLDER, see the footnote
  const byW = (rows) => [...(rows || [])].filter((r) => r.w > 0).sort((a, b) => a.w - b.w);
  // Walk adjacent w-sorted sweep rows; where `key` brackets `target`, return the value of
  // `out` there — linear in `key`, or log-interpolated w (× FMIN) when out === "w".
  // null = the target lies outside the swept range (not bracketed).
  // Never across a w where the LP did not solve (failed_w): no course is known there.
  const interp = (rows, key, target, out, failed = []) => {
    const rs = byW(rows);
    if (rs.length < 2 || target == null) return null;
    for (let i = 0; i < rs.length - 1; i++) {
      const a = rs[i], b = rs[i + 1], xa = a[key], xb = b[key];
      if (xa == null || xb == null || xa === xb) continue;
      if (failed.some((f) => a.w < f && f < b.w)) continue;
      if (target >= Math.min(xa, xb) && target <= Math.max(xa, xb)) {
        const f = (target - xa) / (xb - xa);
        if (out === "w") return Math.exp(Math.log(a.w) + f * (Math.log(b.w) - Math.log(a.w))) * FMIN;
        if (a[out] == null || b[out] == null) return null;
        return a[out] + f * (b[out] - a[out]);
      }
    }
    return null;
  };
  const fL = (v) => (v == null ? "—" : Math.round(v).toLocaleString("en-US"));
  const sgn = (d) => (d < 0 ? "−" : "+");
  const dpct = (v, base) => (v == null || !base ? "—" : `${sgn(v - base)}${Math.abs((v / base - 1) * 100).toFixed(1)}%`);
  const fmtMin = (d) => (Math.abs(d) >= 1e6 ? `${(Math.abs(d) / 1e6).toFixed(1)} M` : `${(Math.abs(d) / 1e3).toFixed(0)} k`);
  // S1 = same count as today (n_open = baseline cells): how much less travel?
  // S2 = same travel as today (multi = baseline cost): how many fewer locations?
  // Read off the MULTISTART frontier (feasible solutions, so the gains are achievable),
  // in native units; these need no λ. The λ columns say at which price the sweep gets there.
  const s1Lin = (F) => { if (!F) return "—"; const t = interp(F.rows, "n_open", F.baseline.cells, "multi", F.failed_w); return t == null ? "—" : `${sgn(t - F.baseline.cost)}${fmtMin(t - F.baseline.cost)} min · ${dpct(t, F.baseline.cost)}`; };
  const s1Log = (F) => { if (!F) return "—"; const t = interp(F.rows, "n_open", F.baseline.cells, "multi", F.failed_w); const m = interp(F.rows, "n_open", F.baseline.cells, "mean_t", F.failed_w); return t == null ? "—" : `${dpct(t, F.baseline.cost)}` + (m == null || F.baseline.mean_t == null ? "" : ` · ${sgn(m - F.baseline.mean_t)}${Math.abs(m - F.baseline.mean_t).toFixed(1)} min`); };
  const s2 = (F) => { if (!F) return "—"; const n = interp(F.rows, "multi", F.baseline.cost, "n_open", F.failed_w); return n == null ? "—" : `${sgn(n - F.baseline.cells)}${fL(Math.abs(n - F.baseline.cells))} · ${dpct(n, F.baseline.cells)}`; };
  const rowsC = data.filter((e) => opts.pick(e) && e.func.LINEAR && e.func.LINEAR.baseline);

  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText(opts.eyebrow, { x: 0.45, y: 0.28, w: 9, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  if (rowsC.some((e) => isES(e.region))) pgeuNote(slide);
  slide.addText([
    { text: "By how much: S1 and S2  ", options: { bold: true, color: INK } },
    { text: opts.titleRest, options: { color: NAVY } },
  ], { x: 0.45, y: 0.54, w: 12.5, h: 0.5, fontSize: 22, fontFace: "Georgia" });
  slide.addText("Gains in native units first — person-minutes and locations, read off the frontier and independent of any λ — then the λ at which the sweep reaches each point.",
    { x: 0.45, y: 1.0, w: 12.5, h: 0.3, fontSize: 10, color: MUTED, fontFace: "Calibri" });

  const n = rowsC.length;
  const fs = n > 24 ? 7.6 : n > 14 ? 8.6 : 10;                 // the NUTS-1 table holds 28 rows
  const rh = Math.max(0.17, Math.min(0.34, 5.0 / (n + 1)));
  const c0 = opts.labelWide ? 2.9 : 2.2;
  const dW = 1.2, lamW = (11.9 - c0 - 0.8 - 4 * dW) / 6;
  const colW = [c0, 0.8, dW, dW, dW, dW, lamW, lamW, lamW, lamW, lamW, lamW];

  const head = [opts.col0, "today #", "S1 · Δ travel (lin)", "S2 · Δ # (lin)", "S1 · Δ cost · Δ mean t (log)", "S2 · Δ # (log)", "λ S1 lin", "cross-λ lin", "λ S2 lin", "λ S1 log", "cross-λ log", "λ S2 log"];
  const body = [head.map((h, ci) => ({ text: h, options: { bold: true, color: "FFFFFF", fill: ci >= 6 ? "5B6B7B" : NAVY, fontSize: Math.min(fs, 9.5), align: ci === 0 ? "left" : "center", fontFace: "Calibri", margin: [2, 2, 2, 4] } }))];
  rowsC.forEach((e, i) => {
    const L = e.func.LINEAR, G = e.func.LOGISTIC;
    const cells = L.baseline.cells;
    const c = [opts.label(e), cells != null ? cells.toLocaleString("en-US") : "—",
      s1Lin(L), s2(L), s1Log(G), s2(G),
      fL(interp(L.rows, "sum_y", cells, "w", L.failed_w)), fL(crossLambda(e.region, "LINEAR")), fL(interp(L.rows, "multi", L.baseline.cost, "w", L.failed_w)),
      fL(G ? interp(G.rows, "sum_y", G.baseline.cells, "w", G.failed_w) : null), fL(crossLambda(e.region, "LOGISTIC")), fL(G ? interp(G.rows, "multi", G.baseline.cost, "w", G.failed_w) : null)];
    const fill = i % 2 ? PANEL : "FFFFFF";
    body.push(c.map((v, ci) => ({ text: v, options: { fontSize: ci >= 6 ? fs - 0.6 : fs, align: ci === 0 ? "left" : "center", color: ci >= 6 ? MUTED : INK, fill, fontFace: "Calibri", valign: "middle", margin: n > 24 ? [1, 2, 1, 3] : [2, 2, 2, 4] } })));
  });
  slide.addTable(body, { x: 0.7, y: 1.4, w: 11.9, colW, rowH: rh, border: { type: "solid", color: "D9E0E7", pt: 0.5 }, valign: "middle" });

  slide.addText([
    { text: "S1 = today's number of locations, travel minimised; S2 = today's travel, fewer locations. ", options: { bold: true, color: NAVY } },
    { text: "Δ columns are read off the multistart frontier by interpolation between adjacent sweep points — person-minutes (linear), dimensionless logistic cost with the mean minutes beside it, and locations — and need no λ. ", options: { color: MUTED } },
    { text: "λ = w · €100,000 is the price per location at which the sweep reaches that point; the €100,000 is a placeholder, not an estimate — the frontier, the Δs and the ranking of areas do not depend on it, only these € figures do. ", options: { color: MUTED } },
    { text: `cross-λ = the λ at the balanced-improvement crossing of the frontier — where the diagonal from today's point to the S1/S2 corner meets it (ranked on ${pr(PG.rankCross)}, mapped on ${pr(PG.xmap)}); it lies between λ S1 and λ S2. `, options: { color: MUTED } },
    { text: "“—” = the target lies outside the swept λ range, or in a stretch where the LP did not solve (time limit). ", options: { color: MUTED } },
    { text: `${listAnd(SUMMED.map((e) => e.name))} are the sums of their NUTS-1 regions at common λ (exact by separability, as the aggregate slide); Poland's direct country sweep has its own slide and is not in this table.`, options: { color: MUTED } },
  ], { x: 0.7, y: 6.72, w: 11.9, h: 0.66, fontSize: 8.6, italic: true, fontFace: "Calibri", valign: "top" });
}

// The optimization problem, as actually implemented in lp_run.jl
// (build_lp_warmstart / solve_at_w!): uncapacitated facility location, solved as
// an LP relaxation per λ, warm-started along the w-grid. merge_deck.ps1 moves this
// to position 3 via the marker "The optimization problem".
function optProblemSlide() {
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText("MODEL", { x: 0.45, y: 0.3, w: 9, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  if (DISJOINT.some((e) => isES(e.region))) pgeuNote(slide);   // the review box gives totals over all areas
  slide.addText([
    { text: "The optimization problem  ", options: { bold: true, color: INK } },
    { text: "— uncapacitated facility location on the road OD", options: { color: NAVY } },
  ], { x: 0.45, y: 0.56, w: 12.5, h: 0.5, fontSize: 22, fontFace: "Georgia" });

  // formulation panel (dark)
  slide.addShape(pptx.ShapeType.roundRect, { x: 0.5, y: 1.35, w: 6.6, h: 3.4, rectRadius: 0.06, fill: { color: INK }, line: { width: 0 } });
  const M = (t, o = {}) => ({ text: t, options: { fontFace: "Cambria Math", color: "FFFFFF", ...o } });
  // SOFT coverage (2026-07-10): a client need NOT be assigned; the unserved share is
  // priced at BIG. Factoring popᵢ keeps the objective on one line.
  slide.addText([
    M("min", { bold: true, color: "8FD4F0" }), M("x,y", { fontSize: 10, subscript: true, color: "8FD4F0" }),
    M("   Σᵢ popᵢ · [ Σⱼ c(tᵢⱼ)·xᵢⱼ  +  BIG·(1 − Σⱼ xᵢⱼ) ]   +   λ · Σⱼ yⱼ", {}),
  ], { x: 0.8, y: 1.5, w: 6.1, h: 0.4, fontSize: 14 });
  slide.addText("travel of the served share   +   the unserved share, priced at BIG   +   facility cost",
    { x: 0.8, y: 1.9, w: 6.1, h: 0.25, fontSize: 9, italic: true, fontFace: "Calibri", color: "9FB0C2" });
  slide.addText([
    [M("s.t.", { bold: true, color: "8FD4F0" }), M("  Σⱼ xᵢⱼ  ≤  1"), M("          a client MAY be left unserved", { fontFace: "Calibri", fontSize: 10.5, color: "FFD9A0" })],
    [M("      xᵢⱼ  ≤  yⱼ"), M("            only to open pharmacies", { fontFace: "Calibri", fontSize: 10.5, color: "9FB0C2" })],
    [M("      yⱼ ∈ {0,1}"), M("  →  relaxed to  0 ≤ yⱼ ≤ 1,   xᵢⱼ ≥ 0", { color: "FFD9A0" })],
  ].map((line) => line.map((seg, si) => ({ ...seg, options: { ...seg.options, breakLine: si === line.length - 1 } }))).flat(),
    { x: 0.8, y: 2.25, w: 6.1, h: 1.4, fontSize: 15, lineSpacingMultiple: 1.35 });
  slide.addText([
    M("i", { italic: true }), M(" = populated 1 km² cells (clients) · ", { fontFace: "Calibri", fontSize: 10.5, color: "C7D2DD" }),
    M("j", { italic: true }), M(" = candidate pharmacy cells · ", { fontFace: "Calibri", fontSize: 10.5, color: "C7D2DD" }),
    M("(i,j)", { italic: true }), M(" only where the road network gives tᵢⱼ ≤ t_max — the exported OD.  ", { fontFace: "Calibri", fontSize: 10.5, color: "C7D2DD" }),
    M("BIG", { italic: true, color: "FFD9A0" }), M(" = price of leaving a client unserved: 120 min (linear) / 1.0 (logistic saturation). Opening a facility only pays off where it saves more travel than λ.", { fontFace: "Calibri", fontSize: 10.5, color: "C7D2DD" }),
  ], { x: 0.8, y: 3.68, w: 6.05, h: 0.95, fontSize: 11, valign: "top" });

  // right column: ingredients
  const ing = (y, head, body, fs = 10.5) => {
    slide.addText(head, { x: 7.45, y, w: 5.4, h: 0.28, fontSize: 12.5, bold: true, color: NAVY, fontFace: "Calibri" });
    slide.addText(body, { x: 7.45, y: y + 0.27, w: 5.4, h: 0.62, fontSize: fs, color: MUTED, fontFace: "Calibri", valign: "top" });
  };
  ing(1.4, "c(t) — travel cost, t in minutes", "LINEAR c(t)=t; LOGISTIC (adapted logit) c(t)=1/(1+e^−(t−25)/10). The swept LPs run once per function.");
  ing(2.32, "λ = w · €100,000 — the price of a location (placeholder)", "Linear cost a + b·q reduces to λ·#open: b·q is ~constant while (nearly) all demand is served, so only the fixed cost a matters (approximately, under soft coverage). €100,000 is a placeholder, not an estimate: the frontier, S1/S2 and the rankings are invariant to it — only the € labels move with the true a.", 9.6);
  ing(3.36, "One LP per λ, exact", "JuMP + HiGHS dual simplex; the model is built once and re-solved along the w-grid from the previous optimal basis (lp_run.jl solve_at_w!) — millions of xᵢⱼ, minutes per point.");
  // review flags — modelling details the group should challenge
  slide.addShape(pptx.ShapeType.roundRect, { x: 7.45, y: 4.06, w: 5.4, h: 0.94, rectRadius: 0.05, fill: { color: "FBF5EA" }, line: { color: "B9791C", width: 1 } });
  slide.addText([
    { text: "⚠ For review:  ", options: { bold: true, color: "B9791C" } },
    { text: "each client's OD holds every candidate out to its 5 nearest EXISTING pharmacies (max_nr_facilities_per_client) — it shrinks the LP but limits reassignment choice, and it can bind at S2-level facility counts. Clients still unreachable within t_max are priced at BIG on BOTH sides — stranded in the baseline, optionally stranded in the LP — so ★ and frontier stay directly comparable. After the scope rules on " + pr(PG.scope) + " that is " + UNREACH.text + " Feedback welcome.", options: { color: INK } },
  ], { x: 7.58, y: 4.1, w: 5.16, h: 0.88, fontSize: 7.6, fontFace: "Calibri", valign: "top", lineSpacingMultiple: 0.96 });

  // bottom: bounds story
  slide.addShape(pptx.ShapeType.roundRect, { x: 0.5, y: 5.05, w: 12.33, h: 1.95, rectRadius: 0.06, fill: { color: PANEL }, line: { color: "D9E0E7", width: 1 } });
  slide.addText([
    { text: "Why the relaxation, and what it buys.  ", options: { bold: true, color: INK } },
    { text: "With yⱼ ∈ {0,1} this is the (NP-hard) uncapacitated facility-location problem (UFLP), in its strong disaggregated formulation — one xᵢⱼ ≤ yⱼ per OD pair, i.e. the full set of the “disaggregated cuts” that Rosa's La Poste deck (p11) adds only for each customer's closest facility — whose LP relaxation is known to be nearly integral, which the sweeps confirm (frac_y stays small). The LP optimum is a certified ", options: { color: MUTED } },
    { text: "lower bound", options: { bold: true, color: BASE } },
    { text: " (the grey dashed line); rounding x* to a real set of pharmacies (multistart, " + pr(PG.multistart) + ") gives a feasible ", options: { color: MUTED } },
    { text: "upper bound", options: { bold: true, color: MULTI } },
    { text: ` — the integer optimum is pinched between the two (over every swept point ${["LINEAR", "LOGISTIC"].map((fn) => `${gpct(ROWGAP[fn].lo)} to ${gpct(ROWGAP[fn].hi)} ${fn}`).join(", ")}; at S1/S2 at most ${gpct(Math.max(SCENGAP.LINEAR, SCENGAP.LOGISTIC))}).`, options: { color: MUTED, breakLine: true } },
    { text: "Relation to the p-median problem.  ", options: { bold: true, color: INK } },
    { text: "Imposing the count (Σⱼ yⱼ = p) instead of pricing it gives the p-median problem with costs c(tᵢⱼ) (pMP: Hakimi 1964; ReVelle & Swain 1970) — S1 at the baseline count is a p-median instance, in its soft-coverage form: a client may go unserved at BIG rather than be forced onto a far facility (an outside option / p-median with an upper bound on assignment cost). The λ-sweep is its Lagrangian relaxation w.r.t. that constraint (Cornuéjols, Fisher & Nemhauser 1977): it recovers only the p’s on the lower convex envelope of the p-median value function, so p-values in non-convex gaps are unreachable by any λ — there S1/S2 are interpolated between sweep points, or pinned exactly with the cardinality constraint (roadmap: better S1/S2 estimations). The swap polish of " + pr(PG.multistart) + " is the classic p-median vertex-substitution search. In the family tree of Rosa's deck (her p7): capacities Rⱼ on Σᵢ popᵢ·xᵢⱼ make it the CpMP; a coverage radius in place of c(t) makes it the MCLP — the saturating logistic c(t) is the smooth counterpart of that coverage objective (" + pr(PG.logistic) + ").", options: { color: MUTED } },
  ], { x: 0.75, y: 5.18, w: 11.85, h: 1.78, fontSize: 9.3, fontFace: "Calibri", valign: "top" });

  slide.addText("Implementation: lp_run.jl (build_lp_warmstart / solve_at_w!) · weights popᵢ = total residents of cell i (CLIENT_WEIGHT=total_pop) · OD from GeoDMS impedance_matrix_od64, t = seconds/60.",
    { x: 0.5, y: 7.05, w: 12.33, h: 0.3, fontSize: 8.5, italic: true, color: MUTED, fontFace: "Calibri" });
}

// How the fractional LP solution is rounded to real pharmacies — the multistart
// CHOICE-SET slide: how each client's candidate set is bounded, measured evidence that
// the bound binds at S2, and why widening it is a precondition for the RSSV route.
// merge_deck.ps1 moves this to position 5 via the marker "The choice set".
function choiceSetSlide() {
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText("CHOICE SET", { x: 0.45, y: 0.3, w: 9, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  slide.addText([
    { text: "The choice set  ", options: { bold: true, color: INK } },
    { text: "— where the 5-nearest rule binds, and why widening it precedes RSSV", options: { color: NAVY } },
  ], { x: 0.45, y: 0.56, w: 12.5, h: 0.5, fontSize: 20, fontFace: "Georgia" });
  slide.addText("Each client is connected to every candidate cell within the road distance to its 5th-nearest EXISTING pharmacy (or 120 min). That radius holds ~70–90 candidates on average — so it is not “5 choices”, it is a radius fixed by today’s five. When the optimiser removes facilities, the radius does not grow.",
    { x: 0.45, y: 1.0, w: 12.5, h: 0.45, fontSize: 10, color: MUTED, fontFace: "Calibri", valign: "top" });

  const box = (x, w, tint, fill, head, items, foot) => {
    slide.addShape(pptx.ShapeType.roundRect, { x, y: 1.58, w, h: 4.3, rectRadius: 0.05, fill: { color: fill }, line: { color: tint, width: 1 } });
    slide.addText(head, { x: x + 0.2, y: 1.66, w: w - 0.4, h: 0.3, fontSize: 13, bold: true, color: tint, fontFace: "Calibri" });
    slide.addText(items.map((t) => ({ text: t, options: { bullet: { indent: 12 }, breakLine: true } })),
      { x: x + 0.22, y: 2.02, w: w - 0.44, h: 3.15, fontSize: 9.4, color: INK, fontFace: "Calibri", lineSpacingMultiple: 1.0, paraSpaceAfter: 5, valign: "top" });
    if (foot) slide.addText(foot, { x: x + 0.22, y: 5.22, w: w - 0.44, h: 0.6, fontSize: 9.2, bold: true, color: tint, fontFace: "Calibri", valign: "top" });
  };

  box(0.4, 4.1, "B9791C", "FBF5EA", "Where it binds — measured at S2", [
    "Norway at S2 (429 of 757 open): 2,642 cells / 949,030 residents — 18.6% of the population — have exactly ONE open facility left inside their radius. Closing it would strand them at BIG, so the optimiser must keep it open even where a 6th-nearest pharmacy would serve them.",
    "SE1 at S2 (221 of 388): 12.7% one closure away; SE2 at S2 (278 of 452): 12.0%, 529,700 residents. These are the areas the ranked lists now put on top — the sparse Nordic ones — and exactly where the radius binds hardest.",
    "On the OECD Italian data the pressure is gone from ITF (1.8% at S2, 0% stranded; 28.6 candidates per client): its earlier 9% + 24% was the ESPON list missing three pharmacies in five. Measured on the S1/S2 pinned by bisection (#52).",
  ], "The frontier is under-estimated wherever the radius, not the geography, decides who can be served.");

  box(4.72, 4.1, "1E7A52", "F0F6F2", "Why widening helps", [
    "More existing and potential locations per client → a wider radius → the optimiser can consolidate further without stranding anyone → S2 reaches the baseline travel cost with fewer facilities.",
    "The gain is concentrated exactly where the lists rank improvement potential: the areas with the most one-option clients.",
    "Keep the EXISTING-side radius at 5 for the baseline, so ★ stays comparable with earlier decks; widen the CANDIDATE side only.",
    "Cost: a wider radius enlarges the full OD (build time, memory) and the exact solve on small areas.",
  ], "A cheap experiment: one area, radius 5 → 10, compare S2 facility count and stranding.");

  box(9.04, 4.1, "0B6E99", "EEF5FA", "Why RSSV requires it", [
    "RSSV (Albuquerque, Figueiredo & Genre-Grandpierre 2026, arXiv 2607.22666 — Rosa's p12) solves many sub-problems on random CANDIDATE subsets Jᵤ with the FULL client set. Every client must still reach some sampled candidate — otherwise it is stranded at BIG for that sub-problem alone, and those spurious penalties corrupt the spatial votes.",
    "The chance that a random Jᵤ leaves a client with no reachable candidate falls as the radius widens. A thin radius makes voting noisy; a wide one makes it robust.",
    "So the two size-control knobs trade against each other: under RSSV, size control moves from pruning per client to sample → vote → filter → exact solve. Widening the radius is the precondition, not a nicety.",
    "Stratified (not uniform) sampling lets a narrower radius suffice — a lever to trade against OD size.",
  ], "Sequence: widen the candidate radius → RSSV (sample → solve → vote → filter) → exact MIP on the reduced set → post-optimisation, as in her flow.");

  slide.addShape(pptx.ShapeType.roundRect, { x: 0.4, y: 6.05, w: 12.75, h: 0.62, rectRadius: 0.05, fill: { color: "F2F5F8" }, line: { color: "5B6B7B", width: 1 } });
  slide.addText([
    { text: "Fixed (#52): ", options: { bold: true, color: "1E7A52" } },
    { text: "S1 and S2 used to be read off the nearest swept λ grid point — a coarse read anywhere (S1 was more than 10% off today’s count in 22 of 74 sweeps) and in 5 areas the same point for both (SE2’s delivered S1 had 309 open, not 452). Both are now pinned by bisection the moment their bracket closes: " + pinText() + ", country-level Poland, the largest LP, included. The exported S1/S2 location files (#45) and everything measured on them, this slide included, are on the pinned points.", options: { color: INK } },
  ], { x: 0.6, y: 6.12, w: 12.4, h: 0.52, fontSize: 8.8, fontFace: "Calibri", valign: "top" });
}

// SCOPE slide: the two decisions that determine WHICH demand and WHICH network the
// model sees. Both changed after the previous deck, so its figures are not comparable.
// merge_deck.ps1 moves this to position 4 via the marker "What the model covers".
function scopeSlide() {
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText("SCOPE", { x: 0.45, y: 0.3, w: 9, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  slide.addText([
    { text: "What the model covers  ", options: { bold: true, color: INK } },
    { text: "— and what it deliberately excludes", options: { color: NAVY } },
  ], { x: 0.45, y: 0.56, w: 12.5, h: 0.5, fontSize: 22, fontFace: "Georgia" });
  slide.addText("Under soft coverage every resident the model cannot route to a pharmacy is priced at BIG (120 min). That is right for someone who is genuinely remote — and wrong when the network or the supply data is simply missing, because it turns a DATA gap into apparent policy headroom. Two rules separate the cases.",
    { x: 0.45, y: 1.0, w: 12.5, h: 0.42, fontSize: 10, color: MUTED, fontFace: "Calibri", valign: "top" });

  const panel = (x, tint, fill, head, sub, rows, foot) => {
    slide.addShape(pptx.ShapeType.roundRect, { x, y: 1.55, w: 6.25, h: 4.15, rectRadius: 0.05, fill: { color: fill }, line: { color: tint, width: 1 } });
    slide.addText(head, { x: x + 0.22, y: 1.64, w: 5.85, h: 0.3, fontSize: 13.5, bold: true, color: tint, fontFace: "Calibri" });
    slide.addText(sub, { x: x + 0.22, y: 1.95, w: 5.85, h: 0.62, fontSize: 10, color: INK, fontFace: "Calibri", valign: "top" });
    slide.addText(rows.map((t) => ({ text: t, options: { bullet: { indent: 12 }, breakLine: true } })),
      { x: x + 0.24, y: 2.6, w: 5.8, h: 2.5, fontSize: 9.5, color: INK, fontFace: "Calibri", lineSpacingMultiple: 1.0, paraSpaceAfter: 5, valign: "top" });
    slide.addText(foot, { x: x + 0.24, y: 5.1, w: 5.8, h: 0.55, fontSize: 9.5, bold: true, color: tint, fontFace: "Calibri", valign: "top" });
  };

  panel(0.4, "1E7A52", "F0F6F2",
    "1 · Road network — per landbody",
    "The largest strongly-connected network is kept for EVERY separate landbody, not just the single largest one in the study area.",
    ["Before, one component survived per study area, so island networks — and the ferry links inside them — were discarded entirely.",
     "Sicilia and Sardegna are two separate landbodies, so at most one of them could ever be kept.",
     "No source data changed: the links were always in the TomTom extract, they were being pruned."],
    "ITG: mean travel 22.3 → 4.9 min · unreachable residents 983,169 → 591 (on the ESPON list; 2.0 min and 1,682 on the OECD list, next box)");

  panel(6.9, "B9791C", "FBF5EA",
    "2 · Regions the model cannot serve at all",
    "If more than 50% of a NUTS region's inhabitant locations are absent from the OD matrix, the WHOLE region is excluded — its population AND its candidate locations.",
    ["Level: NUTS3 where populated, otherwise NUTS2, otherwise NUTS1.",
     "Judged on the EXISTING network, so the baseline and the λ-sweep always agree on who is in scope.",
     "Excluded today: PT200 Azores (919 cells, 212,855 residents) and PT300 Madeira (419 cells, 244,867 residents) — both 100% absent. They hold population but no pharmacy anywhere in the source data, so no network fix could reach them.",
     "No other area comes near the threshold: it is 100% or far below."],
    "Portugal: baseline travel −62% · mean 8.64 → 3.47 min · figures now cover the MAINLAND ONLY");

  slide.addShape(pptx.ShapeType.roundRect, { x: 0.4, y: 5.85, w: 12.75, h: 0.82, rectRadius: 0.05, fill: { color: "F2F5F8" }, line: { color: "5B6B7B", width: 1 } });
  slide.addText([
    { text: "⚠ Not comparable with the previous deck, and Italy not with the previous one either.  ", options: { bold: true, color: "B9791C" } },
    { text: "Both rules change which residents are counted, so baselines, frontiers and the ranked lists all shift. And since 7 Sep the Italian pharmacies are the OECD-geolocated Ministry of Health list — 20,635 instead of the ESPON shapefile's 12,991 (ITF 1,951 → 4,955): the “improvement potential” the earlier decks ranked ITF and ITG first on was mostly pharmacies missing from the DATA. Hungary (OECD-geocoded; 3,210 since the OECD file of 23 Dec) and Finland (797) came in September, Bulgaria, Croatia, Romania and Spain in December (Romania and Spain as their NUTS-1 regions, Spain without the Canary Islands): " + SWEPT.length + " areas swept, " + DISJOINT.length + " disjoint in the aggregate.", options: { color: INK } },
  ], { x: 0.6, y: 5.93, w: 12.4, h: 0.72, fontSize: 9.3, fontFace: "Calibri", valign: "top" });

  // Known gaps in the study-area boundaries, found with the #56 grids (26 Dec 2026) and recorded,
  // not repaired before the delivery of January 2027. The coastal estimate and the Swedish count
  // are the #56 check's figures; the Portuguese island cells come from the sweep's baseline.
  const PT = DISJOINT.find((e) => e.region === "Portugal")?.func.LINEAR?.baseline;
  const ptText = PT && PT.unreach_cells
    ? `; and ${PT.unreach_cells} populated cells on the Azores and Madeira (${nf0(PT.unreach_pop)} residents) escape the exclusion in box 2, because their centres lie outside the NUTS polygons, so they stay in as unreachable`
    : "";
  slide.addText("Known gaps in the study-area boundaries, recorded and not repaired before the January 2027 delivery: a coastal 1-km cell whose centre lies in the sea belongs to no study area (estimated 2.0 million residents, 0.58% of the 343 million in the study, most in Spain, Italy and Norway); "
    + "areas swept as NUTS-1 regions count residents whose pharmacies within 120 min all lie across a regional border as unreachable (Sweden: 37,425)" + ptText + ".",
    { x: 0.5, y: 6.78, w: 12.33, h: 0.55, fontSize: 8.3, italic: true, color: MUTED, fontFace: "Calibri", valign: "top" });
}

// method in lp_run.jl (multistart_round / swap_round! / travel_of), and why the
// result is an upper bound. merge_deck.ps1 moves this to position 6 via the
// marker "How multistart rounds".
// TANGENT slide (REGIO review, Brons/BN comments 41-42): before any frontier is shown,
// show how ONE lambda picks ONE point -- the objective is a straight line of slope -lambda
// in the (#open, travel) plane and its optimum is a tangency with the feasible set. Two
// lambdas give two tangencies; the sweep over the 1-2-5 grid traces the envelope. The
// PNG is drawn from the Netherlands LINEAR rows by tangent_chart.py.
// merge_deck.ps1 moves this to position 10 via the marker "How one .* picks one point".
function tangentSlide() {
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText("METHOD", { x: 0.45, y: 0.3, w: 9, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  slide.addText([
    { text: "How one λ picks one point  ", options: { bold: true, color: INK } },
    { text: "— and how a sweep over λ traces the frontier", options: { color: NAVY } },
  ], { x: 0.45, y: 0.56, w: 12.5, h: 0.5, fontSize: 22, fontFace: "Georgia" });
  slide.addText("The sweep never fixes a value of λ. Each λ is one slope; the solver returns the point of the feasible set where a line of that slope touches. Netherlands, LINEAR c(t) = t, multistart-rounded solutions; the ★ is today’s network.",
    { x: 0.45, y: 1.0, w: 12.5, h: 0.42, fontSize: 10, color: MUTED, fontFace: "Calibri", valign: "top" });

  const p = join(__dir, "charts", "lambda_tangent.png");
  if (existsSync(p)) slide.addImage({ path: p, x: 0.35, y: 1.5, w: 8.1, h: 4.93 });

  const step = (y, h, tint, fill, head, body) => {
    slide.addShape(pptx.ShapeType.roundRect, { x: 8.65, y, w: 4.45, h, rectRadius: 0.05, fill: { color: fill }, line: { color: tint, width: 1 } });
    slide.addText(head, { x: 8.83, y: y + 0.07, w: 4.1, h: 0.28, fontSize: 12, bold: true, color: tint, fontFace: "Calibri" });
    slide.addText(body, { x: 8.83, y: y + 0.36, w: 4.12, h: h - 0.42, fontSize: 9.3, color: INK, fontFace: "Calibri", valign: "top" });
  };
  step(1.5, 1.2, "5B6B7B", "F2F5F8", "1 · The objective is a line",
    "We minimise  travel + λ · #open.  Every solution with the same objective value C lies on the line  travel = C − λ · #open:  slope −λ, and the lower the line, the cheaper the solution.");
  step(2.8, 1.45, "0B6E99", "EEF5FA", "2 · The optimum is a tangency",
    "Slide the line down until it last touches the feasible set. That touching point is the λ-optimum. λ₁ = €10,000 per facility touches at 3,220 open (22.6 M person-minutes); λ₂ = €50,000 touches at 831 open (74.7 M). A steeper slope buys fewer, busier pharmacies.");
  step(4.35, 1.2, "1E7A52", "F0F6F2", "3 · Many λ → the frontier",
    "Two λ give two tangencies; the 1-2-5 grid gives ~30. Their lower-left envelope is the Pareto frontier of the next slides. The frontier itself needs no λ — λ only says which point on it a decision-maker would pick.");
  step(5.65, 1.3, "B9791C", "FBF5EA", "What a tangency cannot reach",
    "A point in a concave dent of the frontier is never a tangency, whatever λ. Such points — and an exact count such as “today’s 1,615” — need a fixed-#open solve — a p-median instance (" + pr(PG.opt) + "). S1/S2 are now pinned by bisection over λ, to within 1% of today's count and travel (#52, " + pr(PG.choice) + "); the exact fixed-count solve stays on the roadmap for the integrality gap (" + pr(PG.roadmap) + ").");
}

function multistartSlide() {
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText("FROM FRACTIONS TO PHARMACIES", { x: 0.45, y: 0.3, w: 9, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  slide.addText([
    { text: "How multistart rounds the LP relaxation  ", options: { bold: true, color: INK } },
    { text: "— and why it is an upper bound", options: { color: NAVY } },
  ], { x: 0.45, y: 0.56, w: 12.5, h: 0.5, fontSize: 22, fontFace: "Georgia" });

  const steps = [
    ["Fix the count", "p = round(Σ yⱼ*) — the integer pharmacy count nearest the LP's fractional total, so every rounded point stays on the same axis as the relaxation."],
    ["Seed 10 candidate sets", "top-p by x* and the lazy-greedy set (CELF, Leskovec et al. 2007 — marginal travel gains are submodular), so the result can never be worse than either; plus 8 x*-weighted random draws (Efraimidis–Spirakis 2006 A-Res); must-open pharmacies (x*≈1) are always kept."],
    ["Polish by swaps", "best-improving open↔closed swaps over the fractional pool — the classic p-median vertex-substitution search, in its fast-interchange form (Resende & Werneck 2007). Each swap is accepted only if the exact travel delta improves — cost strictly decreases, ≤ 12 rounds per seed."],
    ["Score coverage-honestly, keep the best", "every client priced at its nearest open pharmacy, c(t); a client left with no open pharmacy in the OD (stranded) is priced at BIG — 120 min (linear) / 1.0 (logistic), the same price as in the LP and the baseline, so abandoning remote clusters is never free. Lowest total wins."],
  ];
  const y0 = 1.42, dy = 0.98;
  steps.forEach((s, i) => {
    const y = y0 + i * dy;
    slide.addShape(pptx.ShapeType.roundRect, { x: 0.5, y, w: 0.44, h: 0.44, rectRadius: 0.22, fill: { color: NAVY }, line: { width: 0 } });
    slide.addText(String(i + 1), { x: 0.5, y, w: 0.44, h: 0.44, align: "center", valign: "middle", fontSize: 16, bold: true, color: "FFFFFF", fontFace: "Calibri" });
    slide.addText(s[0], { x: 1.12, y: y - 0.02, w: 6.4, h: 0.3, fontSize: 14, bold: true, color: INK, fontFace: "Calibri" });
    slide.addText(s[1], { x: 1.12, y: y + 0.27, w: 6.55, h: 0.68, fontSize: 10.5, color: MUTED, fontFace: "Calibri", valign: "top" });
  });

  // right panel: the upper-bound argument (verified against lp_run.jl)
  slide.addShape(pptx.ShapeType.roundRect, { x: 8.0, y: 1.42, w: 4.83, h: 3.9, rectRadius: 0.06, fill: { color: "F0F6F2" }, line: { color: "1E7A52", width: 1 } });
  slide.addText("Why this is an upper bound ✓", { x: 8.2, y: 1.54, w: 4.45, h: 0.3, fontSize: 13, bold: true, color: "1E7A52", fontFace: "Calibri" });
  slide.addText([
    { text: "The rounded set is a feasible point of the same (soft-coverage) problem with p = n_open pharmacies actually open: every client is assigned to its nearest open pharmacy or explicitly left unserved at BIG. Feasible ⟹ its travel is ≥ the optimum with p pharmacies, which by weak duality on the priced count is ≥ the LP value moved to that integer count:", options: { color: INK, breakLine: true } },
    { text: "", options: { breakLine: true, fontSize: 4 } },
    { text: "relax + λ·(Σy* − p)  ≤  optimum with p  ≤  multistart", options: { bold: true, color: "1E7A52", align: "center", breakLine: true } },
    { text: "", options: { breakLine: true, fontSize: 4 } },
    { text: "Rigorous throughout — no caveat needed. Under soft coverage leaving a client unserved is part of the feasible space, and it is priced at the same BIG in the LP bound, in the rounding and in the baseline. The unserved count is reported next to every figure.", options: { color: MUTED, breakLine: true } },
    { text: "", options: { breakLine: true, fontSize: 4 } },
    { text: "The multi-vs-relax column in the end tables is therefore a certified optimality gap on travel at that pharmacy count: the integer optimum lies inside it. ", options: { color: INK, italic: true } },
    { text: "The shift λ·(Σy* − p) is at most λ/2; it matters only where rounding opens more pharmacies than Σy*, which made a few gaps slightly negative before (#55). For the logistic variant the bound is on the transformed cost c(t), not on minutes; mean_t is reported alongside and carries no bound.", options: { color: MUTED, italic: true, breakLine: true } },
  ], { x: 8.2, y: 1.88, w: 4.45, h: 3.38, fontSize: 9.6, fontFace: "Calibri", valign: "top", lineSpacingMultiple: 1.0 });

  slide.addShape(pptx.ShapeType.roundRect, { x: 0.5, y: 5.5, w: 12.33, h: 1.25, rectRadius: 0.06, fill: { color: PANEL }, line: { color: "D9E0E7", width: 1 } });
  slide.addText([
    { text: "Checked against the implementation (lp_run.jl).  ", options: { bold: true, color: INK } },
    { text: "An LP-guided matheuristic. The swap profit is the exact per-swap travel change (gain − loss + interaction term — verified case-by-case), so polish is monotone and multistart ≤ min(top-p, greedy) by construction; the final choice re-evaluates every polished set from scratch (travel_of). Deterministic: fixed RNG seed, so decks reproduce. Cost: seconds per point — the LP solve dominates.", options: { color: MUTED } },
  ], { x: 0.75, y: 5.65, w: 11.85, h: 1.0, fontSize: 11, fontFace: "Calibri", valign: "top" });

  slide.addText("lp_run.jl: multistart_round (seeds), swap_round! (fast interchange), travel_of (coverage-honest metric), assign_nearest (final assignment) · MS_RESTARTS=10, MS_ROUNDS=12, MS_SEED fixed.",
    { x: 0.5, y: 6.95, w: 12.33, h: 0.3, fontSize: 8.5, italic: true, color: MUTED, fontFace: "Calibri" });
}

// Maps slide after an area's results slide, where nl_maps.jl + nl_maps.py rendered one
// (doc/charts/maps_<region>_LINEAR.png: travel time to the nearest open pharmacy per 1-km
// client cell, baseline | S1 | S2, in the classes of Classifications.dms). Replaces the
// hand-made GeoDMS screenshot of 21 May 2026 that merge_deck.ps1 used to carry over.
function mapsSlide(e) {
  const p = mapsPath(e);
  if (!existsSync(p)) return;
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText(e.title, { x: 0.45, y: 0.26, w: 9, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  slide.addText([
    { text: e.name + "  ", options: { bold: true, color: INK } },
    { text: "— travel time to the nearest open pharmacy: today, S1, S2", options: { color: NAVY } },
  ], { x: 0.45, y: 0.52, w: 12.4, h: 0.5, fontSize: 22, fontFace: "Georgia" });
  const L = e.func.LINEAR, s1 = L.scen.S1, s2 = L.scen.S2;
  slide.addText([
    { text: "LINEAR cost, pinned scenarios (#52).  ", options: { bold: true, color: NAVY } },
    { text: `Each 1-km client cell coloured by its road travel time to the nearest OPEN pharmacy, in the classes of the model's own classification (0–2 … 30–60, > 60 min). ` +
            `S1 keeps today's count (${s1 ? s1.n_open.toLocaleString() : "—"} open) and moves pharmacies where they cut travel most; S2 keeps today's travel with ${s2 ? s2.n_open.toLocaleString() : "—"} open. ` +
            `A cell with no open pharmacy among its five nearest candidates is stranded (marked) and priced at BIG in the sweep.`, options: { color: MUTED } },
  ], { x: 0.45, y: 1.05, w: 12.4, h: 0.5, fontSize: 9.5, fontFace: "Calibri", valign: "top" });
  slide.addImage({ path: p, x: 0.45, y: 1.6, w: 12.4, h: 5.0 });
  slide.addText("Means are population-weighted, a stranded cell at the 120-min cutoff. From the arrows the sweep writes for the baseline and the pinned S1/S2 (lambda_sweep/LINEAR/{baseline,S1,S2}/traveltime.arrow); doc/nl_maps.jl → doc/nl_maps.py.",
    { x: 0.45, y: 6.75, w: 12.4, h: 0.3, fontSize: 8.5, italic: true, color: MUTED, fontFace: "Calibri" });
}

// TERMINOLOGY slide (16 Sep 2026): one vocabulary across the three seminar decks — this
// one, Lewis's "Benchmarking access to pharmacies" (JRC draft, 15 Sep 2026) and Rosa
// Figueiredo's "Balancing equity and efficiency — the case of La Poste in France"
// (OECD/EC seminar, Ispra, 18 Sep 2026). Page numbers in their columns are their own.
// Generated last, after the logistic slide, so no page reference elsewhere shifts.
function terminologySlide() {
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText("TERMINOLOGY", { x: 0.45, y: 0.28, w: 9, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  slide.addText([
    { text: "Terminology bridge  ", options: { bold: true, color: INK } },
    { text: "— this deck · Lewis's benchmarking deck · Rosa's La Poste deck", options: { color: NAVY } },
  ], { x: 0.45, y: 0.54, w: 12.5, h: 0.5, fontSize: 20, fontFace: "Georgia" });
  slide.addText("Same objects, three vocabularies. Where a name differs, this deck now carries the other deck's term next to its own; where a concept exists in one deck only, the cell says so. Page numbers are each deck's own.",
    { x: 0.45, y: 1.0, w: 12.5, h: 0.32, fontSize: 10, color: MUTED, fontFace: "Calibri", valign: "top" });
  const rows = [
    ["", "this deck", "Lewis — Benchmarking access to pharmacies", "Rosa — Balancing equity and efficiency (La Poste, PACA)"],
    ["today's network", "★ baseline (current); catchments by road (" + pr(PG.desc) + ")", "current situation (p15, p21)", "Current; “Actual %” = share of today's sites an optimum keeps (p16)"],
    ["the trade-off", "#locations vs travel cost — the Pareto frontier (" + pr(PG.pareto) + ")", "proximity vs efficiency; the trilemma collapses once the population distribution is given (p3–5, p15)", "efficiency vs equity: pMP vs MCLP; objective value against p (p16–17)"],
    ["λ", "price per location, w · €100,000 placeholder; the slope of the tangent (" + pr(PG.opt) + ", " + pr(PG.tangent) + ")", "lambda = preference for efficiency over proximity (p11)", "not swept — p is fixed per instance; λ is the multiplier of Σⱼ yⱼ = p (" + pr(PG.opt) + " here)"],
    ["fixed-count problem", "p-median at Σⱼ yⱼ = p (" + pr(PG.opt) + "); S1 is one instance", "S1 — fix the number of facilities (p16)", "pMP (Hakimi 1964); with capacities Rⱼ the CpMP (p5, p7)"],
    ["coverage", "soft coverage: an unserved client is priced at BIG; the logistic c(t) saturates (" + pr(PG.opt) + ", " + pr(PG.logistic) + ")", "logistic: beyond 60 min equally disliked (p14)", "MCLP within radius r (5 km); territorial coverage ≥1 / ≤1 per zone, multi-scale nested (p8–9)"],
    ["gap to the frontier", "S1 Δ travel and S2 Δ # in native units; the improvement rectangle (" + pr(PG.tables) + ", " + pr(PG.rect) + ")", "distance between cross-lambda and the current situation (p21)", "RIC = (Sol_X − Sol_pMP) / Sol_pMP × 100 at equal p (p16); knee points (p17)"],
    ["position on the frontier", "λ at the balanced-improvement crossing (" + pr(PG.rankCross) + "); against today's density (" + pr(PG.scatter) + ")", "cross-lambda — a revealed network preference, by OECD archetype (p21–24)", "knee point of the objective-vs-p curve (p17, p23)"],
    ["lower bound", "LP relaxation of the UFLP, strong disaggregated formulation (" + pr(PG.opt) + ")", "“LP … a plausible lower band” (p26)", "pMP + disaggregated cuts for the closest facility, lifted p-cover, location upper bound (p11)"],
    ["integer solution", "multistart: top-p, CELF greedy, weighted draws, swap polish (" + pr(PG.multistart) + ")", "“multipart heuristic … upper band” (p26)", "post-optimisation after the final solve (p12)"],
    ["scale", "full candidate set; radius = 5 nearest existing pharmacies (" + pr(PG.choice) + ")", "small countries and NUTS1 regions (p15)", "RSSV: random sampling → sub-problems → spatial voting → filtering → final solve (p12)"],
    ["from today's network", "roadmap item (" + pr(PG.roadmap) + ")", "subsidy to bring everybody nearby; extra travel if small facilities go (p4)", "optimal removal / optimal addition from the current network; relocations allowed (p17–18)"],
    ["distribution", "stranded count; catchment percentiles (" + pr(PG.desc) + ")", "distance to the nearest pharmacy by degree of urbanisation (p6, p8)", "Gini, % within 5 km, max / avg distance, communes served (p16, p24)"],
    ["capacity", "catchment-cap ladder, explored and dropped (" + pr(PG.cap) + ")", "—", "CpMP with synthetic capacities: Voronoi cells → demand bins → sampled (p21)"],
  ];
  const body = rows.map((r, ri) => r.map((c, ci) => ({
    text: c, options: {
      fontSize: ri === 0 ? 8.6 : 8.0, bold: ri === 0 || ci === 0, align: "left",
      color: ri === 0 ? "FFFFFF" : (ci === 0 ? NAVY : INK),
      fill: ri === 0 ? NAVY : (ri % 2 ? PANEL : "FFFFFF"), fontFace: "Calibri", valign: "middle", margin: [1, 3, 1, 4],
    },
  })));
  slide.addTable(body, { x: 0.45, y: 1.38, w: 12.45, colW: [1.5, 3.55, 3.55, 3.85], rowH: 0.3, border: { type: "solid", color: "D9E0E7", pt: 0.5 }, valign: "middle" });
  slide.addText([
    { text: "Sources.  ", options: { bold: true, color: INK } },
    { text: "Lewis Dijkstra, Chris Jacobs-Crisioni, Maarten Hilferink & Jip Claassens, “Benchmarking access to pharmacies” (JRC draft, 15 Sep 2026; its p15, p16 and p27 share this deck's " + pr(PG.pareto) + ", " + pr(PG.scenBase) + " and " + pr(PG.tangent) + "). Rosa Figueiredo, Felipe Albuquerque & Cyrille Genre-Grandpierre, “Balancing equity and efficiency — the case of La Poste in France”, OECD/EC knowledge-sharing seminar, Ispra, 18 Sep 2026; the method is arXiv 2607.22666.  ", options: { color: MUTED } },
    { text: "Caution on cross-lambda: ", options: { bold: true, color: "B9791C" } },
    { text: "for one and the same geography it is lower the more pharmacies there are today, so across areas it moves with residents per pharmacy (" + pr(PG.desc[0]) + ") as well as with policy — read it next to that table.", options: { color: MUTED } },
  ], { x: 0.45, y: 6.58, w: 12.45, h: 0.8, fontSize: 8.4, italic: true, fontFace: "Calibri", valign: "top" });
}

// Travel time per resident by degree of urbanisation (doc/degurba_gains.csv, written by
// degurba_gains.py + degurba_gains.jl; charts by degurba_chart.py): today against S1 and S2,
// over all disjoint areas, then per country. Placed right after the aggregate slide.
const DEG_CLASSES = ["Cities", "Towns and suburbs", "Villages", "Sparse rural"];
const DEG_NOTE = "Per 1 km cell the road travel time to the nearest pharmacy today and to the nearest open location of S1 and S2 of the cell's own area and travel-cost function; means are weighted by residents. Classes: the DEGURBA 2021 level-2 grid (GHSL, on the population grid) grouped as in Locations.dms — Cities (130), Towns and suburbs (221–223), Villages (313), Sparse rural (310–312). As in the sweep baseline, cells no candidate location reaches within 120 min are left out, a resident without an open location within 120 min counts at 120 min, and the Azores and Madeira are out (#49).";
const degRow = (fn, scope, cls) => DEG.find((r) => r.func === fn && r.scope === scope && r.degurba === cls);

function degurbaSlide() {
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText(`BY DEGREE OF URBANISATION · ALL ${DISJOINT.length} AREAS`, { x: 0.45, y: 0.26, w: 11, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  if (DISJOINT.some((e) => isES(e.region))) pgeuNote(slide);
  slide.addText([
    { text: "Who gains where  ", options: { bold: true, color: INK } },
    { text: "— S1 and S2 by degree of urbanisation, mean travel time per resident", options: { color: NAVY } },
  ], { x: 0.45, y: 0.52, w: 12.4, h: 0.5, fontSize: 22, fontFace: "Georgia" });
  // the reading, from the numbers: in which classes S1 and S2 are shorter or longer than today;
  // a change smaller than DEG_SAME minutes counts as about the same
  const DEG_SAME = 0.1;   // minutes per resident (6 s)
  const dv = (fn, c, k) => degRow(fn, "All areas", c)[k] - degRow(fn, "All areas", c).base;
  const read = ["LINEAR", "LOGISTIC"].map((fn) => {
    const sh = (k) => DEG_CLASSES.filter((c) => dv(fn, c, k) <= -DEG_SAME);
    const lo = (k) => DEG_CLASSES.filter((c) => dv(fn, c, k) >= DEG_SAME);
    const eq = (k) => DEG_CLASSES.filter((c) => Math.abs(dv(fn, c, k)) < DEG_SAME);
    const SH = { "Cities": "cities", "Towns and suburbs": "towns/suburbs", "Villages": "villages", "Sparse rural": "sparse rural" };
    const nm = (cs) => listAnd(cs.map((c) => SH[c])) || "no class";
    const s1 = sh("s1").length === DEG_CLASSES.length ? "S1 is shorter in every class" : `S1 is shorter in ${nm(sh("s1"))}`;
    const s2 = `S2 longer in ${nm(lo("s2"))}, ` + (eq("s2").length ? `about the same in ${nm(eq("s2"))}, ` : "") + `shorter in ${nm(sh("s2"))}`;
    return `${fn}: ${s1}; ${s2}.`;
  }).join("  ");
  slide.addText(read, { x: 0.45, y: 1.06, w: 12.4, h: 0.3, fontSize: 10, color: MUTED, fontFace: "Calibri" });
  for (const [fn, x] of [["LINEAR", 0.32], ["LOGISTIC", 6.42]]) {
    const cp = join(__dir, "charts", `degurba_${fn}.png`);
    if (existsSync(cp)) slide.addImage({ path: cp, x, y: 1.45, w: 5.85, h: 3.2 });
  }
  const f2 = (v) => v.toFixed(2);
  const dd = (v, b0) => `${f2(v)} (${Math.abs(v - b0) < 0.005 ? "±" : v < b0 ? "−" : "+"}${Math.abs(v - b0).toFixed(2)})`;
  const all = degRow("LINEAR", "All areas", "All classes");
  const head = ["degree of urbanisation", "residents", "share", "today (min)", "S1 lin", "S2 lin", "S1 log", "S2 log"];
  const body = [head.map((h, ci) => ({ text: h, options: { bold: true, color: "FFFFFF", fill: NAVY, fontSize: 9, align: ci === 0 ? "left" : "center", fontFace: "Calibri" } }))];
  [...DEG_CLASSES, "All classes"].forEach((c, i) => {
    const L = degRow("LINEAR", "All areas", c), G = degRow("LOGISTIC", "All areas", c);
    const cells = [c === "All classes" ? "all residents" : c, `${(L.pop / 1e6).toFixed(1)} M`, `${(100 * L.pop / all.pop).toFixed(0)}%`, f2(L.base),
      dd(L.s1, L.base), dd(L.s2, L.base), dd(G.s1, G.base), dd(G.s2, G.base)];
    const tot = c === "All classes";
    body.push(cells.map((v, ci) => ({ text: v, options: { fontSize: 9.5, bold: tot, align: ci === 0 ? "left" : "center", color: INK, fill: tot ? "E6EDF4" : (i % 2 ? PANEL : "FFFFFF"), fontFace: "Calibri", valign: "middle" } })));
  });
  slide.addTable(body, { x: 0.9, y: 4.8, w: 11.5, colW: [2.3, 1.1, 0.8, 1.2, 1.55, 1.55, 1.5, 1.5], rowH: 0.27, border: { type: "solid", color: "D9E0E7", pt: 0.5 }, valign: "middle" });
  slide.addText(DEG_NOTE + ` Under LOGISTIC, S1 and S2 are the logistic optima; their travel is shown in minutes all the same, so S2 need not keep today's mean minutes. Summed over the ${DISJOINT.length} disjoint areas; per country on ${pr(PG.degurba[1])}. Data: degurba_gains.csv.`,
    { x: 0.5, y: 6.5, w: 12.33, h: 0.9, fontSize: 8.3, italic: true, color: MUTED, fontFace: "Calibri", valign: "top" });
}

function degurbaCountrySlide() {
  const slide = pptx.addSlide();
  slide.background = { color: "FFFFFF" };
  slide.addText("BY DEGREE OF URBANISATION · PER COUNTRY", { x: 0.45, y: 0.26, w: 11, h: 0.3, fontSize: 12, bold: true, color: MULTI, charSpacing: 2 });
  if (DISJOINT.some((e) => isES(e.region))) pgeuNote(slide);
  slide.addText([
    { text: "Change in mean travel time per resident  ", options: { bold: true, color: INK } },
    { text: "— S1 and S2 against today, in minutes", options: { color: NAVY } },
  ], { x: 0.45, y: 0.52, w: 12.4, h: 0.5, fontSize: 22, fontFace: "Georgia" });
  const scopes = [...new Set(DEG.map((r) => r.scope))].filter((s) => s !== "All areas").sort();
  const ABBR = { "Cities": "C", "Towns and suburbs": "T", "Villages": "V", "Sparse rural": "R" };
  const groups = [["LINEAR", "s1"], ["LINEAR", "s2"], ["LOGISTIC", "s1"], ["LOGISTIC", "s2"]];
  const M = () => [1, 2, 1, 2];   // cell margins in points (26 rows must fit above the footnote); pptxgenjs reads an array as inches when its first value is below 1
  const H = (text, opts = {}) => ({ text, options: { bold: true, color: "FFFFFF", fill: NAVY, fontSize: 8, align: "center", fontFace: "Calibri", valign: "middle", margin: M(), ...opts } });
  const body = [
    [H("country", { align: "left", rowspan: 2 }), ...groups.map(([fn, k]) => H(`${fn} · ${k.toUpperCase()}`, { colspan: 4, fill: fn === "LINEAR" ? NAVY : "5B6B7B" }))],
    groups.flatMap(([fn]) => DEG_CLASSES.map((c) => H(ABBR[c], { fill: fn === "LINEAR" ? NAVY : "5B6B7B" }))),
  ];
  // diverging fill: blue = shorter than today, rose = longer, white within ±0.05 min
  const fillOf = (d) => {
    const a = Math.abs(d);
    if (a < 0.05) return "FFFFFF";
    const step = a < 0.25 ? 0 : a < 1 ? 1 : 2;
    return d < 0 ? ["E3F0F7", "C3DDEB", "9CC6DC"][step] : ["FBE3E1", "F5C3BF", "EE9F99"][step];
  };
  [...scopes, "All areas"].forEach((s) => {
    const tot = s === "All areas";
    const row = [{ text: tot ? "all areas" : s, options: { fontSize: 7.5, bold: tot, align: "left", color: INK, fill: tot ? "E6EDF4" : "FFFFFF", fontFace: "Calibri", valign: "middle", margin: M() } }];
    for (const [fn, k] of groups) for (const c of DEG_CLASSES) {
      const r = degRow(fn, s, c), d = r[k] - r.base;
      row.push({ text: `${d < 0 ? "−" : "+"}${Math.abs(d).toFixed(2)}`, options: { fontSize: 7.5, bold: tot, align: "center", color: INK, fill: fillOf(d), fontFace: "Calibri", valign: "middle", margin: M() } });
    }
    body.push(row);
  });
  const cw = 0.68;
  slide.addTable(body, { x: 0.45, y: 1.15, w: 1.5 + 16 * cw, colW: [1.5, ...Array(16).fill(cw)], rowH: 0.205, border: { type: "solid", color: "D9E0E7", pt: 0.5 }, valign: "middle" });
  const summed = SUMMED.map((e) => e.name);
  slide.addText(`Δ = mean travel time per resident in S1 or S2 minus today's, in minutes. C = cities, T = towns and suburbs, V = villages, R = sparse rural. Blue = shorter than today, rose = longer; white = within ±0.05 min; the shade steps at 0.25 and 1 min. ${listAnd(summed)} pool the cells of their NUTS-1 regions. Method as on ${pr(PG.degurba[0])}. Data: degurba_gains.csv.`,
    { x: 0.45, y: 6.85, w: 12.4, h: 0.5, fontSize: 8, italic: true, color: MUTED, fontFace: "Calibri", valign: "top" });
}

let regions = data;
if (only) regions = data.filter((e) => e.region === only);
if (!only && !args.includes("--no-summary")) {
  titleSlide();
  agendaSlide();
  optProblemSlide();
  scopeSlide();
  choiceSetSlide();
  tangentSlide();
  multistartSlide();
  DESC.forEach(({ view, part }) => descriptivesSlide(part, view));
  capSlide("cap_results_Netherlands.csv");
}
// an entry summed from NUTS-1 regions (build_deck_data.py AGGREGATES) has no slide of its own:
// its regions have theirs; it appears in the per-country table and the cross-lambda table
regions.filter((e) => !e.aggregated_from).forEach((e) => { regionSlide(e); mapsSlide(e); });
if (!only && !args.includes("--no-summary")) {
  aggregateSlide();
  if (DEG) { degurbaSlide(); degurbaCountrySlide(); }
  lambdaTableSlide({ eyebrow: "SCENARIOS · PER COUNTRY", titleRest: "— per country, by travel-cost function", col0: "country", pick: (e) => COUNTRY_SET.has(e.region), label: (e) => e.name });
  NUTS_TABLES.forEach((t) => lambdaTableSlide({ eyebrow: "SCENARIOS · NUTS-1", titleRest: `— ${t.codes.join(" / ")} NUTS-1 regions`, col0: "NUTS-1 region", labelWide: true, pick: (e) => t.parts.includes(e.region), label: (e) => `${e.region} · ${e.name}` }));
  summarySlide(); statusSlide(); logisticSlide(); terminologySlide();
}

// the page numbers and the moves for merge_deck.ps1 (see PG)
if (!only && !args.includes("--no-summary")) {
  const esc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const moves = [
    ["how far is today's network from the frontier", PG.title],
    ["Proposed agenda", PG.agenda],
    ...DESC.map(({ view, part }, i) => [`${esc(DESC_EYEBROW[view])}[\\s\\S]*${esc(part.subtitle)}`, PG.desc[0] + i]),
    ["The optimization problem", PG.opt],
    ["What the model covers", PG.scope],
    ["The choice set", PG.choice],
    ["How one .* picks one point", PG.tangent],
    ["How multistart rounds", PG.multistart],
  ].map(([marker, page]) => ({ marker, page }));
  // page references inside the base deck's slides (lambda_sweep4.pptx), which it fixed by hand
  const patches = [
    // the base deck's Pareto slide: JRC and the OECD avoid the word efficiency in their report (check-in of 14 December 2026)
    { marker: "Two competing objectives", find: "proximity vs efficiency", repl: "travel time vs number of locations" },
    { marker: "Scenarios and what the sweep computes", find: "(p7)", repl: `(${pr(PG.opt)})` },
    { marker: "WHAT THE SWEEP TRACES", find: "(p72)", repl: `(${pr(PG.rankCross)})` },
  ];
  if (PIN.s1pct === PIN.n && PIN.s2pct === PIN.n) patches.push(
    { marker: "Scenarios and what the sweep computes", find: "within max(1, 0.2%)", repl: "within 1% or one location" },
    { marker: "Scenarios and what the sweep computes", find: "within 0.2%;", repl: "within 1%;" });
  writeFileSync(join(__dir, "deck_pages.json"), JSON.stringify({ pages: PG, moves, patches }, null, 1));
}

await pptx.writeFile({ fileName: join(__dir, outName) });
console.log(`wrote ${join(__dir, outName)} : ${regions.filter((e) => !e.aggregated_from).length} region slide(s)${(!only && !args.includes("--no-summary")) ? " + summary" : ""}`);
