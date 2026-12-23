# Graph Report - WizeUp  (2026-12-23)

## Corpus Check
- 5 files · ~51,507 words
- Verdict: corpus is large enough that graph structure adds value.
- Unclassified: 1 file(s) not represented in the graph (top: (none) 1)

## Summary
- 117 nodes · 106 edges · 15 communities (6 shown, 9 thin omitted)
- Extraction: 100% EXTRACTED · 0% INFERRED · 0% AMBIGUOUS
- Token cost: 0 input · 0 output

## Graph Freshness
- Built from commit: `52e09913`
- Run `git rev-parse HEAD` and compare to check if the graph is stale.
- Run `graphify update .` after code changes (no API cost).

## Community Hubs (Navigation)
- Authoritative Architectural Decisions & Resolved Requirements
- setup.sh
- WizeUp Workspace
- Docs Scenario And
- Component A: Backend (`wizeup_backend`)
- WizeUp Partner Dashboard — Dual Payment System Implementation Plan
- Designs 01 Core
- Designs 02 Profile
- Designs 03 League
- Designs 04 Invite
- Designs 05 Pro
- Designs 06 Study
- Designs 07 Weekly
- Designs 08 Streak
- Designs 09 Moment

## God Nodes (most connected - your core abstractions)
1. `Unified Pro Entitlement Architecture Audit` - 64 edges
2. `WizeUp Partner Dashboard — Dual Payment System Implementation Plan` - 10 edges
3. `Component A: Backend (`wizeup_backend`)` - 8 edges
4. `Authoritative Architectural Decisions & Resolved Requirements` - 5 edges
5. `4. Proposed Implementation Tasks` - 4 edges
6. `6. Verification & Testing Strategy` - 4 edges
7. `setup.sh script` - 3 edges
8. `WizeUp Workspace` - 3 edges
9. `Component C: Admin Dashboard (`wizeup_admin`)` - 3 edges
10. `show_status()` - 2 edges

## Surprising Connections (you probably didn't know these)
- None detected - all connections are within the same source files.

## Import Cycles
- None detected.

## Communities (15 total, 9 thin omitted)

### Community 0 - "Authoritative Architectural Decisions & Resolved Requirements"
Cohesion: 0.40
Nodes (5): 1. Versioned Payment Submission History & Resubmission Behavior, 2. Private Evidence Storage & Access Control, 3. Central Payment Configuration & Bank Snapshots, 4. Admin & Partner Notifications Subsystem, Authoritative Architectural Decisions & Resolved Requirements

### Community 1 - "setup.sh"
Cohesion: 0.60
Nodes (3): clone_missing(), setup.sh script, show_status()

### Community 2 - "WizeUp Workspace"
Cohesion: 0.50
Nodes (3): Bootstrap a Fresh Machine, Repositories, WizeUp Workspace

### Community 5 - "Docs Scenario And"
Cohesion: 0.03
Nodes (65): Unified Pro Entitlement Architecture Audit, 10.1 FCM Infrastructure, 10.2 Mobile Push Handling Capabilities, 10. Notifications and Real-Time Synchronization Analysis, 11.1 Current In-App Store Purchase Flow, 11.2 Current Admin Grant Failure Flow, 11.3 Target Unified Administrative Grant Flow (Architectural Model), 11. End-to-End Entitlement Lifecycle Diagrams (+57 more)

### Community 87 - "Component A: Backend (`wizeup_backend`)"
Cohesion: 0.14
Nodes (14): 4. Proposed Implementation Tasks, Component A: Backend (`wizeup_backend`), Component B: Partner Portal (`wizeup_web`), Component C: Admin Dashboard (`wizeup_admin`), [MODIFY] `src/app/(dashboard)/partners/actions.ts`, [MODIFY] `src/app/(dashboard)/partners/page.tsx` & `partners-client.tsx`, [MODIFY] `src/modules/admin/admin-partners.service.ts` & `admin-partners.routes.ts`, [MODIFY] `src/modules/partner-orders/partner-orders.service.ts` (+6 more)

### Community 88 - "WizeUp Partner Dashboard — Dual Payment System Implementation Plan"
Cohesion: 0.13
Nodes (14): 1. Codebase Audit & Reconciled Architecture, 2. Unified Order & Versioned Payment Lifecycle, 3. Database Schema Changes, 5. Security & Safeguards Checklist, 6. Verification & Testing Strategy, Automated Tests (`wizeup_backend`), Existing Components Reused Without Duplication, Frontend Builds & Linting (+6 more)

## Knowledge Gaps
- **73 isolated node(s):** `01 Core Screens`, `02 Profile Views`, `03 League`, `04 Invite Friends`, `05 Pro Badge` (+68 more)
  These have ≤1 connection - possible missing edges or undocumented components. (Counts symbols only; 101 node(s) total have ≤1 connection when file, concept and rationale nodes are included.)
- **9 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `WizeUp Partner Dashboard — Dual Payment System Implementation Plan` connect `WizeUp Partner Dashboard — Dual Payment System Implementation Plan` to `Authoritative Architectural Decisions & Resolved Requirements`, `Component A: Backend (`wizeup_backend`)`?**
  _High betweenness centrality (0.063) - this node is a cross-community bridge._
- **What connects `01 Core Screens`, `02 Profile Views`, `03 League` to the rest of the system?**
  _73 weakly-connected nodes found - possible documentation gaps or missing edges._
- **Should `Docs Scenario And` be split into smaller, more focused modules?**
  _Cohesion score 0.03076923076923077 - nodes in this community are weakly interconnected._
- **Why does `4. Proposed Implementation Tasks` connect `Component A: Backend (`wizeup_backend`)` to `WizeUp Partner Dashboard — Dual Payment System Implementation Plan`?**
  _High betweenness centrality (0.046) - this node is a cross-community bridge._
- **Should `Component A: Backend (`wizeup_backend`)` be split into smaller, more focused modules?**
  _Cohesion score 0.14285714285714285 - nodes in this community are weakly interconnected._
- **Should `WizeUp Partner Dashboard — Dual Payment System Implementation Plan` be split into smaller, more focused modules?**
  _Cohesion score 0.13333333333333333 - nodes in this community are weakly interconnected._