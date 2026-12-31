-- =============================================================================
-- NurtureLeaf — Phase 1A: Supabase (PostgreSQL) Database Foundation
-- Migration: 0001_nurtureleaf_phase1a_schema.sql
--
-- Scope:
--   1. Core tables: profiles, plant_categories, plants,
--      plant_categories_mapping, user_plants, care_guides, care_logs, reminders
--   2. Constraints, composite ownership FKs, indexes (B-tree, partial, GIN)
--   3. Automatic updated_at trigger, auth.users -> profiles trigger,
--      and profile role-escalation protection trigger
--   4. Row Level Security (RLS) policies + least-privilege grants
--   5. Idempotent seed data:
--        - 10 plant categories
--        - 24 plants (all 21 existing NurtureLeaf plants + 3 test samples so
--          every category is populated for testing)
--        - Multi-category mappings
--        - General & sample species care guides
--
-- Notes:
--   - INITIAL BASELINE MIGRATION: Run once to provision a fresh database.
--     CREATE TABLE IF NOT EXISTS does NOT alter or upgrade existing tables,
--     columns, or constraints. All future schema changes MUST be written as
--     separate, sequentially versioned migration files (0002_..., 0003_...).
--   - SEED PROTECTION: All seed inserts use ON CONFLICT ... DO NOTHING so an
--     accidental re-run will NOT overwrite manual edits to categories, plants,
--     or category mappings. Use targeted versioned data migrations or admin
--     tooling for intentional updates to existing seed records.
--   - TIMESTAMPS: Uses now() directly on timestamptz columns (never
--     timezone('utc', now())), ensuring accurate UTC instants regardless of
--     the PostgreSQL session TimeZone setting.
--   - PRIMARY CATEGORY: uq_plant_primary_category enforces AT MOST ONE primary
--     category per plant (0 or 1). Enforcing EXACTLY ONE (at least 1) is
--     intentionally deferred to transactional admin/RPC logic in this phase
--     (see supabase/README.md for trade-offs).
--   - Contains NO secrets, API keys, or service-role credentials.
--   - Does NOT modify auth.users schema directly (only attaches a trigger).
-- =============================================================================

begin;

-- -----------------------------------------------------------------------------
-- 1. EXTENSIONS
-- -----------------------------------------------------------------------------
create extension if not exists pgcrypto;

-- -----------------------------------------------------------------------------
-- 2. UTILITY TRIGGER FUNCTIONS
-- -----------------------------------------------------------------------------

-- Keeps updated_at synchronized on row modifications (now() is session-timezone-safe for timestamptz)
create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- Auto-creates a customer profile when a user signs up via Supabase Auth
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (
    id,
    full_name,
    display_name,
    avatar_url,
    role
  )
  values (
    new.id,
    nullif(trim(coalesce(new.raw_user_meta_data ->> 'full_name', '')), ''),
    nullif(trim(coalesce(new.raw_user_meta_data ->> 'display_name', new.raw_user_meta_data ->> 'full_name', '')), ''),
    nullif(trim(coalesce(new.raw_user_meta_data ->> 'avatar_url', '')), ''),
    'customer'
  )
  on conflict (id) do nothing;

  return new;
end;
$$;

-- Restrict direct execution of this SECURITY DEFINER trigger function
revoke execute on function public.handle_new_user()
  from public, anon, authenticated;

-- Prevents authenticated users from self-promoting role or changing id/is_active
create or replace function public.prevent_profile_privilege_escalation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user not in ('postgres', 'service_role', 'supabase_admin')
     and coalesce(auth.role(), '') <> 'service_role' then
    if new.id is distinct from old.id then
      raise exception 'Cannot modify profile id';
    end if;
    if new.role is distinct from old.role then
      raise exception 'Cannot modify profile role';
    end if;
    if new.is_active is distinct from old.is_active then
      raise exception 'Cannot modify profile active status';
    end if;
  end if;
  return new;
end;
$$;

-- Restrict direct execution of internal trigger functions
REVOKE EXECUTE ON FUNCTION public.set_updated_at()
FROM PUBLIC, anon, authenticated;

REVOKE EXECUTE ON FUNCTION public.prevent_profile_privilege_escalation()
FROM PUBLIC, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 3. TABLES
-- -----------------------------------------------------------------------------

-- 3.1 profiles (linked 1:1 with auth.users)
create table if not exists public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  full_name text,
  display_name text,
  phone text,
  avatar_url text,
  role text not null default 'customer'
    check (role in ('customer', 'seller', 'admin')),
  city text,
  state text,
  country text not null default 'IN',
  preferred_units text not null default 'metric'
    check (preferred_units in ('metric', 'imperial')),
  timezone text not null default 'Asia/Kolkata',
  notification_preferences jsonb not null
    default '{"email": true, "push": true, "sms": false, "whatsapp": false}'::jsonb
    check (jsonb_typeof(notification_preferences) = 'object'),
  metadata jsonb not null default '{}'::jsonb
    check (jsonb_typeof(metadata) = 'object'),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- 3.2 plant_categories (the 10 core NurtureLeaf categories)
create table if not exists public.plant_categories (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique
    check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  name text not null unique,
  description text not null default '',
  icon text,
  image_path text,
  display_order integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- 3.3 plants (structured & extensible catalog)
create table if not exists public.plants (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique
    check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  name text not null,
  scientific_name text,
  common_names text[] not null default '{}',
  family text,
  description text not null default '',

  -- Media
  primary_image_path text,
  gallery_images jsonb not null default '[]'::jsonb
    check (jsonb_typeof(gallery_images) = 'array'),

  -- Watering requirements
  watering_level text
    check (watering_level is null or watering_level in ('very_low', 'low', 'moderate', 'high')),
  watering_interval_days_min integer
    check (watering_interval_days_min is null or watering_interval_days_min > 0),
  watering_interval_days_max integer
    check (watering_interval_days_max is null or watering_interval_days_max > 0),
  watering_notes text,

  -- Sunlight requirements
  sunlight_level text
    check (sunlight_level is null or sunlight_level in ('low', 'medium', 'bright_indirect', 'partial_sun', 'full_sun')),
  sunlight_hours_min numeric(4, 1)
    check (sunlight_hours_min is null or (sunlight_hours_min >= 0 and sunlight_hours_min <= 24)),
  sunlight_hours_max numeric(4, 1)
    check (sunlight_hours_max is null or (sunlight_hours_max >= 0 and sunlight_hours_max <= 24)),
  sunlight_notes text,

  -- Soil & climate
  soil_type text,
  soil_ph_min numeric(3, 1)
    check (soil_ph_min is null or (soil_ph_min >= 0 and soil_ph_min <= 14)),
  soil_ph_max numeric(3, 1)
    check (soil_ph_max is null or (soil_ph_max >= 0 and soil_ph_max <= 14)),
  temp_min_c numeric(4, 1),
  temp_max_c numeric(4, 1),
  humidity_level text
    check (humidity_level is null or humidity_level in ('low', 'moderate', 'high')),
  humidity_notes text,

  -- Fertilizer requirements
  fertilizer_type text,
  fertilizer_frequency_days integer
    check (fertilizer_frequency_days is null or fertilizer_frequency_days > 0),
  fertilizer_notes text,

  -- Growth information
  growth_rate text
    check (growth_rate is null or growth_rate in ('slow', 'moderate', 'fast')),
  mature_height_cm_min integer
    check (mature_height_cm_min is null or mature_height_cm_min > 0),
  mature_height_cm_max integer
    check (mature_height_cm_max is null or mature_height_cm_max > 0),
  flowering_season text,
  lifespan_type text
    check (lifespan_type is null or lifespan_type in ('annual', 'biennial', 'perennial', 'seasonal')),
  growth_notes text,

  -- Suitability & maintenance
  maintenance_level text
    check (maintenance_level is null or maintenance_level in ('easy', 'moderate', 'challenging')),
  air_purifying boolean not null default false,
  indoor_suitable boolean not null default false,
  outdoor_suitable boolean not null default false,

  -- Toxicity (NULL = not yet verified)
  toxicity_pets boolean,
  toxicity_humans boolean,
  toxicity_notes text,

  -- Care details & troubleshooting
  benefits text[] not null default '{}',
  common_problems jsonb not null default '[]'::jsonb
    check (jsonb_typeof(common_problems) = 'array'),
  propagation_methods text[] not null default '{}',
  propagation_notes text,
  pruning_instructions text,
  repotting_instructions text,
  care_tip text,

  -- Extensibility & search
  tags text[] not null default '{}',
  extra_attributes jsonb not null default '{}'::jsonb
    check (jsonb_typeof(extra_attributes) = 'object'),
  search_vector tsvector generated always as (
    setweight(to_tsvector('english', coalesce(name, '')), 'A') ||
    setweight(to_tsvector('english', coalesce(scientific_name, '')), 'B') ||
    setweight(to_tsvector('english', coalesce(description, '')), 'C')
  ) stored,

  -- Publishing lifecycle
  is_published boolean not null default true,
  created_by uuid references public.profiles (id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),

  -- Cross-column range consistency checks
  constraint plants_watering_range_chk check (
    watering_interval_days_min is null
    or watering_interval_days_max is null
    or watering_interval_days_max >= watering_interval_days_min
  ),
  constraint plants_sunlight_hours_range_chk check (
    sunlight_hours_min is null
    or sunlight_hours_max is null
    or sunlight_hours_max >= sunlight_hours_min
  ),
  constraint plants_soil_ph_range_chk check (
    soil_ph_min is null
    or soil_ph_max is null
    or soil_ph_max >= soil_ph_min
  ),
  constraint plants_temp_range_chk check (
    temp_min_c is null
    or temp_max_c is null
    or temp_max_c >= temp_min_c
  ),
  constraint plants_height_range_chk check (
    mature_height_cm_min is null
    or mature_height_cm_max is null
    or mature_height_cm_max >= mature_height_cm_min
  )
);

-- 3.4 plant_categories_mapping (many-to-many plants <-> categories)
create table if not exists public.plant_categories_mapping (
  plant_id uuid not null references public.plants (id) on delete cascade,
  category_id uuid not null references public.plant_categories (id) on delete cascade,
  is_primary boolean not null default false,
  created_at timestamptz not null default now(),
  primary key (plant_id, category_id)
);

-- 3.5 user_plants (My Plants collection per user)
create table if not exists public.user_plants (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  plant_id uuid not null references public.plants (id) on delete restrict,
  nickname text,
  location_type text not null default 'indoor'
    check (location_type in ('indoor', 'balcony', 'terrace', 'garden', 'office', 'window_sill', 'other')),
  location_label text,
  sunlight_exposure text
    check (sunlight_exposure is null or sunlight_exposure in ('low', 'medium', 'bright_indirect', 'partial_sun', 'full_sun')),
  pot_size text,
  soil_mix text,
  acquired_at date,
  custom_watering_interval_days integer
    check (custom_watering_interval_days is null or custom_watering_interval_days > 0),
  custom_fertilizer_interval_days integer
    check (custom_fertilizer_interval_days is null or custom_fertilizer_interval_days > 0),
  last_watered_at timestamptz,
  last_fertilized_at timestamptz,
  health_status text not null default 'healthy'
    check (health_status in ('healthy', 'needs_attention', 'sick', 'recovering', 'dormant')),
  photo_url text,
  notes text,
  source text not null default 'catalog'
    check (source in ('catalog', 'migrated_local', 'marketplace', 'ai_scan', 'manual')),
  metadata jsonb not null default '{}'::jsonb
    check (jsonb_typeof(metadata) = 'object'),
  is_archived boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  -- Enables composite FKs from care_logs and reminders to guarantee ownership match
  constraint user_plants_id_user_unique unique (id, user_id)
);

-- 3.6 care_guides (species-specific and general plant-care instructions)
create table if not exists public.care_guides (
  id uuid primary key default gen_random_uuid(),
  plant_id uuid references public.plants (id) on delete cascade,
  guide_type text not null
    check (guide_type in (
      'general', 'watering', 'sunlight', 'soil', 'fertilizing',
      'pruning', 'repotting', 'propagation', 'pest_disease',
      'seasonal', 'troubleshooting'
    )),
  season text not null default 'all'
    check (season in ('all', 'spring', 'summer', 'monsoon', 'autumn', 'winter')),
  environment text not null default 'all'
    check (environment in ('all', 'indoor', 'balcony', 'terrace', 'outdoor')),
  title text not null,
  summary text,
  content text,
  steps jsonb not null default '[]'::jsonb
    check (jsonb_typeof(steps) = 'array'),
  tips text[] not null default '{}',
  sort_order integer not null default 0,
  is_published boolean not null default true,
  created_by uuid references public.profiles (id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- 3.7 care_logs (user care history per saved plant)
create table if not exists public.care_logs (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  user_plant_id uuid not null,
  care_type text not null
    check (care_type in (
      'watering', 'fertilizing', 'pruning', 'repotting', 'misting',
      'sunlight_rotation', 'pest_treatment', 'soil_change',
      'observation', 'other'
    )),
  performed_at timestamptz not null default now(),
  amount text,
  notes text,
  photo_url text,
  metadata jsonb not null default '{}'::jsonb
    check (jsonb_typeof(metadata) = 'object'),
  created_at timestamptz not null default now(),
  constraint care_logs_user_plant_owner_fk
    foreign key (user_plant_id, user_id)
    references public.user_plants (id, user_id)
    on delete cascade
);

-- 3.8 reminders (scheduled care notifications per saved plant)
create table if not exists public.reminders (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  user_plant_id uuid not null,
  reminder_type text not null
    check (reminder_type in (
      'watering', 'sunlight', 'fertilizing', 'pruning',
      'repotting', 'misting', 'pest_check', 'custom'
    )),
  title text not null,
  notes text,
  interval_days integer
    check (interval_days is null or interval_days > 0),
  time_of_day time not null default '08:00:00',
  timezone text not null default 'Asia/Kolkata',
  next_due_at timestamptz not null,
  last_completed_at timestamptz,
  last_notified_at timestamptz,
  is_active boolean not null default true,
  notification_channels text[] not null default array['push', 'email']::text[]
    check (notification_channels <@ array['push', 'email', 'sms', 'whatsapp']::text[]),
  metadata jsonb not null default '{}'::jsonb
    check (jsonb_typeof(metadata) = 'object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint reminders_user_plant_owner_fk
    foreign key (user_plant_id, user_id)
    references public.user_plants (id, user_id)
    on delete cascade
);

-- -----------------------------------------------------------------------------
-- 4. INDEXES
-- -----------------------------------------------------------------------------

-- profiles
create index if not exists idx_profiles_role on public.profiles (role);
create unique index if not exists uq_profiles_phone
  on public.profiles (phone)
  where phone is not null;

-- plant_categories
create index if not exists idx_plant_categories_active_order
  on public.plant_categories (display_order)
  where is_active = true;

-- plants
create index if not exists idx_plants_published_name
  on public.plants (name)
  where is_published = true;
create index if not exists idx_plants_filters
  on public.plants (maintenance_level, sunlight_level, watering_level)
  where is_published = true;
create index if not exists idx_plants_search_vector
  on public.plants using gin (search_vector);
create index if not exists idx_plants_tags
  on public.plants using gin (tags);
create index if not exists idx_plants_common_problems
  on public.plants using gin (common_problems);
create index if not exists idx_plants_extra_attributes
  on public.plants using gin (extra_attributes);

-- plant_categories_mapping
create index if not exists idx_pcm_category_plant
  on public.plant_categories_mapping (category_id, plant_id);
-- Guarantees at most ONE primary category per plant (0 or 1).
-- Enforcing "exactly one" (at least 1) is handled in application/RPC transactions
-- to keep primary-category swapping simple without deferred trigger complexity.
-- See supabase/README.md ("Primary Category Integrity") for full trade-offs.
create unique index if not exists uq_plant_primary_category
  on public.plant_categories_mapping (plant_id)
  where is_primary = true;

-- user_plants
create index if not exists idx_user_plants_owner_active
  on public.user_plants (user_id, is_archived, created_at desc);
create index if not exists idx_user_plants_plant_id
  on public.user_plants (plant_id);

-- care_guides
create index if not exists idx_care_guides_plant_type
  on public.care_guides (plant_id, guide_type, sort_order)
  where is_published = true;
create index if not exists idx_care_guides_general_browse
  on public.care_guides (guide_type, season, environment)
  where is_published = true;

-- care_logs
create index if not exists idx_care_logs_user_time
  on public.care_logs (user_id, performed_at desc);
create index if not exists idx_care_logs_user_plant_time
  on public.care_logs (user_plant_id, performed_at desc);
create index if not exists idx_care_logs_user_type
  on public.care_logs (user_id, care_type);

-- reminders
create index if not exists idx_reminders_due_active
  on public.reminders (next_due_at)
  where is_active = true;
create index if not exists idx_reminders_user_due
  on public.reminders (user_id, is_active, next_due_at);
create index if not exists idx_reminders_user_plant
  on public.reminders (user_plant_id);

-- -----------------------------------------------------------------------------
-- 5. TRIGGERS
-- -----------------------------------------------------------------------------

drop trigger if exists trg_profiles_updated_at on public.profiles;
create trigger trg_profiles_updated_at
  before update on public.profiles
  for each row execute function public.set_updated_at();

drop trigger if exists trg_profiles_prevent_escalation on public.profiles;
create trigger trg_profiles_prevent_escalation
  before update on public.profiles
  for each row execute function public.prevent_profile_privilege_escalation();

drop trigger if exists trg_plant_categories_updated_at on public.plant_categories;
create trigger trg_plant_categories_updated_at
  before update on public.plant_categories
  for each row execute function public.set_updated_at();

drop trigger if exists trg_plants_updated_at on public.plants;
create trigger trg_plants_updated_at
  before update on public.plants
  for each row execute function public.set_updated_at();

drop trigger if exists trg_user_plants_updated_at on public.user_plants;
create trigger trg_user_plants_updated_at
  before update on public.user_plants
  for each row execute function public.set_updated_at();

drop trigger if exists trg_care_guides_updated_at on public.care_guides;
create trigger trg_care_guides_updated_at
  before update on public.care_guides
  for each row execute function public.set_updated_at();

drop trigger if exists trg_reminders_updated_at on public.reminders;
create trigger trg_reminders_updated_at
  before update on public.reminders
  for each row execute function public.set_updated_at();

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- -----------------------------------------------------------------------------
-- 6. ROW LEVEL SECURITY (RLS) & GRANTS
-- -----------------------------------------------------------------------------

alter table public.profiles enable row level security;
alter table public.plant_categories enable row level security;
alter table public.plants enable row level security;
alter table public.plant_categories_mapping enable row level security;
alter table public.user_plants enable row level security;
alter table public.care_guides enable row level security;
alter table public.care_logs enable row level security;
alter table public.reminders enable row level security;

-- Least-privilege base grants
revoke all on public.profiles from anon, authenticated;
revoke all on public.plant_categories from anon, authenticated;
revoke all on public.plants from anon, authenticated;
revoke all on public.plant_categories_mapping from anon, authenticated;
revoke all on public.user_plants from anon, authenticated;
revoke all on public.care_guides from anon, authenticated;
revoke all on public.care_logs from anon, authenticated;
revoke all on public.reminders from anon, authenticated;

-- Public read grants for catalog tables
grant select on public.plant_categories to anon, authenticated;
grant select on public.plants to anon, authenticated;
grant select on public.plant_categories_mapping to anon, authenticated;
grant select on public.care_guides to anon, authenticated;

-- Authenticated-only grants for user-owned tables
grant select, insert, update on public.profiles to authenticated;
grant select, insert, update, delete on public.user_plants to authenticated;
grant select, insert, update, delete on public.care_logs to authenticated;
grant select, insert, update, delete on public.reminders to authenticated;

-- 6.1 profiles policies
drop policy if exists "profiles_select_own" on public.profiles;
create policy "profiles_select_own"
  on public.profiles for select
  to authenticated
  using ((select auth.uid()) = id);

drop policy if exists "profiles_insert_own" on public.profiles;
create policy "profiles_insert_own"
  on public.profiles for insert
  to authenticated
  with check ((select auth.uid()) = id and role = 'customer');

drop policy if exists "profiles_update_own" on public.profiles;
create policy "profiles_update_own"
  on public.profiles for update
  to authenticated
  using ((select auth.uid()) = id)
  with check ((select auth.uid()) = id);

-- 6.2 plant_categories policies (public read of active categories)
drop policy if exists "plant_categories_select_active" on public.plant_categories;
create policy "plant_categories_select_active"
  on public.plant_categories for select
  to anon, authenticated
  using (is_active = true);

-- 6.3 plants policies (public read of published plants)
drop policy if exists "plants_select_published" on public.plants;
create policy "plants_select_published"
  on public.plants for select
  to anon, authenticated
  using (is_published = true);

-- 6.4 plant_categories_mapping policies (public read for published plants & active categories)
drop policy if exists "pcm_select_published" on public.plant_categories_mapping;
create policy "pcm_select_published"
  on public.plant_categories_mapping for select
  to anon, authenticated
  using (
    exists (
      select 1 from public.plants p
      where p.id = plant_categories_mapping.plant_id
        and p.is_published = true
    )
    and exists (
      select 1 from public.plant_categories c
      where c.id = plant_categories_mapping.category_id
        and c.is_active = true
    )
  );

-- 6.5 care_guides policies (public read of published general or published-plant guides)
drop policy if exists "care_guides_select_published" on public.care_guides;
create policy "care_guides_select_published"
  on public.care_guides for select
  to anon, authenticated
  using (
    is_published = true
    and (
      plant_id is null
      or exists (
        select 1 from public.plants p
        where p.id = care_guides.plant_id
          and p.is_published = true
      )
    )
  );

-- 6.6 user_plants policies (owner-only CRUD)
drop policy if exists "user_plants_select_own" on public.user_plants;
create policy "user_plants_select_own"
  on public.user_plants for select
  to authenticated
  using ((select auth.uid()) = user_id);

drop policy if exists "user_plants_insert_own" on public.user_plants;
create policy "user_plants_insert_own"
  on public.user_plants for insert
  to authenticated
  with check ((select auth.uid()) = user_id);

drop policy if exists "user_plants_update_own" on public.user_plants;
create policy "user_plants_update_own"
  on public.user_plants for update
  to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

drop policy if exists "user_plants_delete_own" on public.user_plants;
create policy "user_plants_delete_own"
  on public.user_plants for delete
  to authenticated
  using ((select auth.uid()) = user_id);

-- 6.7 care_logs policies (owner-only CRUD; composite FK enforces user_plant ownership)
drop policy if exists "care_logs_select_own" on public.care_logs;
create policy "care_logs_select_own"
  on public.care_logs for select
  to authenticated
  using ((select auth.uid()) = user_id);

drop policy if exists "care_logs_insert_own" on public.care_logs;
create policy "care_logs_insert_own"
  on public.care_logs for insert
  to authenticated
  with check ((select auth.uid()) = user_id);

drop policy if exists "care_logs_update_own" on public.care_logs;
create policy "care_logs_update_own"
  on public.care_logs for update
  to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

drop policy if exists "care_logs_delete_own" on public.care_logs;
create policy "care_logs_delete_own"
  on public.care_logs for delete
  to authenticated
  using ((select auth.uid()) = user_id);

-- 6.8 reminders policies (owner-only CRUD; composite FK enforces user_plant ownership)
drop policy if exists "reminders_select_own" on public.reminders;
create policy "reminders_select_own"
  on public.reminders for select
  to authenticated
  using ((select auth.uid()) = user_id);

drop policy if exists "reminders_insert_own" on public.reminders;
create policy "reminders_insert_own"
  on public.reminders for insert
  to authenticated
  with check ((select auth.uid()) = user_id);

drop policy if exists "reminders_update_own" on public.reminders;
create policy "reminders_update_own"
  on public.reminders for update
  to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

drop policy if exists "reminders_delete_own" on public.reminders;
create policy "reminders_delete_own"
  on public.reminders for delete
  to authenticated
  using ((select auth.uid()) = user_id);

-- -----------------------------------------------------------------------------
-- 7. SEED DATA — 10 PLANT CATEGORIES
-- Uses ON CONFLICT (slug) DO NOTHING so re-running the initial migration never
-- overwrites categories that were manually edited or deactivated later.
-- -----------------------------------------------------------------------------

insert into public.plant_categories (slug, name, description, display_order)
values
  ('indoor-decorative-plants', 'Indoor Decorative Plants', 'Stylish foliage plants suited for living rooms, offices, and interior décor.', 1),
  ('household-plants', 'Household Plants', 'Everyday easy-care plants ideal for homes and beginner plant parents.', 2),
  ('balcony-terrace-plants', 'Balcony & Terrace Plants', 'Sun- and wind-tolerant plants that thrive in balcony planters and terrace gardens.', 3),
  ('flowering-plants', 'Flowering Plants', 'Ornamental and fragrant blooming plants for color, pollinators, and gardens.', 4),
  ('vegetable-plants', 'Vegetable Plants', 'Edible garden crops suitable for home pots, grow bags, and terrace beds.', 5),
  ('fruit-plants', 'Fruit Plants', 'Dwarf and container-friendly fruit-bearing plants for home and terrace gardening.', 6),
  ('herbs', 'Herbs', 'Culinary and aromatic herbs easy to grow on windowsills, balconies, and kitchens.', 7),
  ('medicinal-plants', 'Medicinal Plants', 'Traditional wellness and soothing plants valued for herbal and home remedies.', 8),
  ('succulents-cacti', 'Succulents & Cacti', 'Drought-tolerant plants that store water in thick leaves or stems.', 9),
  ('ornamental-plants', 'Ornamental Plants', 'Vibrant statement plants grown for distinctive leaf shape, color, or cultural beauty.', 10)
on conflict (slug) do nothing;

-- -----------------------------------------------------------------------------
-- 8. SEED DATA — PLANTS (21 existing NurtureLeaf plants + 3 category samples)
-- Uses ON CONFLICT (slug) DO NOTHING so re-running this initial migration does
-- NOT overwrite plant records that were later updated via Table Editor, admin
-- tools, or subsequent versioned data migrations.
-- -----------------------------------------------------------------------------

insert into public.plants (
  slug, name, scientific_name, common_names, family, description,
  primary_image_path,
  watering_level, watering_interval_days_min, watering_interval_days_max, watering_notes,
  sunlight_level, sunlight_hours_min, sunlight_hours_max, sunlight_notes,
  soil_type, temp_min_c, temp_max_c, humidity_level, humidity_notes,
  fertilizer_type, fertilizer_frequency_days, fertilizer_notes,
  growth_rate, lifespan_type, maintenance_level,
  air_purifying, indoor_suitable, outdoor_suitable,
  toxicity_pets, toxicity_humans, toxicity_notes,
  benefits, common_problems, propagation_methods,
  pruning_instructions, repotting_instructions, care_tip, tags, is_published
)
values
  (
    'monstera', 'Monstera', 'Monstera deliciosa', array['Swiss Cheese Plant'], 'Araceae',
    'A tropical indoor plant with large, split leaves that add a lush, modern touch to any space.',
    './Monstera.jpg',
    'moderate', 7, 10, 'Water once a week when top 1-2 inches of soil feel dry. Do not overwater.',
    'bright_indirect', 4, 6, 'Bright, indirect sunlight. Avoid harsh direct rays.',
    'Well-draining mix with peat and perlite', 18, 30, 'high', 'Mist leaves occasionally to maintain high humidity.',
    'Balanced water-soluble fertilizer (20-20-20, half strength)', 30, 'Feed monthly in spring and summer. Skip in fall and winter.',
    'moderate', 'perennial', 'easy',
    true, true, false,
    true, true, 'Mildly toxic to pets and humans if ingested (calcium oxalate crystals).',
    array['Purifies air', 'Enhances home décor'],
    '[{"problem":"Yellow leaves","cause":"Overwatering or poor drainage","solution":"Allow top soil to dry, improve drainage, check roots for rot."},{"problem":"Brown tips","cause":"Low humidity","solution":"Mist leaves or use a pebble tray/humidifier."}]'::jsonb,
    array['Stem cuttings with node', 'Air layering'],
    'Trim yellowing or damaged leaves near the main stem with clean shears.',
    'Repot every 1-2 years in spring into a pot 1-2 inches wider with fresh aroid mix.',
    'Wipe leaves often and support with a moss pole.',
    array['tropical', 'foliage', 'air-purifying'], true
  ),
  (
    'pothos', 'Pothos', 'Epipremnum aureum', array['Money Plant', 'Devil''s Ivy'], 'Araceae',
    'A fast-growing vine with heart-shaped leaves, known for bringing good luck and fresh air.',
    './Pothos.jpg',
    'low', 7, 14, 'Water once a week or when top 2 inches of soil feel dry. Avoid overwatering.',
    'bright_indirect', 2, 6, 'Bright, indirect sunlight. Tolerates low light well.',
    'Well-draining potting mix with compost', 20, 35, 'moderate', 'Adapts easily to average home humidity.',
    'Balanced liquid fertilizer (half strength)', 35, 'Feed every 4-6 weeks during the growing season.',
    'fast', 'perennial', 'easy',
    true, true, true,
    true, true, 'Toxic to cats, dogs, and humans if chewed or ingested.',
    array['Purifies air', 'Easy trailing vine', 'Adds positivity to space'],
    '[{"problem":"Yellow leaves","cause":"Overwatering","solution":"Let soil dry between waterings and ensure drainage holes."},{"problem":"Pale leaves","cause":"Low light","solution":"Move closer to bright indirect light."}]'::jsonb,
    array['Stem cuttings in water', 'Soil cuttings'],
    'Trim vines just above a leaf node to keep growth bushy and healthy.',
    'Repot every 1-2 years when roots emerge from drainage holes.',
    'Trim regularly to keep it bushy and healthy.',
    array['vine', 'beginner-friendly', 'air-purifying'], true
  ),
  (
    'jade-plant', 'Jade Plant', 'Crassula ovata', array['Lucky Plant', 'Money Tree'], 'Crassulaceae',
    'A popular succulent with thick, glossy green leaves symbolizing luck and prosperity.',
    './Jade.jpg',
    'very_low', 14, 21, 'Water every 2-3 weeks. Let soil dry completely between waterings.',
    'bright_indirect', 4, 6, 'Needs bright, indirect sunlight; tolerates direct morning sun.',
    'Well-draining cactus or succulent mix', 18, 30, 'low', 'Prefers dry to moderate indoor humidity.',
    'Diluted succulent fertilizer (quarter to half strength)', 45, 'Feed every 6-8 weeks in spring and summer. Skip in winter.',
    'slow', 'perennial', 'easy',
    false, true, true,
    true, false, 'Toxic to cats and dogs if ingested.',
    array['Symbolizes prosperity', 'Low-maintenance succulent'],
    '[{"problem":"Soft or wrinkled leaves","cause":"Overwatering or severe underwatering","solution":"Check roots for rot and adjust to soak-and-dry schedule."}]'::jsonb,
    array['Leaf cuttings', 'Stem cuttings'],
    'Pinch tips or prune leggy branches in spring to encourage a compact shape.',
    'Repot every 2-3 years using terracotta pots and gritty succulent mix.',
    'Avoid overwatering; ensure pot has good drainage.',
    array['succulent', 'drought-tolerant', 'beginner-friendly'], true
  ),
  (
    'prayer-plant', 'Prayer Plant', 'Maranta leuconeura', array['Maranta'], 'Marantaceae',
    'A colorful indoor plant with patterned leaves that fold up at night like praying hands.',
    './Prayer.jpg',
    'moderate', 4, 7, 'Keep soil slightly moist; water 1-2 times a week using filtered water if possible.',
    'bright_indirect', 3, 5, 'Bright to medium indirect sunlight. Avoid direct sun.',
    'Well-draining, rich potting mix', 18, 28, 'high', 'Loves high humidity; mist or place on a pebble tray.',
    'Balanced liquid fertilizer (10-10-10, half strength)', 21, 'Feed every 2-4 weeks in spring and summer.',
    'moderate', 'perennial', 'moderate',
    true, true, false,
    false, false, 'Non-toxic to pets and humans.',
    array['Pet-friendly foliage', 'Unique moving leaves'],
    '[{"problem":"Crispy brown tips","cause":"Low humidity or tap water chemicals","solution":"Increase humidity and switch to filtered or rainwater."}]'::jsonb,
    array['Division', 'Stem cuttings'],
    'Remove spent blooms and faded leaves at the base.',
    'Repot every 1-2 years in spring into fresh moisture-retentive airy soil.',
    'Clean leaves gently and keep away from cold drafts.',
    array['pet-friendly', 'patterned-foliage', 'humidity-loving'], true
  ),
  (
    'spider-plant', 'Spider Plant', 'Chlorophytum comosum', array['Ribbon Plant'], 'Asparagaceae',
    'An easy-to-grow indoor plant with long, green-and-white striped leaves and baby offshoots.',
    './Spider.jpg',
    'moderate', 7, 10, 'Water once a week; let top 1 inch of soil dry slightly between waterings.',
    'bright_indirect', 3, 6, 'Bright, indirect sunlight. Tolerates low light too.',
    'Well-draining potting mix', 18, 30, 'moderate', 'Prefers moderate humidity.',
    'Balanced liquid fertilizer (10-10-10, half strength)', 28, 'Feed every 2-4 weeks during spring and summer.',
    'fast', 'perennial', 'easy',
    true, true, true,
    false, false, 'Non-toxic to cats, dogs, and humans.',
    array['Excellent air purifier', 'Pet-friendly', 'Easy to propagate'],
    '[{"problem":"Brown leaf tips","cause":"Fluoride in tap water or low humidity","solution":"Use filtered water, trim dry tips, and flush soil periodically."}]'::jsonb,
    array['Plantlets (spiderettes)', 'Division'],
    'Trim brown leaf tips at an angle and remove spent flower stalks.',
    'Repot yearly in spring when fleshy roots fill the pot.',
    'Trim brown tips and repot yearly for fresh growth.',
    array['pet-friendly', 'air-purifying', 'hanging'], true
  ),
  (
    'areca-palm', 'Areca Palm', 'Dypsis lutescens', array['Butterfly Palm', 'Golden Cane Palm'], 'Arecaceae',
    'A graceful indoor palm with feathery green fronds that add a tropical touch to any space.',
    './ArecaPalm.jpg',
    'moderate', 7, 10, 'Water 1-2 times a week; keep soil slightly moist, not soggy.',
    'bright_indirect', 4, 6, 'Bright, filtered indirect sunlight. Avoid harsh afternoon rays.',
    'Rich, well-draining palm potting mix', 20, 30, 'high', 'Mist fronds regularly in dry climates.',
    'Palm-specific slow-release fertilizer (8-2-12)', 30, 'Feed monthly during spring and summer.',
    'moderate', 'perennial', 'moderate',
    true, true, true,
    false, false, 'Non-toxic to cats and dogs.',
    array['Air purifier', 'Natural humidifier', 'Pet-friendly'],
    '[{"problem":"Brown tips","cause":"Dry air or inconsistent watering","solution":"Boost humidity and water evenly."}]'::jsonb,
    array['Division', 'Seeds'],
    'Remove only completely brown or dead fronds cleanly at the base.',
    'Repot every 2 years in spring without burying stems deeper.',
    'Wipe leaves often and avoid overwatering.',
    array['palm', 'pet-friendly', 'air-purifying'], true
  ),
  (
    'rubber-plant', 'Rubber Plant', 'Ficus elastica', array['Rubber Fig'], 'Moraceae',
    'A bold indoor plant with large, glossy leaves that give a modern, elegant look to any room.',
    './Rubber.jpg',
    'moderate', 7, 14, 'Water once a week or when top 2 inches of soil feel dry.',
    'bright_indirect', 4, 6, 'Bright, indirect sunlight. Handles gentle morning sun.',
    'Well-draining potting mix with peat and perlite', 20, 30, 'moderate', 'Adapts well to moderate indoor humidity.',
    'Balanced houseplant fertilizer (20-20-20, half strength)', 28, 'Feed every 4 weeks in spring and summer.',
    'moderate', 'perennial', 'easy',
    true, true, true,
    true, true, 'Milky sap can irritate skin and is toxic to pets if ingested.',
    array['Purifies indoor air', 'Bold architectural foliage'],
    '[{"problem":"Leaf drop","cause":"Stress, drafts, or overwatering","solution":"Stabilize light and temperature and let top soil dry."}]'::jsonb,
    array['Stem cuttings', 'Air layering'],
    'Prune stems in spring to control height; wear gloves due to milky sap.',
    'Repot every 2 years into a slightly larger pot with fresh aerated mix.',
    'Wipe leaves regularly to keep them shiny and dust-free.',
    array['ficus', 'air-purifying', 'statement-plant'], true
  ),
  (
    'boston-fern', 'Boston Fern', 'Nephrolepis exaltata', array['Sword Fern'], 'Nephrolepidaceae',
    'A lush fern with arching green fronds that adds a fresh, elegant touch indoors.',
    './Bostorn.jpg',
    'high', 2, 4, 'Keep soil consistently moist but not soggy. Water 2-3 times a week.',
    'bright_indirect', 2, 4, 'Bright indirect light or dappled shade. Avoid direct sun.',
    'Rich, well-draining potting mix', 18, 26, 'high', 'Prefers high humidity; mist often or use a humidifier.',
    'Diluted liquid fertilizer (20-20-20, quarter strength)', 28, 'Feed every 4-6 weeks in the growing season.',
    'moderate', 'perennial', 'moderate',
    true, true, true,
    false, false, 'Non-toxic to pets and humans.',
    array['Air purifier', 'Humidity booster', 'Pet-friendly'],
    '[{"problem":"Brown crispy fronds","cause":"Low humidity or underwatering","solution":"Increase humidity and keep soil evenly moist."}]'::jsonb,
    array['Division', 'Runners'],
    'Snip dried or yellowed fronds back to the soil line.',
    'Repot in spring when fronds crowd the rim; divide if oversized.',
    'Trim dry fronds and keep away from AC or heaters.',
    array['fern', 'pet-friendly', 'humidity-loving'], true
  ),
  (
    'croton', 'Croton', 'Codiaeum variegatum', array['Garden Croton'], 'Euphorbiaceae',
    'A vibrant plant with bold, multicolored leaves that brighten any indoor or outdoor space.',
    './Croton.jpg',
    'moderate', 5, 7, 'Water once or twice a week when top inch of soil dries; keep slightly moist.',
    'full_sun', 6, 8, 'Bright light keeps leaf colors vivid; low light turns foliage dull green.',
    'Well-draining, rich potting mix', 20, 30, 'high', 'Enjoys moderate to high humidity.',
    'Balanced or high-nitrogen foliage fertilizer', 21, 'Feed every 2-4 weeks in spring and summer.',
    'moderate', 'perennial', 'moderate',
    false, true, true,
    true, true, 'Sap may cause skin irritation; toxic to pets if ingested.',
    array['Vibrant multicolored foliage', 'Adds tropical color'],
    '[{"problem":"Sudden leaf drop","cause":"Temperature swings or relocation shock","solution":"Keep in a stable bright warm spot and maintain moisture."}]'::jsonb,
    array['Stem cuttings'],
    'Prune leggy stems in spring to promote fuller colorful growth.',
    'Repot every 1-2 years in spring with well-draining nutrient-rich soil.',
    'Wipe leaves regularly and avoid moving the plant too often.',
    array['colorful-foliage', 'tropical', 'ornamental'], true
  ),
  (
    'oyster-plant', 'Oyster Plant', 'Tradescantia spathacea', array['Moses-in-the-Cradle', 'Boat Lily'], 'Commelinaceae',
    'A compact plant with striking green leaves on top and purple undersides, adding color and texture.',
    './Oyester.jpg',
    'moderate', 5, 7, 'Water once a week; let top inch of soil dry slightly between waterings.',
    'bright_indirect', 3, 6, 'Bright, indirect sunlight. Can tolerate partial shade.',
    'Well-draining potting mix', 20, 30, 'moderate', 'Prefers moderate humidity.',
    'Balanced liquid fertilizer (half strength)', 30, 'Feed every 4-6 weeks during spring and summer.',
    'fast', 'perennial', 'easy',
    false, true, true,
    true, false, 'Sap can irritate pet skin and cause mild stomach upset.',
    array['Low-maintenance', 'Compact purple-green foliage'],
    '[{"problem":"Yellow leaves","cause":"Overwatering","solution":"Ensure drainage and let soil dry slightly between waterings."}]'::jsonb,
    array['Division', 'Stem cuttings'],
    'Remove old outer leaves and pinch back stems to maintain compact form.',
    'Repot every 1-2 years or divide overcrowded clumps.',
    'Trim old leaves regularly to keep it looking fresh.',
    array['compact', 'colorful-foliage', 'easy-care'], true
  ),
  (
    'cactus', 'Cactus', 'Cactaceae spp.', array['Desert Cactus'], 'Cactaceae',
    'A hardy, low-maintenance succulent that stores water in its thick stems and thrives in dry conditions.',
    './Cactus.jpg',
    'very_low', 14, 28, 'Water every 2-3 weeks in summer; let soil dry completely before watering again.',
    'full_sun', 6, 8, 'Needs plenty of bright, direct sunlight.',
    'Sandy, well-draining cactus mix with perlite', 18, 35, 'low', 'Thrives in low humidity.',
    'Diluted cactus fertilizer (5-10-10, quarter strength)', 30, 'Feed 2-3 times during spring and summer only.',
    'slow', 'perennial', 'easy',
    false, true, true,
    false, false, 'Physical spine injury hazard; handle carefully around children and pets.',
    array['Ultra low-maintenance', 'Minimalist modern look'],
    '[{"problem":"Soft stems","cause":"Overwatering / basal rot","solution":"Stop watering, remove soft tissue, let callous, and repot dry."}]'::jsonb,
    array['Offsets (pups)', 'Stem cuttings', 'Seeds'],
    'Rarely needs pruning; remove damaged pads with tongs and sterile blade.',
    'Repot every 2-3 years using gloves or folded newspaper.',
    'Rotate occasionally for even growth and avoid overwatering.',
    array['cactus', 'drought-tolerant', 'desert'], true
  ),
  (
    'aloe-vera', 'Aloe Vera', 'Aloe barbadensis miller', array['Medicinal Aloe'], 'Asphodelaceae',
    'A succulent plant with thick, fleshy leaves filled with soothing, medicinal gel.',
    './Aloe vera.jpg',
    'very_low', 14, 21, 'Water every 2-3 weeks; let soil dry completely between waterings.',
    'full_sun', 6, 8, 'Needs 6-8 hours of bright light daily for healthy gel production.',
    'Well-draining sandy or cactus mix', 18, 30, 'low', 'Prefers dry conditions.',
    'Diluted succulent fertilizer', 120, 'Feed lightly twice a year during the growing season.',
    'moderate', 'perennial', 'easy',
    true, true, true,
    true, false, 'Latex layer inside leaf rind can upset pets if eaten; gel is used topically.',
    array['Soothing medicinal gel', 'Purifies air', 'Drought-tolerant'],
    '[{"problem":"Soft leaves","cause":"Overwatering","solution":"Switch to gritty cactus mix and soak-and-dry schedule."}]'::jsonb,
    array['Offsets (pups)'],
    'Harvest mature outer leaves cleanly at the base when needed.',
    'Repot every 2 years and separate pups into their own pots.',
    'Water at the base and avoid wetting leaves.',
    array['medicinal', 'succulent', 'air-purifying'], true
  ),
  (
    'snake-plant', 'Snake Plant', 'Dracaena trifasciata', array['Mother-in-Law''s Tongue', 'Sansevieria'], 'Asparagaceae',
    'A very hardy indoor plant that purifies air and adapts easily to a wide range of home conditions.',
    null,
    'very_low', 14, 21, 'Let soil dry completely between waterings (every 2-3 weeks in summer, monthly in winter).',
    'low', 2, 6, 'Thrives from low light to bright indirect sunlight.',
    'Well-draining cactus or succulent potting mix', 18, 30, 'low', 'Tolerates dry to moderate indoor humidity.',
    'Diluted balanced or cactus fertilizer (half strength)', 60, 'Feed lightly once or twice during spring and summer.',
    'slow', 'perennial', 'easy',
    true, true, true,
    true, true, 'Mildly toxic to pets and humans if ingested.',
    array['Purifies indoor air', 'Extremely low-maintenance', 'Releases oxygen at night'],
    '[{"problem":"Mushy yellowing leaves","cause":"Overwatering / root rot","solution":"Trim rotted roots and repot into dry gritty soil."}]'::jsonb,
    array['Division', 'Leaf cuttings'],
    'Cut damaged leaves cleanly at soil level.',
    'Repot every 2-4 years when roots tightly fill the pot.',
    'When in doubt, wait a few extra days before watering.',
    array['beginner-friendly', 'low-light', 'air-purifying'], true
  ),
  (
    'tulsi', 'Tulsi', 'Ocimum tenuiflorum', array['Holy Basil'], 'Lamiaceae',
    'A sacred and aromatic plant known for its healing, spiritual, and air-purifying properties.',
    './Tulsi.jpg',
    'high', 1, 2, 'Water every 1-2 days in summer; less in winter. Keep soil slightly moist.',
    'full_sun', 4, 6, 'Needs 4-6 hours of direct sunlight daily.',
    'Loamy, well-draining soil with organic compost', 20, 35, 'moderate', 'Thrives in moderate humidity and warmth.',
    'Organic compost or vermicompost', 30, 'Feed once a month with organic compost; avoid harsh chemicals.',
    'fast', 'perennial', 'easy',
    true, false, true,
    false, false, 'Non-toxic; widely used as an herbal tea and traditional remedy.',
    array['Medicinal & immunity support', 'Aromatic herb', 'Cultural & spiritual value'],
    '[{"problem":"Fungal infection","cause":"Waterlogging","solution":"Improve drainage, water at soil base, and ensure airflow."}]'::jsonb,
    array['Seeds', 'Stem cuttings'],
    'Pinch flower buds (manjari) regularly to promote fuller leaf growth.',
    'Repot yearly in spring into rich organic soil.',
    'Pinch flower buds regularly to promote more leaf growth.',
    array['medicinal', 'herb', 'sacred', 'balcony'], true
  ),
  (
    'dragon-plant', 'Dragon Plant', 'Dracaena marginata', array['Madagascar Dragon Tree'], 'Asparagaceae',
    'A stylish indoor plant with long, slender green leaves edged in red, perfect for homes and offices.',
    './Dragon plant.jpg',
    'low', 10, 14, 'Water once every 10-14 days; let top 1-2 inches of soil dry between waterings.',
    'bright_indirect', 3, 6, 'Bright, indirect sunlight; tolerates low light too.',
    'Well-draining potting mix with peat and perlite', 18, 30, 'moderate', 'Prefers moderate indoor humidity.',
    'Balanced fertilizer (10-10-10, half strength)', 42, 'Feed every 4-6 weeks in spring and summer.',
    'slow', 'perennial', 'easy',
    true, true, false,
    true, false, 'Toxic to cats and dogs if ingested.',
    array['Purifies air', 'Elegant upright silhouette'],
    '[{"problem":"Brown leaf tips","cause":"Fluoride in tap water or dry air","solution":"Switch to filtered water and mist occasionally."}]'::jsonb,
    array['Stem cuttings', 'Air layering'],
    'Prune tall canes in spring to encourage branching.',
    'Repot every 2-3 years into a pot slightly wider than the root ball.',
    'Wipe leaves and avoid overwatering.',
    array['air-purifying', 'office-plant', 'low-maintenance'], true
  ),
  (
    'bamboo-tree', 'Bamboo Tree', 'Dracaena sanderiana', array['Lucky Bamboo'], 'Asparagaceae',
    'A popular indoor plant symbolizing luck, peace, and prosperity with tall green stalks.',
    './Bamboo.jpg',
    'moderate', 7, 10, 'In water, replace with filtered water every 7-10 days. In soil, water weekly.',
    'bright_indirect', 2, 5, 'Bright, indirect sunlight. Avoid direct sun.',
    'Rich, well-draining potting mix (or clean pebbles with filtered water)', 18, 30, 'moderate', 'Thrives in moderate humidity.',
    'Mild liquid fertilizer (2-3 drops in water)', 30, 'Feed monthly during spring and summer.',
    'moderate', 'perennial', 'easy',
    true, true, false,
    true, false, 'Toxic to cats and dogs if ingested.',
    array['Symbolizes luck and peace', 'Easy water or soil growth'],
    '[{"problem":"Yellow stalks","cause":"Direct sun, hard tap water, or excess fertilizer","solution":"Use filtered water and move to indirect light."}]'::jsonb,
    array['Stem cuttings'],
    'Trim overgrown offshoots above a node to shape the stalks.',
    'Refresh vase and stones monthly or repot soil plants every 1-2 years.',
    'Use clean, filtered water and keep away from harsh sunlight.',
    array['feng-shui', 'water-grown', 'desk-plant'], true
  ),
  (
    'shami-plant', 'Shami Plant', 'Prosopis cineraria', array['Khejri', 'Ghaf'], 'Fabaceae',
    'A sacred and hardy plant valued for spiritual importance and resilience in dry, sunny climates.',
    './Shami.jpg',
    'low', 5, 7, 'Water once a week (2-3 times in peak summer); allow soil to dry between waterings.',
    'full_sun', 6, 8, 'Needs full direct sunlight for healthy growth.',
    'Sandy or loamy, well-draining soil', 25, 40, 'low', 'Thrives in warm climates and low humidity.',
    'Organic compost', 60, 'Feed every 2 months with organic compost.',
    'moderate', 'perennial', 'easy',
    true, false, true,
    false, false, 'Generally considered safe; avoid thorns while handling.',
    array['Drought-hardy', 'Spiritual significance', 'Outdoor balcony friendly'],
    '[{"problem":"Root rot","cause":"Overwatering or heavy soil","solution":"Reduce watering and switch to sandy well-draining mix."}]'::jsonb,
    array['Seeds', 'Stem cuttings'],
    'Lightly prune dry twigs to keep a tidy canopy.',
    'Repot into a larger deep container as the taproot develops.',
    'Place in sunny outdoor area and avoid excess watering.',
    array['sacred', 'drought-tolerant', 'outdoor'], true
  ),
  (
    'rose', 'Rose', 'Rosa spp.', array['Garden Rose'], 'Rosaceae',
    'A classic flowering plant known for its beautiful blooms and pleasant fragrance.',
    './Rose.jpg',
    'moderate', 2, 4, 'Water deeply 2-3 times a week in the morning; avoid wetting foliage.',
    'full_sun', 5, 8, 'Needs at least 5-6 hours of direct sunlight daily for abundant blooms.',
    'Rich, well-draining soil with organic compost', 20, 30, 'moderate', 'Needs good airflow to prevent fungal spots.',
    'High-phosphorus rose fertilizer (10-18-10)', 21, 'Feed every 2-4 weeks from spring to late summer.',
    'moderate', 'perennial', 'moderate',
    false, false, true,
    false, false, 'Non-toxic to pets; watch for thorns.',
    array['Fragrant blooms', 'Classic garden centerpiece'],
    '[{"problem":"Black spot or aphids","cause":"Poor airflow or overhead watering","solution":"Water at soil base, remove affected leaves, spray neem oil."}]'::jsonb,
    array['Stem cuttings', 'Grafting'],
    'Prune deadhead spent blooms and shape branches during cool season.',
    'Refresh top compost seasonally and repot container roses every 2 years.',
    'Prune regularly to encourage new blooms and healthy growth.',
    array['flowering', 'fragrant', 'balcony'], true
  ),
  (
    'jasmine', 'Jasmine', 'Jasminum spp.', array['Mogra', 'Chameli'], 'Oleaceae',
    'A fragrant flowering plant known for its white blooms and soothing aroma.',
    './Jasmine.jpg',
    'moderate', 2, 3, 'Water 2-3 times a week (daily in peak summer) to keep soil evenly moist.',
    'full_sun', 4, 6, 'Needs 4-6 hours of direct sunlight daily for maximum flowering.',
    'Well-draining, fertile soil with compost', 20, 32, 'moderate', 'Prefers moderate humidity and morning light.',
    'High-phosphorus bloom booster (10-30-20)', 21, 'Feed every 3-4 weeks during growing and flowering season.',
    'fast', 'perennial', 'moderate',
    false, false, true,
    false, false, 'True Jasminum species are generally non-toxic to pets.',
    array['Soothing fragrance', 'Attracts pollinators', 'Cultural uses'],
    '[{"problem":"Bud drop or aphids","cause":"Moisture stress or pests","solution":"Maintain even watering and spray diluted neem oil weekly."}]'::jsonb,
    array['Stem cuttings', 'Layering'],
    'Prune lightly right after flowering cycles finish to encourage new shoots.',
    'Repot every 2 years in spring with fresh fertile compost mix.',
    'Prune after flowering to maintain shape and promote new growth.',
    array['flowering', 'fragrant', 'climber'], true
  ),
  (
    'hibiscus', 'Hibiscus', 'Hibiscus rosa-sinensis', array['China Rose', 'Gudhal'], 'Malvaceae',
    'A tropical flowering plant with large, bright blooms that add vibrant color to balconies and gardens.',
    './Hibiscus.jpg',
    'high', 1, 3, 'Water 3-4 times a week (daily in hot summers); keep moist, not waterlogged.',
    'full_sun', 5, 6, 'Needs 5-6 hours of direct sunlight daily for vibrant blooms.',
    'Rich, well-draining soil with organic compost', 20, 35, 'high', 'Enjoys moderate to high humidity.',
    'High-potassium bloom booster (10-30-20)', 14, 'Feed every 2 weeks during blooming season.',
    'fast', 'perennial', 'moderate',
    false, false, true,
    false, false, 'Hibiscus rosa-sinensis is non-toxic to pets.',
    array['Large vibrant blooms', 'Attracts pollinators', 'Traditional uses'],
    '[{"problem":"Yellow leaves or no blooms","cause":"Overwatering or lack of sunlight","solution":"Ensure drainage and move to full sun."}]'::jsonb,
    array['Stem cuttings'],
    'Prune in early spring to encourage branching and heavier flowering.',
    'Repot every 1-2 years when roots circle the container.',
    'Prune regularly to encourage more flowers and healthy growth.',
    array['flowering', 'tropical', 'balcony'], true
  ),
  (
    'marigold', 'Marigold', 'Tagetes spp.', array['Genda'], 'Asteraceae',
    'A cheerful flowering plant with golden-orange blooms known for beauty and pest-repelling properties.',
    './Marigold.jpg',
    'moderate', 2, 3, 'Water 2-3 times a week at the base; avoid overhead watering.',
    'full_sun', 5, 6, 'Needs full sunlight for 5-6 hours daily.',
    'Well-draining, fertile soil with compost', 20, 35, 'moderate', 'Prefers moderate humidity and airflow.',
    'Balanced flower fertilizer (5-10-10)', 28, 'Feed every 3-4 weeks; avoid excess nitrogen.',
    'fast', 'annual', 'easy',
    false, false, true,
    false, false, 'Generally safe; mild skin irritation possible in sensitive individuals.',
    array['Repels garden pests', 'Bright festival blooms', 'Great companion plant'],
    '[{"problem":"Powdery mildew or wilt","cause":"Overhead watering or crowding","solution":"Water at soil base and space plants for airflow."}]'::jsonb,
    array['Seeds'],
    'Deadhead spent dried blooms regularly to trigger continuous flowering.',
    'Grow directly in fresh potting mix each season.',
    'Remove dried flowers regularly to promote new blooms.',
    array['flowering', 'companion-plant', 'pest-repellent'], true
  ),
  -- Sample records covering Vegetable, Fruit, and Culinary Herb categories for testing
  (
    'tomato', 'Tomato', 'Solanum lycopersicum', array['Cherry Tomato', 'Garden Tomato'], 'Solanaceae',
    'Sample test record: a productive fruiting vegetable ideal for sunny balcony pots and terrace grow bags.',
    null,
    'high', 1, 2, 'Water deeply and consistently at the base to prevent blossom end rot.',
    'full_sun', 6, 8, 'Requires 6-8 hours of direct sunlight daily.',
    'Rich, loamy soil with compost and good drainage', 18, 32, 'moderate', 'Ensure good air circulation between branches.',
    'Organic compost and tomato fertilizer (balanced with calcium)', 14, 'Feed every 2 weeks once flowering begins.',
    'fast', 'annual', 'moderate',
    false, false, true,
    true, false, 'Green stems and leaves are toxic to pets; ripe fruit is safe for humans.',
    array['Homegrown edible harvests', 'Great for terrace grow bags'],
    '[{"problem":"Blossom end rot","cause":"Irregular watering or calcium deficiency","solution":"Maintain steady moisture and add calcium-rich compost."}]'::jsonb,
    array['Seeds', 'Side-shoot cuttings'],
    'Remove lower yellowing leaves and stake tall stems for airflow.',
    'Transplant seedlings deeply into 12-inch+ pots or grow bags.',
    'Support stems with a trellis or stake early in growth.',
    array['sample-seed', 'vegetable', 'edible', 'terrace'], true
  ),
  (
    'lemon', 'Lemon Tree', 'Citrus limon', array['Nimbu', 'Dwarf Lemon'], 'Rutaceae',
    'Sample test record: a fragrant dwarf citrus plant suitable for sunny terraces and large patio containers.',
    null,
    'moderate', 2, 4, 'Water deeply when top 2 inches of soil feel dry; do not let roots sit soggy.',
    'full_sun', 6, 8, 'Full direct sunlight is essential for flowers and fruit set.',
    'Slightly acidic, well-draining sandy loam', 16, 35, 'moderate', 'Tolerates warm climates well.',
    'Citrus-specific fertilizer rich in nitrogen and micronutrients', 30, 'Feed monthly during active growth.',
    'moderate', 'perennial', 'moderate',
    false, false, true,
    true, false, 'Peels, leaves, and seeds contain oils irritating to pets.',
    array['Homegrown citrus fruit', 'Fragrant white blossoms'],
    '[{"problem":"Yellow leaves with green veins","cause":"Iron deficiency or poor drainage","solution":"Improve drainage and apply chelated iron."}]'::jsonb,
    array['Grafting', 'Air layering', 'Seeds'],
    'Prune crossing or dead branches lightly after fruiting.',
    'Repot every 2-3 years into progressively larger breathable containers.',
    'Place in the sunniest spot on your terrace or balcony.',
    array['sample-seed', 'fruit', 'citrus', 'terrace'], true
  ),
  (
    'mint', 'Mint', 'Mentha spicata', array['Pudina', 'Spearmint'], 'Lamiaceae',
    'Sample test record: a fast-spreading culinary and medicinal herb ideal for kitchen windowsills and balconies.',
    null,
    'high', 1, 2, 'Keep soil evenly moist; mint wilts quickly when dry.',
    'partial_sun', 3, 5, 'Thrives in morning sun with light afternoon shade.',
    'Moist, rich, well-draining potting mix', 15, 30, 'moderate', 'Enjoys moderate humidity.',
    'Organic compost or diluted liquid seaweed', 30, 'Feed lightly once a month during active growth.',
    'fast', 'perennial', 'easy',
    false, true, true,
    false, false, 'Culinary mint (Mentha spicata) is safe for humans; keep large amounts away from pets.',
    array['Fresh culinary leaves', 'Soothing herbal tea'],
    '[{"problem":"Rust or powdery mildew","cause":"Wet crowded foliage","solution":"Water at soil base and trim dense stems for airflow."}]'::jsonb,
    array['Stem cuttings in water', 'Root division'],
    'Harvest top stems frequently to keep growth lush and prevent flowering.',
    'Grow in its own container since roots spread aggressively.',
    'Always plant mint in a separate pot to prevent crowding other plants.',
    array['sample-seed', 'herb', 'edible', 'culinary'], true
  )
on conflict (slug) do nothing;

-- -----------------------------------------------------------------------------
-- 9. SEED DATA — MULTI-CATEGORY MAPPINGS
-- Uses ON CONFLICT DO NOTHING (without a single target) so re-running never
-- overwrites an existing mapping OR throws a violation if a plant's primary
-- category was later reassigned to a different category.
-- -----------------------------------------------------------------------------

with mapping_data (plant_slug, category_slug, is_primary) as (
  values
    -- Monstera
    ('monstera', 'indoor-decorative-plants', true),
    ('monstera', 'household-plants', false),
    ('monstera', 'ornamental-plants', false),
    -- Pothos
    ('pothos', 'household-plants', true),
    ('pothos', 'indoor-decorative-plants', false),
    ('pothos', 'balcony-terrace-plants', false),
    -- Jade Plant
    ('jade-plant', 'succulents-cacti', true),
    ('jade-plant', 'indoor-decorative-plants', false),
    ('jade-plant', 'household-plants', false),
    -- Prayer Plant
    ('prayer-plant', 'indoor-decorative-plants', true),
    ('prayer-plant', 'ornamental-plants', false),
    -- Spider Plant
    ('spider-plant', 'household-plants', true),
    ('spider-plant', 'indoor-decorative-plants', false),
    ('spider-plant', 'balcony-terrace-plants', false),
    -- Areca Palm
    ('areca-palm', 'indoor-decorative-plants', true),
    ('areca-palm', 'ornamental-plants', false),
    ('areca-palm', 'balcony-terrace-plants', false),
    -- Rubber Plant
    ('rubber-plant', 'indoor-decorative-plants', true),
    ('rubber-plant', 'household-plants', false),
    ('rubber-plant', 'ornamental-plants', false),
    -- Boston Fern
    ('boston-fern', 'indoor-decorative-plants', true),
    ('boston-fern', 'household-plants', false),
    ('boston-fern', 'balcony-terrace-plants', false),
    -- Croton
    ('croton', 'ornamental-plants', true),
    ('croton', 'indoor-decorative-plants', false),
    ('croton', 'balcony-terrace-plants', false),
    -- Oyster Plant
    ('oyster-plant', 'ornamental-plants', true),
    ('oyster-plant', 'balcony-terrace-plants', false),
    ('oyster-plant', 'household-plants', false),
    -- Cactus
    ('cactus', 'succulents-cacti', true),
    ('cactus', 'indoor-decorative-plants', false),
    ('cactus', 'balcony-terrace-plants', false),
    -- Aloe Vera
    ('aloe-vera', 'succulents-cacti', true),
    ('aloe-vera', 'medicinal-plants', false),
    ('aloe-vera', 'household-plants', false),
    ('aloe-vera', 'balcony-terrace-plants', false),
    -- Snake Plant
    ('snake-plant', 'household-plants', true),
    ('snake-plant', 'indoor-decorative-plants', false),
    ('snake-plant', 'succulents-cacti', false),
    -- Tulsi
    ('tulsi', 'medicinal-plants', true),
    ('tulsi', 'herbs', false),
    ('tulsi', 'balcony-terrace-plants', false),
    -- Dragon Plant
    ('dragon-plant', 'indoor-decorative-plants', true),
    ('dragon-plant', 'ornamental-plants', false),
    ('dragon-plant', 'household-plants', false),
    -- Bamboo Tree
    ('bamboo-tree', 'indoor-decorative-plants', true),
    ('bamboo-tree', 'household-plants', false),
    ('bamboo-tree', 'ornamental-plants', false),
    -- Shami Plant
    ('shami-plant', 'balcony-terrace-plants', true),
    ('shami-plant', 'ornamental-plants', false),
    ('shami-plant', 'medicinal-plants', false),
    -- Rose
    ('rose', 'flowering-plants', true),
    ('rose', 'balcony-terrace-plants', false),
    ('rose', 'ornamental-plants', false),
    -- Jasmine
    ('jasmine', 'flowering-plants', true),
    ('jasmine', 'balcony-terrace-plants', false),
    ('jasmine', 'ornamental-plants', false),
    -- Hibiscus
    ('hibiscus', 'flowering-plants', true),
    ('hibiscus', 'balcony-terrace-plants', false),
    ('hibiscus', 'medicinal-plants', false),
    -- Marigold
    ('marigold', 'flowering-plants', true),
    ('marigold', 'balcony-terrace-plants', false),
    ('marigold', 'ornamental-plants', false),
    -- Sample Vegetable, Fruit, Herb records
    ('tomato', 'vegetable-plants', true),
    ('tomato', 'balcony-terrace-plants', false),
    ('lemon', 'fruit-plants', true),
    ('lemon', 'balcony-terrace-plants', false),
    ('mint', 'herbs', true),
    ('mint', 'medicinal-plants', false),
    ('mint', 'balcony-terrace-plants', false)
)
insert into public.plant_categories_mapping (plant_id, category_id, is_primary)
select p.id, c.id, m.is_primary
from mapping_data m
join public.plants p on p.slug = m.plant_slug
join public.plant_categories c on c.slug = m.category_slug
on conflict do nothing;

-- -----------------------------------------------------------------------------
-- 10. SEED DATA — INITIAL CARE GUIDES (General + Sample Species Guides)
-- -----------------------------------------------------------------------------

insert into public.care_guides (
  plant_id, guide_type, season, environment, title, summary, content, tips, sort_order, is_published
)
select
  null, 'general', 'all', 'indoor',
  'Beginner''s Guide to Indoor Plants',
  'Essential habits for starting your indoor plant journey successfully.',
  'Starting your plant journey? Focus on easy-care plants, match light conditions, avoid overwatering, ensure drainage holes, and give plants time to adjust.',
  array[
    'Begin with easy-care plants like Pothos, Snake Plant, or Spider Plant',
    'Learn the difference between direct, indirect, and low light',
    'More plants die from overwatering than underwatering',
    'Always use pots with drainage holes',
    'Be patient as plants adapt to new environments'
  ],
  1, true
where not exists (
  select 1 from public.care_guides
  where plant_id is null and title = 'Beginner''s Guide to Indoor Plants'
);

insert into public.care_guides (
  plant_id, guide_type, season, environment, title, summary, content, tips, sort_order, is_published
)
select
  null, 'watering', 'all', 'all',
  'Watering Tips',
  'How to check moisture and water plants thoroughly without causing root rot.',
  'Always check soil moisture before watering and adjust frequency by season, pot size, and humidity.',
  array[
    'Check top 1-2 inches of soil before watering',
    'Water thoroughly until excess drains from the bottom',
    'Use room-temperature water',
    'Adjust frequency based on season and humidity',
    'Consider bottom watering for sensitive plants'
  ],
  2, true
where not exists (
  select 1 from public.care_guides
  where plant_id is null and title = 'Watering Tips'
);

insert into public.care_guides (
  plant_id, guide_type, season, environment, title, summary, content, tips, sort_order, is_published
)
select
  p.id, 'general', 'all', 'indoor',
  'Monstera Complete Care Overview',
  'Balanced weekly watering, bright indirect light, and moss pole support for healthy split leaves.',
  'Place Monstera near an east- or west-facing window with filtered light, allow the top 1-2 inches of soil to dry before watering, and wipe leaves regularly to maximize photosynthesis.',
  array[
    'Use a chunky aroid soil mix with peat/coco coir and perlite',
    'Provide a moss pole early to encourage larger fenestrated leaves',
    'Skip fertilizer during cool dormant months'
  ],
  1, true
from public.plants p
where p.slug = 'monstera'
  and not exists (
    select 1 from public.care_guides g
    where g.plant_id = p.id and g.title = 'Monstera Complete Care Overview'
  );

commit;
