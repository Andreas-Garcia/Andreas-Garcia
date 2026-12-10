# Andreas Garcia

**Backend Engineer - Data & Orchestration**

garcia.andreas.1991@gmail.com · [ICON] LinkedIn · [ICON] GitHub · [ICON] Portfolio

---

## Introduction

Engineer with an INSA Lyon computer science degree, I build data systems that keep running. My flagship is GrowTheMusicTree (https://grow.themusictree.org), a live map organizing 30.9M songs into 6,000+ genres, backed by PostgreSQL, fed by TheMusicTreePipelines (https://themusictree.org/projects/the-music-tree-pipelines), nightly Python/Polars pipelines that pull flaky APIs, check data and sync only changes. As founder of TheMusicTree (https://themusictree.org), I run all infrastructure alone: Docker, Ansible, CI/CD, Grafana monitoring, Zero Trust access and restore-tested backups.

Earlier, at Cleversys, I specified and delivered ETL interfaces for an ERP migration, wrote deployment procedures, trained developers, and explained trade-offs to a client with €4B in revenue. At INRAE, I helped researchers share their data on an agrivoltaics project, building REST services in Java.

---

## Skills

**Techniques:** Python, Polars, SQL, PostgreSQL, Redis, Django REST Framework, NestJS, Docker, Ansible, CI/CD

**Workflow:** Data Pipelines, Orchestration, Data Quality Checks, Incremental Syncs, Alerting, Access Control

---

## Experience

### [ICON] TheMusicTree - Founder & Lead Developer

Dec. 2021 – Present

Building the Django REST Framework and PostgreSQL backend of GrowTheMusicTree (https://grow.themusictree.org), organizing 30.9M songs and 1.46M artists into 6,000+ genres, loaded via staged bulk imports on Redis workers.
Building TheMusicTreePipelines (https://themusictree.org/projects/the-music-tree-pipelines), nightly Python/Polars ETL over MusicBrainz, Wikidata SPARQL and the YouTube API, with retry budgets, exponential backoff and quota handling for flaky public sources.
Catching bad data before it ships: range, ID and length checks, JSON Schema validation on every export, and a nightly CI job testing public APIs for upstream changes before the production run.
Built fault-tolerant delta syncs that send only changed and deleted rows, compared column by column against the last synced snapshot, so a failed sync is simply re-sent on the next nightly run.
Orchestrating nightly runs as queued jobs: systemd timers enqueue them through the GrowTheMusicTree API, an outbound-only poller claims them, a lock serializes runs, and results go to Discord.
Operating the infrastructure alone as code: tag-released Ansible applied to staging before prod, Grafana and Uptime Kuma alerts, scoped tokens, Zero Trust access and monthly restore drills.

**Links:**
TheMusicTree: https://themusictree.org
TheMusicTreePipelines: https://themusictree.org/projects/the-music-tree-pipelines
GrowTheMusicTree: https://grow.themusictree.org

---

### [ICON] INRAE - Research Engineer

Oct. 2018 – Jan. 2020 | Montpellier, France

Implemented event-handling REST services in Java with the DTO pattern, wired into the PHP 7 (Yii2) and JavaScript web layer, within a SCRUM team practising peer code reviews on GitHub.
Contributed to OpenSILEX (https://opensilex.org/), an open-source research information system, handling complex graph data in RDF4J and improving the ontologies that structure scientists' data.

**Links:**
OpenSILEX: https://opensilex.org/

---

### [ICON] Cleversys (acquired by Deloitte) - BI/ERP Consultant

Apr. 2015 – Oct. 2017 | Paris, France

Specified and implemented 62 critical accounting interfaces as complex SQL scripts for an ERP migration, and managed data transfers into data warehouses with SSIS and SQL Server.
Served as technical point of contact for a client above €4B in revenue, leading specification workshops, training developers on the ETL tools, and writing deployment procedures and release tracking.

---

## More Information

**Technical stack:**
Data: Python, Polars, DuckDB, Parquet, SPARQL, JSON Schema, ETL
Database: PostgreSQL, SQL Server, SQL
Backend: Django REST Framework, Redis, Flask, Node.js, NestJS, TypeScript, Java
DevOps: Docker, GitHub Actions, Ansible, Coolify, Cloudflare R2, Prometheus, Grafana, Uptime Kuma

**Education:**
Engineering degree in Computer Science, INSA Lyon (2014)
Entrepreneurship Program, La Ruche (2025)

**Languages:** French (Native), English (Advanced), Spanish (Advanced), German (Basic)

**Open to:** Remote backend and data engineering roles
