# Deduplication guidelines

The selected [Sherlock judging guidelines §4](judging-guidelines.md#4-duplication-guidelines) govern duplication. Engagement context cannot override those rules.

For a **target issue** and a **potential duplicate**, the potential duplicate must identify all three:

1. The root cause.
2. At least a Low impact.
3. A valid attack path or vulnerability path.

Only when the potential duplicate meets all three requirements is it grouped with the target issue. All duplicates receive the highest severity identified among the duplicates. If a report fails any requirement, do not group it with that target; assess whether it duplicates another issue separately, and assess its True Finding, scope, known and severity verdicts under their respective rules. Source: [§4, opening requirements and consequences](judging-guidelines.md#4-duplication-guidelines).

The same logic mistake or conceptual mistake can occur in multiple places, including different components. The guidelines give different untrusted external admins stealing funds as an example of a conceptual mistake. Different underlying code implementations, impacts or fixes may warrant separate treatment. When there are many duplicates, reports identifying the core issue and showing a valid impact should be grouped. Source: [§4, “Root cause groupings” and “Identifies the core issue”](judging-guidelines.md#4-duplication-guidelines).

Use the complete [severity set](severity-set.json) for the Low threshold and every other severity condition, together with [severity measurement rules §3.4–3.5](judging-guidelines.md#34-severity). The terms “root cause”, “attack path” and “vulnerability path” are defined in the [glossary](judging-guidelines.md#6-glossary).

The Onlend disclosures are available through [the document map](onlend-map.md) and [statements file](statements.json). Comparing a finding with a prior disclosure uses the selected [known-issue rule §3.3](judging-guidelines.md#33-known); comparing submitted findings uses §4 above.
