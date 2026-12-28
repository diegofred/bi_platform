# BI Platform — User manual, part 1: report charts

This part of the manual covers the seven report visualization types the MVP
ships: **table, KPI, bar, line, pie, donut and area**. Part 2 (app features:
dashboards, ingestion, modeling, administration) is added by a later
documentation item.

Every screenshot in this part lives in `docs/report-charts/` and was captured
from the real application running against the seeded sample data, so every
step below can be reproduced locally.

## 1. Introduction

### 1.1 What the app is

The BI Platform is a multi-tenant, self-service business-intelligence
application built on Rails. An organization connects data sources (PostgreSQL,
MySQL, REST APIs, CSV or XLSX files), ingests them into a consolidated
analytics store, models the data as **datasets** with **dimensions** and
**metrics**, and then builds **reports** and **dashboards** on top — without
writing SQL anywhere. Business users pick fields from a visual builder; the
application assembles, validates and executes the query server-side under
role-based permissions with strict tenant isolation.

### 1.2 The sample data

The development seed (`bin/rails db:seed`) loads a deterministic sample so all
screens have meaningful content:

- A CSV data source **"Sample Sales CSV"** is created in the **Dev
  Organization** and the bundled file `db/seeds_data/sales_transactions.csv`
  is ingested through the normal upload pipeline. It contains 432 sales
  transactions across 2025, 4 regions (East, North, South, West) and
  3 categories (Electronics, Furniture, Office Supplies).
- The dataset **"Sales (sample)"** is created over that table and
  materialized, with these modeled fields:

  | Kind | Name | Definition |
  |---|---|---|
  | Dimension | Region | `region` (text) |
  | Dimension | Category | `category` (text) |
  | Dimension | Product | `product` (text) |
  | Dimension | Order date | `order_date` (date) |
  | Metric | Revenue | `SUM(amount)`, format `number` |
  | Metric | Units | `SUM(units)`, format `number` |
  | Metric | Orders | `COUNT(order_id)` |

  The seed is idempotent: running it again changes nothing.

### 1.3 Signing in

The seed also creates a development-only owner account:

1. Start the stack (PostgreSQL and Redis as local services, then the web
   server and the Sidekiq worker — see the README's numbered setup steps).
2. Run `bin/rails db:seed` once.
3. Open `http://localhost:3000/session/new`.
4. Sign in as **`owner@bi.local`** / **`dev-password-1`**.

The header then reads `Signed in as owner@bi.local · Dev Organization`.

### 1.4 Running a report (and a current limitation)

Every report page has a **Run report** button that executes the stored
definition and shows the outcome in the **Results** card of the response
page, plus an **Export CSV** button next to it.

> **Known limitation (tracked as an R-01 follow-up):** with Turbo Drive
> enabled, a browser may log "Form responses must redirect to another
> location" and not refresh the page when you click **Run report** or
> **Export CSV**. The run still executes server-side and is recorded; the
> screenshots in this manual were captured from the run's response page. If
> your browser does not show the results, the run itself is not lost.

## 2. The report builder

You reach the builder from **Reports → New report** (or **Edit** on an
existing report). The form has these parts:

1. **Name** and **Description** — the report's identity.
2. **Dataset** — which dataset the report queries (only your organization's
   datasets are offered).
3. **Visualization** — one of the seven types covered below.
4. **Visualization options** — only the options the selected type accepts
   are shown (see each section).
5. **Fields** — checkboxes for the dataset's dimensions and metrics; the
   checked fields become the report's query.
6. **Filters** — optional conditions on dimensions/metrics using the
   allowed operators.
7. **Sort** — optional ordering (field + direction).
8. **Row limit** — caps the returned rows.
9. **Preview** — runs the current definition and shows a row-count/summary
   table before you save.
10. **Save** — the report is validated against the dataset's model on every
    save (unknown fields, bad operator/option combinations and cross-org
    datasets are rejected).

## 3. Chart types

### How results become charts

The chart layer (`Visualization::ChartDataBuilder`) translates the query
result deterministically:

- The **category axis** (or the pie/donut slice names) comes from the
  **first non-numeric column** of the result (the first column when every
  column is numeric).
- **Bar, line and area** draw **one series per numeric column**, named after
  that column.
- **Pie and donut** draw **one slice per row**, valued from the **first
  numeric column**.
- A result with **no rows**, or **no numeric column** to plot, keeps the
  server-rendered fallback (empty state / plain table) instead of a broken
  chart.
- The **KPI** value is the first row's first numeric cell, formatted
  server-side.

### 3.1 Table

**What it is / when to use it.** The plain tabular rendering of the query
result: one column per selected field, one row per group. Use it when you
need exact values, many fields at once, or a detail listing — it is also the
safest choice when a numeric chart would not add meaning.

**Builder options.** `title` only.

**Steps with the sample data** — report *"Sales by region and category
(table)"*:

1. Reports → New report.
2. Name: `Sales by region and category (table)`.
3. Dataset: `Sales (sample)`.
4. Visualization: `table`.
5. Fields: check dimensions **Category** and **Region**, metric **Revenue**.
6. Save, then **Run report** → the Results card shows a 12-row table
   (Category, Region, Revenue) — 3 categories × 4 regions.

![Table report: sales by region and category](report-charts/table.png)

### 3.2 KPI

**What it is / when to use it.** A single headline number — total revenue,
order count, etc. Use it when the answer is one aggregated value, typically
with no dimensions selected so the metric aggregates over everything.

**Builder options.** The model accepts `title`, `format` and `decimals`
(`format` ∈ plain, number, percent, date, datetime; `decimals` 0–6). The
current builder form exposes the **Title** field; when no report format is
configured, the KPI falls back to the **selected metric's own stored
format** — the seeded Revenue metric uses `number`, so its value renders
thousands-delimited.

**Steps with the sample data** — report *"Total revenue (kpi)"*:

1. Reports → New report.
2. Name: `Total revenue (kpi)`.
3. Dataset: `Sales (sample)`.
4. Visualization: `kpi`.
5. Visualization options → Title: `Total revenue`.
6. Fields: check metric **Revenue** only (no dimensions).
7. Save, then **Run report** → the Results card shows the KPI
   **`480,037.74`** (total 2025 revenue, thousands-delimited).

![KPI report: total revenue](report-charts/kpi.png)

### 3.3 Bar

**What it is / when to use it.** Vertical bars, one per category value —
comparing a metric across a small set of categories (regions, categories,
products).

**Builder options.** `title`, `legend` (show/hide), `x_axis_title`,
`y_axis_title`.

**Steps with the sample data** — report *"Revenue by region (bar)"*:

1. Reports → New report.
2. Name: `Revenue by region (bar)`.
3. Dataset: `Sales (sample)`.
4. Visualization: `bar`.
5. Visualization options → Title: `Revenue by region`.
6. Fields: check dimension **Region**, metric **Revenue**.
7. Save, then **Run report** → the Results card renders a bar chart with one
   bar per region (South, West, North, East) and a legend.

![Bar report: revenue by region](report-charts/bar.png)

### 3.4 Line

**What it is / when to use it.** A line over an ordered category axis — the
natural choice for trends over time.

**Builder options.** Same as bar: `title`, `legend`, `x_axis_title`,
`y_axis_title`.

**Steps with the sample data** — report *"Revenue by order date (line)"*:

1. Reports → New report.
2. Name: `Revenue by order date (line)`.
3. Dataset: `Sales (sample)`.
4. Visualization: `line`.
5. Visualization options → Title: `Revenue by order date`.
6. Fields: check dimension **Order date**, metric **Revenue**.
7. Sort: **Add sort** → field `Order date`, direction `asc` — without an
   ascending sort the category axis is not chronological.
8. Save, then **Run report** → a chronological line across 2025 (336 daily
   points).

> **Note:** the MVP query engine has no date bucketing, so a date dimension
> groups by its raw value (one point per day). "Revenue by month" is not
> expressible through the builder yet; use the daily trend or a bar over a
> coarser dimension instead.

![Line report: revenue by order date](report-charts/line.png)

### 3.5 Pie

**What it is / when to use it.** Part-to-whole for a small number of
categories: one slice per row of the result, sized by the first numeric
column. Keep the slice count low (a dimension with 3–6 values works best).

**Builder options.** `title`, `legend`.

**Steps with the sample data** — report *"Revenue share by category (pie)"*:

1. Reports → New report.
2. Name: `Revenue share by category (pie)`.
3. Dataset: `Sales (sample)`.
4. Visualization: `pie`.
5. Visualization options → Title: `Revenue by category`.
6. Fields: check dimension **Category**, metric **Revenue**.
7. Save, then **Run report** → a 3-slice pie (Furniture, Electronics, Office
   Supplies) with legend and slice labels.

![Pie report: revenue share by category](report-charts/pie.png)

### 3.6 Donut

**What it is / when to use it.** The same part-to-whole read as the pie, with
an inner radius that leaves room in the middle — useful when you want the
proportions without the pie's solid center.

**Builder options.** Same as pie: `title`, `legend`.

**Steps with the sample data** — report *"Units by region (donut)"*:

1. Reports → New report.
2. Name: `Units by region (donut)`.
3. Dataset: `Sales (sample)`.
4. Visualization: `donut`.
5. Visualization options → Title: `Units by region`.
6. Fields: check dimension **Region**, metric **Units**.
7. Save, then **Run report** → a donut ring with one segment per region
   (South, West, North, East).

![Donut report: units by region](report-charts/donut.png)

### 3.7 Area

**What it is / when to use it.** A line trend with the area under it filled —
emphasizes the volume of the metric over the ordered axis, again typically
time.

**Builder options.** Same as bar/line: `title`, `legend`, `x_axis_title`,
`y_axis_title`.

**Steps with the sample data** — report *"Revenue by order date (area)"*:

1. Reports → New report.
2. Name: `Revenue by order date (area)`.
3. Dataset: `Sales (sample)`.
4. Visualization: `area`.
5. Visualization options → Title: `Revenue by order date`.
6. Fields: check dimension **Order date**, metric **Revenue**.
7. Sort: **Add sort** → field `Order date`, direction `asc`.
8. Save, then **Run report** → a chronological area chart across 2025
   (336 daily points).

![Area report: revenue by order date](report-charts/area.png)

## 4. Value formatting reference

The KPI formats values server-side; the recognized formats are:

| Format | Rendering |
|---|---|
| `plain` | the raw value as text (default) |
| `number` | thousands-delimited, e.g. `480,037.74`; an explicit `decimals` (0–6) is kept digit-for-digit |
| `percent` | value × 100 with a `%` suffix, e.g. `0.25` → `25%` |
| `date` | the date part of an ISO 8601 value, e.g. `2025-03-01` |
| `datetime` | the full ISO 8601 value |

When the report's own format is not set (or is `plain`), the KPI honors the
selected metric's stored format when it is one of the values above; unknown
formats degrade to plain rendering instead of failing the report.
