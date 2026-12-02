# Onlend document map

The complete source is [Onlend Audit Docs](Onlend_Context_File_final.md). Engagement decisions and their IDs remain in [statements.json](statements.json); [context queries](README.md) retrieve their complete quotations and assessments.

| Material | Source section |
| --- | --- |
| Overview, actors and user flows | [§1](Onlend_Context_File_final.md#1-protocol-overview) |
| Component descriptions, mechanics, caller responsibilities and edge cases | [§2](Onlend_Context_File_final.md#2-detailed-breakdown-by-component) |
| Chains, token behavior and dependencies | [§3](Onlend_Context_File_final.md#3-deployment-environment) |
| Roles and upgrade authority | [§4.1](Onlend_Context_File_final.md#41-privileged-roles) |
| Enforced ranges, constants and recommended relationships | [§4.2](Onlend_Context_File_final.md#42-configurable-parameters--valid-ranges) |
| Keepers, liquidators, oracle maintenance and pausing | [§4.3](Onlend_Context_File_final.md#43-off-chain-components--operational-assumptions) |
| Previous audits | [§5](Onlend_Context_File_final.md#5-previous-audits) |
| Known issues, accepted risks and design decisions | [§6](Onlend_Context_File_final.md#6-known-issues-accepted-risks--design-decisions) |
| Build, test and PoC setup | [§7](Onlend_Context_File_final.md#7-build-test--poc-setup) |

Component links below are navigation to source text, with the corresponding disclosure group beside each component.

| Component | Mechanics and responsibilities | Disclosure group in §6.1 |
| --- | --- | --- |
| General and trust | [Environment](Onlend_Context_File_final.md#3-deployment-environment), [roles](Onlend_Context_File_final.md#4-roles-permissions--trust-model) | [General & Trust](Onlend_Context_File_final.md#general--trust) |
| Operator configuration | [Parameters](Onlend_Context_File_final.md#42-configurable-parameters--valid-ranges) | [Operator Configuration](Onlend_Context_File_final.md#operator-configuration) |
| LendingCore and authorisation | [§2.1](Onlend_Context_File_final.md#21-lendingcore--authorisation) | [LendingCore & Authorisation](Onlend_Context_File_final.md#lendingcore--authorisation) |
| Pools and share accounting | [§2.2](Onlend_Context_File_final.md#22-pools--share-accounting) | [Pools & Share Accounting](Onlend_Context_File_final.md#pools--share-accounting) |
| Debt tokens and interest accrual | [§2.3](Onlend_Context_File_final.md#23-debt-token--interest-accrual) | [Debt Token & Interest Accrual](Onlend_Context_File_final.md#debt-token--interest-accrual) |
| Interest rate models | [§2.4](Onlend_Context_File_final.md#24-interest-rate-models) | [Interest Rate Models](Onlend_Context_File_final.md#interest-rate-models) |
| Fees | [§2.5](Onlend_Context_File_final.md#25-fees) | [Fees](Onlend_Context_File_final.md#fees) |
| Yield adapters | [§2.6](Onlend_Context_File_final.md#26-yield-adapters) | [Yield Adapters](Onlend_Context_File_final.md#yield-adapters) |
| Loan evaluators and pricing | [§2.7](Onlend_Context_File_final.md#27-loan-evaluators) | [Loan Evaluators & Pricing](Onlend_Context_File_final.md#loan-evaluators--pricing) |
| Liquidation engines | [§2.8](Onlend_Context_File_final.md#28-liquidation-engines) | [Liquidation Engines](Onlend_Context_File_final.md#liquidation-engines) |
| Hooks | [§2.9](Onlend_Context_File_final.md#29-hooks) | [Hooks](Onlend_Context_File_final.md#hooks) |
