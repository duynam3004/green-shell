# GREEN SHELL — Tái Sinh Vỏ Trứng Việt

Online storefront and order-management system for a multipurpose cleaning cream made
from processed eggshell waste.

> **Phase:** Architecture and database design complete — storefront/admin UI not built yet.
> See [PROJECT_STATUS.md](docs/PROJECT_STATUS.md).

## Product

One parent product with three flavour variants:

- **Chanh** (lime)
- **Sả** (lemongrass)
- **Quế** (cinnamon)

Variants are modelled as variants of one product, not three unrelated products.

## Planned stack

- **Frontend:** HTML, CSS, vanilla JavaScript (ES modules), static hosting on Cloudflare Pages
- **Backend / database / auth:** Supabase (PostgreSQL, PostgREST, Auth, Row Level Security)
- **Charts:** Chart.js (admin analytics)
- **Source:** GitHub (`duynam3004/green-shell`)
- **Payments:** manual bank transfer and cash on delivery (COD)
- **Analytics:** order count, unique buyers (normalized phone), units sold, revenue
- **No paid dependencies or services assumed**

## Project documentation

| Document | Contents |
|---|---|
| [docs/REQUIREMENTS.md](docs/REQUIREMENTS.md) | Scope, functional/non-functional requirements, analytics policy, open business questions (Q1–Q16) |
| [docs/DATABASE.md](docs/DATABASE.md) | Data model, ERD, RPCs, state machines, RLS matrix, analytics definitions |
| [database/schema.sql](database/schema.sql) | Executable PostgreSQL/Supabase schema (tables, functions, RLS, grants) |
| [docs/API_CONTRACT.md](docs/API_CONTRACT.md) | Frontend/backend interface, request/response shapes, errors |
| [docs/PROJECT_STATUS.md](docs/PROJECT_STATUS.md) | Completed work, decisions, pending decisions, risks, verification |
| [docs/HANDOVER.md](docs/HANDOVER.md) | Supabase/Cloudflare setup, operations runbooks, security tests, handover checklist |
| [AGENTS.md](AGENTS.md) | Project rules, architecture, security requirements, coding conventions |

## Current deliverable

This milestone delivers architecture and documentation only. No storefront or admin
pages are implemented yet. Business values (variant prices, shipping fees, bank details,
product content) are intentionally not seeded; see the open questions in
[docs/REQUIREMENTS.md](docs/REQUIREMENTS.md#14-open-questions).
