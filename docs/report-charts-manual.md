# BI Platform — User manual, part 1: report charts

This manual covers the seven report visualization types the MVP ships —
**table, KPI, bar, line, pie, donut and area** (part 1, sections 1–4) — and
the application features around them: **dashboards & widgets, global
filters, report runs & CSV export, data ingestion, semantic modeling and
administration** (part 2, sections 5–11).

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

---

# Part 2 — Application features

The sections below cover everything around the charts: composing reports
into dashboards, filtering them, running and exporting reports, getting
data into the platform, modeling it, and administering the organization.
All steps assume the setup of section 1 (local stack running, seed applied,
signed in as `owner@bi.local`).

## 5. Dashboards and widgets

A dashboard is a grid of **widgets**, each showing a saved report. Widgets
reuse reports — they do not define their own queries — so a widget always
reflects the report it points at.

**Steps with the sample data** — dashboard *"Sales overview"*:

1. Dashboards → New dashboard.
2. Name: `Sales overview` → Create. The read mode opens with the empty
   state "No widgets yet."
3. Click **Edit**. In the builder, use **Add report as widget**: pick
   `Revenue by region (bar)` and click **Add widget** — a widget row
   appears (each new widget lands at the next free position, 6 columns
   wide × 4 tall on the 12-column grid).
4. Repeat for `Total revenue (kpi)`, `Revenue share by category (pie)` and
   `Revenue by order date (line)`.
5. Click **Update Dashboard**. The read mode renders all four widgets:
   the bar (4 regions), the KPI `480,037.74`, the pie (3 categories) and
   the line (336 daily points).

![Dashboard read mode with four rendered widgets](report-charts/dashboard-widgets.png)

**Duplicating a dashboard.** On the read mode, click **Duplicate**: a copy
named `Sales overview (copy)` is created with the same widgets, layout and
global filters (filter-to-widget mappings are remapped to the copies'
widgets), and you are redirected to it.

![Duplicated dashboard with widgets and filter carried over](report-charts/dashboard-duplicate.png)

## 6. Global dashboard filters

A dashboard can declare **global filters**: each filter has a label, an
operator and a data type, plus an **explicit mapping per widget** to a
compatible dimension of that widget's dataset. Mappings are never guessed
— two widgets whose datasets happen to have same-named fields are not
auto-mapped; each widget row must be mapped (or left "Not mapped"), and
the save-time validation rejects a mapping to a non-dimension or a
type-incompatible field.

**Steps with the sample data** — filter *"Region"* on *Sales overview*:

1. Open the dashboard → **Edit**.
2. In the **Global filters** section click **Add filter**.
3. Filter label: `Region`; Operator: `equals`; Data type: `string`.
4. For every widget row, choose the mapping `Region (string)`.
5. Click **Update Dashboard**. The read mode now shows a Filters card with
   a Region input.
6. Leave the input empty → the widgets show all data. Type `South` and
   click **Apply filters** → the bar shows only South, the KPI drops to
   `120,230.07`, and the pie and line re-render on South-only data. Clear
   the input and apply again to return to the unfiltered state.

The available operators are `equals`, `not_equals`, `contains`,
`greater_than`, `greater_than_or_equal`, `less_than`, `less_than_or_equal`,
`is_null` and `is_not_null`.

![Dashboard filtered to Region = South](report-charts/dashboard-filtered.png)

## 7. Running a report and exporting CSV

Section 1.4 describes the **Run report** flow and its current Turbo
limitation; this section covers the run result and the **Export CSV**
button next to it.

**Steps with the sample data** — report *"Sales by region and category
(table)"*:

1. Reports → open the report → **Run report**. The Results card shows
   `12 rows (22 ms)` with the Category/Region/Revenue table.
2. Click **Export CSV**. The browser downloads a `.csv` file whose header
   and rows match the results table (a sample download is kept at
   `docs/report-charts/export-sample.csv`).

![Report run result with Export CSV button](report-charts/export.png)

**Export behavior worth knowing:**

- The export re-validates and re-executes the stored definition through
  the same engine path as the run, under your current role and
  organization.
- Values that could be read as spreadsheet formulas (leading `=`, `+`,
  `-`, `@`, tab or carriage return) are prefixed with an apostrophe in the
  CSV, so opening it in Excel/LibreOffice cannot execute anything.
- Large results are not generated inside the web request: a result beyond
  the inline cap (5,000 rows by default) enqueues a background export —
  the first click shows a notice, and the next click of the same user for
  the same report streams the ready file.

## 8. Data ingestion: sources, CSV upload and syncs

Data enters the platform through **data sources**. The Data sources index
lists every source of your organization with its adapter, status and the
last tested/last synced timestamps.

![Data sources index](report-charts/data-sources.png)

### 8.1 Registering a source and reading its show page

1. Data sources → New data source.
2. Name: `Sample Sales CSV`; Adapter: `csv` → Create. (Database sources
   additionally ask for host/port/database/user/password; REST sources
   for a base URL and API key. Credentials are stored encrypted and are
   never shown again — the show page's Configuration card only displays
   non-secret settings.)
3. The show page has three areas:
   - **Connection** card: status and last synced/discovery stamps, with
     **Test connection** and **Discover schema** buttons.
   - **Operations** card: **Sync now (selected tables)**, the **Sync
     history** link, and — for `csv`/`xlsx` sources — the upload form
     showing the current file.
   - **Discovered tables**: the tables found by the last discovery, with
     column counts and a Selected flag.

![Data source show page](report-charts/data-source-show.png)

### 8.2 Uploading a CSV file

1. Open a `csv` source's show page (or create a new one first).
2. Choose a file in the upload form — with the sample data, use
   `db/seeds_data/sales_targets.csv` — and click **Upload and ingest**.
3. A notice confirms the upload and ingestion start. The file is stored
   server-side, its table is discovered (typed columns are inferred), the
   table is selected for ingestion and a sync runs — all through the
   normal pipeline, so within seconds the page shows `Current file:
   sales_targets.csv`, the discovered `sales_targets` table (3 columns,
   Selected) and fresh last synced/discovery stamps.

![CSV source after uploading sales_targets.csv](report-charts/upload.png)

### 8.3 Syncs and sync jobs

- **Sync now (selected tables)** triggers a sync of the source's selected
  tables. Database sources re-sync directly from the stored connection;
  **CSV and XLSX sources need a fresh upload first** — the uploaded file
  is consumed by the pipeline and deleted once its batch reaches a
  terminal state, so re-syncing without a new upload fails safely with
  "the uploaded CSV file is not available (upload the file again)".
- **Sync history** lists the source's sync jobs with status, trigger,
  duration and read/written/rejected row counters, plus the per-table
  batch rows. A succeeded job shows green with its counters (for the
  sample targets file: 48 read / 48 written / 0 rejected).

![Sync history with succeeded jobs and counters](report-charts/sync-jobs.png)

## 9. Semantic modeling: datasets, dimensions, metrics, relationships

Data tables are raw; **datasets** are the modeled, report-ready view. A
dataset is created over one data table, materialized into its own
analytics table, and versioned — every change to its model produces a new
version.

### 9.1 Creating a dataset and reading its show page

1. Datasets → New dataset.
2. Name: `Sales (sample)`; pick the data table behind it → Create. The
   dataset materializes (status becomes `active`).
3. The show page has:
   - **Summary** and **Definition** cards (the dataset's current model).
   - Section tabs, including **Preview rows** (shows 20 sample rows from
     the materialized table) and **Validate**.
   - A **Versions** table listing the dataset's versions.

![Dataset show page with preview and validation](report-charts/dataset-show.png)

4. Click **Validate** → the model is checked against the current schema:
   "The dataset model is valid: every dimension, metric and relationship
   resolves against the current schema." A model that references a field
   the schema no longer has fails here instead of failing reports later.

### 9.2 Dimensions and metrics

Dimensions and metrics are managed per dataset:

- **Dimensions** — the categorical/temporal fields reports group and
  filter by. Add with Name / Field / Data type; each row has a Remove
  action. The seeded model defines Region, Category, Product (text) and
  Order date (date).

  ![Dimensions management](report-charts/dimensions.png)

- **Metrics** — the computed values reports plot. Add with Name / Field /
  Aggregation; the aggregation is one of the controlled set `SUM`,
  `COUNT`, `COUNT_DISTINCT`, `AVG`, `MIN`, `MAX` (arbitrary expressions
  are not accepted). The seeded model defines Orders `COUNT(order_id)`,
  Revenue `SUM(amount)` and Units `SUM(units)`.

  ![Metrics management](report-charts/metrics.png)

### 9.3 Relationships

Datasets can declare **relationships** to other datasets (used by the
query engine's join planning): pick the related dataset, a cardinality
(`many_to_one`, `one_to_many`, `one_to_one`) and the source/target key
fields. The Relationships card lists each relationship with its
cardinality and keys, plus a Remove action. Validation (9.1 step 4) also
checks that relationship keys resolve in both schemas.

![Dataset relationships](report-charts/relationships.png)

## 10. Administration: tenant context and memberships

### 10.1 Tenant context

Your session always belongs to exactly one organization, resolved
server-side from your memberships — never from anything the browser
sends. The header shows it at all times: `Signed in as owner@bi.local ·
Dev Organization`.

The diagnostic endpoint `GET /tenant_context` returns the resolved
context as JSON (e.g. `{"organization_id":8}`); its POST action performs
an organization switch, validated server-side against your memberships.
A user with memberships in several organizations can switch only between
them; a forged organization id in a request has no effect.

![Tenant context: header and endpoint response](report-charts/tenant-context.png)

### 10.2 Memberships

The Members index lists your organization's members with their role and
status, and lets Owners/Admins manage them:

1. Members → **Add member**: email + role (`owner`, `admin`, `analyst`,
   `viewer`) → Add member. The new member appears in the list as Active.
2. Change a member's role with the per-row role select + **Change role**;
   remove a member with **Remove**.
3. Role rules enforced server-side (the UI hides what it must, but the
   policy decides): only Owners and Admins can add members or change
   roles — an Analyst or Viewer attempting any of it is denied (403);
   granting the owner role (ownership transfer) and removing an Owner
   membership are Owner-only actions.

![Members index with role management](report-charts/memberships.png)

## 11. Where things live

The main surfaces and their routes (the JSON endpoints follow the same
resource paths):

| Surface | Route |
|---|---|
| Sign in / register | `/session/new`, `/registration/new` |
| Data sources | `/data_sources` (index, new, show, edit); `POST /data_sources/:id/test_connection`; `POST /data_sources/:id/discover_schema` |
| CSV/XLSX upload | `POST /data_sources/:data_source_id/upload` |
| Syncs | `POST /data_sources/:data_source_id/sync`; sync history at `/data_sources/:data_source_id/sync_jobs` |
| Tables & sync configuration | `/data_sources/:data_source_id/data_tables` (selection, per-table sync configuration) |
| Datasets | `/datasets` (index, new, show, edit); `POST /datasets/:id/preview`; `POST /datasets/:id/validate` |
| Dimensions / metrics / relationships | `/datasets/:dataset_id/dimensions`, `/datasets/:dataset_id/metrics`, `/datasets/:dataset_id/dataset_relationships` |
| Reports | `/reports` (index, new, show, edit); `POST /reports/:id/run`; `POST /reports/:id/export` |
| Dashboards | `/dashboards` (index, new, show, edit); `POST /dashboards/:id/duplicate` |
| Members | `/memberships` |
| Tenant context | `GET`/`POST /tenant_context` |
| Health | `/up` |

Every list is scoped to your current organization; records of another
organization are 404, and every write is authorized by role before it
reaches the model.
