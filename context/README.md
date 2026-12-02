# Context map

| File | Contents and format |
| --- | --- |
| [scope.json](scope.json) | Supplied scope object: `codebases[]` records the repository directory, revision and `in_scope_files`. |
| [entries.json](entries.json) | Document inventory array: `id`, workspace-relative `path`, `dimensions`, description, declaration, content level, visibility and source locations. |
| [statements.json](statements.json) | Supplied object with `version` and `files[]`; each file has a `path` and `statements[]` with IDs, inclusive source `lines`, full `quote`, and per-dimension assessments. |
| [severity-set.json](severity-set.json) | Complete ordered array of severity definitions: `identifier`, `display_name`, `body_markdown`. |
| [judging-guidelines.md](judging-guidelines.md) | Selected Sherlock authority, judging, duplication and participant guidance. |
| [scope-rules/Onlend__onlend-contracts.md](scope-rules/Onlend__onlend-contracts.md) | Supplied repository scope rule. |
| [deduplication-guidelines.md](deduplication-guidelines.md) | Source-referenced instructions for comparing findings. |
| [finding-report-standard.md](finding-report-standard.md) | Supplied guidance for writing each finding field. |
| [severities.md](severities.md) | Supplied readable severity definitions and weights. |
| [onlend-map.md](onlend-map.md) | Navigation into the complete Onlend document, including all disclosure groups. |
| [dependency-reports.md](dependency-reports.md) | Catalogue of bundled dependency reports, originals and Markdown conversions under `derived/`. |

Inventory dimensions use `tf`, `scope`, `known` and `severity`; an empty array denotes background. The statements file uses `true_finding` for `tf`. An entry's content `level` and `written_for_engagement` declaration are distinct from a statement's per-dimension assessment `level`. Inventory descriptions identify documents; verdict decisions are read in the statements file and selected guidelines.

From the workspace root, the standard-library [query helper](query.py) returns complete JSON records. Filters combine, and `--search` matches a case-insensitive substring:

```sh
# Documents relevant to one dimension (tf, scope, known or severity).
python context/query.py entries --dimension known

# Statements for one dimension (true_finding, scope or known).
python context/query.py statements --dimension known

# One statement, or statements about a behavior.
python context/query.py statements --id S128
python context/query.py statements --dimension known --search write-off
```

Each PDF conversion has numbered page headings and links to its original PDF. Fixed-width blocks preserve tables, formulas and code; pictographic verification statuses and severity labels are transcribed in square brackets. Byte-identical copies share one report inventory entry with all original paths as sources.
