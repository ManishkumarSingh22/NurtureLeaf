# NurtureLeaf — Supabase Database Foundation (Phase 1A)

This directory contains the Phase 1A PostgreSQL schema migration for **Supabase**. No frontend files have been modified yet, and no credentials or service-role keys belong in this repository.

---

## Files

- `migrations/0001_nurtureleaf_phase1a_schema.sql` — **Initial baseline migration** (for provisioning a fresh database) containing:
  - Extensions (`pgcrypto`)
  - Trigger functions (`set_updated_at` using session-timezone-safe `now()`, `handle_new_user`, `prevent_profile_privilege_escalation`)
  - 8 normalized tables with constraints, composite ownership foreign keys, and indexes
  - Row Level Security (RLS) policies + least-privilege grants
  - Protected initial seed data (`ON CONFLICT ... DO NOTHING`): **10 plant categories**, **24 plants** (all 21 existing NurtureLeaf plants + 3 sample records covering Vegetable, Fruit, and Culinary Herb categories), **multi-category mappings**, and **initial care guides**

---

## How to Run the SQL in Supabase SQL Editor

1. **Create a Supabase Project**
   - Go to [https://supabase.com/dashboard](https://supabase.com/dashboard) and create a new project (choose the region closest to your users, e.g., `ap-south-1` Mumbai).
   - Store your database password safely. Do **not** commit any keys to GitHub.

2. **Open the SQL Editor**
   - In the Supabase Dashboard sidebar, select **SQL Editor** → **New query**.

3. **Paste & Execute the Initial Migration**
   - Open `supabase/migrations/0001_nurtureleaf_phase1a_schema.sql`.
   - Copy the entire contents and paste it into the SQL Editor.
   - Click **Run** (or press `Ctrl+Enter` / `Cmd+Enter`).
   - Confirm execution succeeds with no errors. (Wrapped in `begin; ... commit;` with `ON CONFLICT ... DO NOTHING` on seed inserts so accidental re-runs won't overwrite manual catalog edits.)

4. **Verify the Database Setup**
   Run these quick read-only checks in a new SQL Editor tab:

   ```sql
   -- 1. Confirm all 8 tables exist in public schema
   select table_name
   from information_schema.tables
   where table_schema = 'public'
   order by table_name;

   -- 2. Confirm Row Level Security is enabled on all 8 tables
   select tablename, rowsecurity
   from pg_tables
   where schemaname = 'public'
   order by tablename;

   -- 3. Confirm all 10 categories are seeded and populated
   select c.display_order, c.name, count(m.plant_id) as plant_count
   from public.plant_categories c
   left join public.plant_categories_mapping m on m.category_id = c.id
   group by c.id, c.display_order, c.name
   order by c.display_order;

   -- 4. Confirm plant count (expected: 24) and care guides count (expected: 3)
   select
     (select count(*) from public.plants) as plants_count,
     (select count(*) from public.care_guides) as care_guides_count;
   ```

5. **Confirm Auth Trigger & Test RLS (Optional Manual Check)**
   - In **Authentication → Users**, create a test user; verify a matching row automatically appears in `public.profiles` with `role = 'customer'`.
   - In **Table Editor**, inspect `public.plants` and `public.plant_categories` to review the seeded records.
   - Never expose your **`service_role`** key in frontend code (only the public **`anon`** / publishable key will ever be used later in Phase 1B, protected by RLS).

---

## Migration Strategy & Seed-Data Protection

- **`0001_nurtureleaf_phase1a_schema.sql` is the initial baseline migration** — intended to provision a fresh Supabase database once.
- **`CREATE TABLE IF NOT EXISTS` does NOT upgrade existing tables.** If a table already exists, PostgreSQL silently skips the statement without adding new columns, changing types, or updating constraints.
- **All future schema changes** (new columns, marketplace tables, seller dashboard, AI scans, SoilMaster IoT) **must** be created as separate, sequentially versioned migration files (e.g., `0002_marketplace_schema.sql`, `0003_ai_scans.sql`) using explicit `ALTER TABLE` / `CREATE TABLE` statements.
- **Seed-data protection policy:**
  - All seed statements in `0001` (`plant_categories`, `plants`, `plant_categories_mapping`, and `care_guides`) avoid overwriting existing rows (`ON CONFLICT ... DO NOTHING` / `WHERE NOT EXISTS`).
  - Re-running `0001` on an active database will **not** reset descriptions, care instructions, image paths, `is_active` flags, or reassigned primary categories that were manually edited later.
  - Note: for `plant_categories_mapping`, using `ON CONFLICT DO NOTHING` (no single target) safely skips both duplicate `(plant_id, category_id)` pairs and `uq_plant_primary_category` conflicts if a plant's primary category was later changed.
  - When you *intentionally* want to update existing plant records or add new catalog entries in the future, use a targeted versioned data migration (explicit `UPDATE ... WHERE slug = ...` or scoped upsert) or admin tooling rather than editing and re-running `0001`.

---

## Primary Category Integrity (`plant_categories_mapping`)

Currently, the partial unique index:

```sql
create unique index if not exists uq_plant_primary_category
  on public.plant_categories_mapping (plant_id)
  where is_primary = true;
```

guarantees **at most one** primary category per plant (`0` or `1`), preventing duplicates. It does **not** by itself enforce **at least one** primary category (a plant can have `0` primary categories if all rows are `false` or deleted).

| Approach | Guarantee | Trade-offs |
| :--- | :--- | :--- |
| **Current: Partial unique index + transactional admin/RPC logic** *(recommended for Phase 1A)* | At most 1 at DB level; exactly 1 enforced by app/RPC transaction | Simplest schema; easy to swap a plant's primary category inside a transaction; relies on callers not bypassing the RPC to delete/unset the last primary mapping. |
| **`plants.primary_category_id` (`NOT NULL` FK)** | Strictly 1 primary category on every plant | Prevents `0` primaries natively, but duplicates category membership if also stored in `plant_categories_mapping` (risk of drift without extra constraints or sync triggers). |
| **`DEFERRABLE INITIALLY DEFERRED` constraint trigger** | Strictly 1 primary category at `COMMIT` time, even for raw SQL | Strongest engine-level invariant, but adds trigger complexity, can complicate bulk deletes/re-parenting, and fails only at `COMMIT` time (harder to debug). |

If future admin tools or automated imports write directly to `plant_categories_mapping`, you can add a transactional RPC (e.g., `set_plant_primary_category(plant_id, category_id)`) or evaluate a deferred constraint trigger in a future versioned migration (`0002+`).

---

## How This Schema Scales to Future Features

| Future Feature | How It Plugs Into Phase 1A Without Rewriting Core Tables |
| :--- | :--- |
| **Marketplace (Plants, Fertilizers, Pots, Tools, SoilMaster)** | Add `products`, `product_images`, `cart_items`, and `orders` / `order_items` tables referencing `public.plants(id)` (nullable FK for non-plant items like fertilizers/devices) and `public.profiles(id)` as `buyer_id`. |
| **Seller Registration & Dashboard** | `public.profiles.role` already supports `'seller'`. Add `sellers` (1:1 with `profiles`), `seller_documents`, and `payouts`; attach `seller_id` to `products` and `order_items` with seller-scoped RLS policies. |
| **AI Plant Identification** | Add `ai_scans` (`user_id`, `image_path`, `scan_type = 'identify'`, `predicted_plant_id` FK → `public.plants(id)`, `confidence`, `raw_response jsonb`). Users can save identified plants directly into `public.user_plants` with `source = 'ai_scan'`. |
| **AI Disease Detection** | Reuse `ai_scans` (`scan_type = 'disease'`, `user_plant_id` composite FK → `public.user_plants(id, user_id)`, `diagnosis`, `severity`, `treatment_steps jsonb`). Join against `public.plants.common_problems` and future `products` for targeted remedy recommendations. |
| **Personalized Care & Reminders** | `user_plants` stores user-specific environment (`location_type`, `sunlight_exposure`, `pot_size`, `custom_watering_interval_days`), feeding directly into `reminders` (already indexed by `next_due_at WHERE is_active = true` for cron/Edge Function workers) and `care_logs`. |
| **SoilMaster IoT Devices** | Add `devices` and `device_telemetry` referencing `public.user_plants(id, user_id)` so live moisture/temperature/light readings auto-trigger `reminders` and log events into `care_logs` (`metadata jsonb`). |
| **Delivery & Order Tracking** | Add `addresses`, `shipments`, and `tracking_events` linked to `orders`, reusing `profiles.phone` and `profiles.notification_preferences`. |
| **Customer & Seller Support** | Add `support_tickets` and `ticket_messages` referencing `public.profiles(id)` and optional `order_id` / `user_plant_id`. |
| **New Plant Attributes** | Add low-frequency or experimental attributes directly in `plants.extra_attributes` (`jsonb`, GIN-indexed) with zero schema churn; promote frequently filtered fields to typed columns later. |

---

## Deployment Note (GitHub Pages)

`.github/workflows/static.yml` currently uploads the entire repository (`path: '.'`) to GitHub Pages. Although these SQL files contain **no secrets**, you may optionally restrict the workflow later so `supabase/` is excluded from the public static site artifact.
