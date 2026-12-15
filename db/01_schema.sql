-- ============ Roles and profiles ============
create type public.app_role as enum ('admin', 'moderator', 'user');

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text,
  display_name text,
  avatar_url text,
  home_state text not null default 'SP',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.user_roles (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users(id) on delete cascade not null,
  role public.app_role not null,
  unique (user_id, role)
);

create or replace function public.has_role(_user_id uuid, _role public.app_role)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.user_roles where user_id = _user_id and role = _role)
$$;

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, email, display_name, avatar_url)
  values (
    new.id,
    new.email,
    coalesce(new.raw_user_meta_data ->> 'full_name', new.raw_user_meta_data ->> 'name', split_part(coalesce(new.email, ''), '@', 1)),
    new.raw_user_meta_data ->> 'avatar_url'
  )
  on conflict (id) do nothing;
  return new;
end $$;
revoke execute on function public.handle_new_user() from public, anon, authenticated;

create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

create or replace function public.touch_updated_at()
returns trigger language plpgsql set search_path = public as $$
begin new.updated_at = now(); return new; end $$;

-- ============ Reference data ============
create table public.currencies (
  code text primary key,
  name text not null,
  symbol text not null,
  decimals integer not null default 2
);

create table public.countries (
  code text primary key,
  name text not null,
  flag text not null,
  currency_code text not null references public.currencies(code),
  local_tax_note text,
  is_destination boolean not null default false,
  sort_order integer not null default 100
);
create index countries_currency_idx on public.countries (currency_code);

create table public.exchange_rates (
  id uuid primary key default gen_random_uuid(),
  currency_code text not null references public.currencies(code) on delete cascade,
  rate_to_brl numeric not null,
  reference_date date not null,
  source text not null,
  fetched_at timestamptz not null default now(),
  unique (currency_code, reference_date)
);
create index exchange_rates_latest_idx on public.exchange_rates (currency_code, reference_date desc);

create table public.brands (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  name text not null,
  logo_url text,
  created_at timestamptz not null default now()
);

create table public.product_categories (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  name text not null,
  description text,
  icon text,
  sort_order integer not null default 100,
  parent_id uuid references public.product_categories(id) on delete set null
);
create index product_categories_parent_idx on public.product_categories (parent_id);

create table public.data_sources (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  name text not null,
  kind text not null default 'api' check (kind in ('api', 'feed', 'affiliate', 'manual', 'demo', 'exchange_rates')),
  status text not null default 'not_configured' check (status in ('active', 'not_configured', 'paused', 'error')),
  description text,
  last_run_at timestamptz,
  last_error text,
  created_at timestamptz not null default now()
);

create table public.products (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  name text not null,
  brand_id uuid not null references public.brands(id) on delete restrict,
  category_id uuid not null references public.product_categories(id) on delete restrict,
  product_type text not null default 'eletronico',
  model text,
  model_code text,
  gtin text,
  description text,
  specs jsonb not null default '{}'::jsonb,
  release_date date,
  popularity integer not null default 0,
  image_url text,
  image_is_illustrative boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index products_brand_idx on public.products (brand_id);
create index products_category_idx on public.products (category_id);
create index products_popularity_idx on public.products (popularity desc);
create trigger products_touch before update on public.products for each row execute function public.touch_updated_at();

create table public.product_images (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete cascade,
  url text not null,
  alt text,
  is_illustrative boolean not null default true,
  sort_order integer not null default 0
);
create index product_images_product_idx on public.product_images (product_id, sort_order);

create table public.product_variants (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete cascade,
  name text not null,
  storage text,
  memory text,
  color text,
  region text,
  voltage text,
  sku text,
  gtin text,
  is_default boolean not null default false,
  created_at timestamptz not null default now()
);
create index product_variants_product_idx on public.product_variants (product_id, is_default desc);

create table public.stores (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  name text not null,
  country_code text not null references public.countries(code),
  currency_code text not null references public.currencies(code),
  url text not null,
  search_url_template text,
  logo_url text,
  description text,
  categories text[] not null default '{}',
  integration_status text not null default 'not_configured' check (integration_status in ('active', 'not_configured', 'paused', 'error')),
  data_source_id uuid references public.data_sources(id) on delete set null,
  last_updated_at timestamptz,
  created_at timestamptz not null default now()
);
create index stores_country_idx on public.stores (country_code);
create index stores_currency_idx on public.stores (currency_code);
create index stores_data_source_idx on public.stores (data_source_id);

create table public.store_products (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  variant_id uuid not null references public.product_variants(id) on delete cascade,
  url text,
  price numeric not null check (price >= 0),
  currency_code text not null references public.currencies(code),
  shipping_cost numeric,
  availability text not null default 'unknown' check (availability in ('in_stock', 'out_of_stock', 'preorder', 'unknown')),
  is_demo boolean not null default false,
  is_sponsored boolean not null default false,
  data_source_id uuid references public.data_sources(id) on delete set null,
  fetched_at timestamptz not null default now(),
  price_brl numeric,
  landed_remessa_brl numeric,
  landed_bagagem_brl numeric,
  computed_at timestamptz,
  unique (store_id, variant_id)
);
create index store_products_variant_idx on public.store_products (variant_id, price_brl);
create index store_products_currency_idx on public.store_products (currency_code);
create index store_products_source_idx on public.store_products (data_source_id);

create table public.price_history (
  id uuid primary key default gen_random_uuid(),
  store_product_id uuid not null references public.store_products(id) on delete cascade,
  price numeric not null,
  currency_code text not null references public.currencies(code),
  price_brl numeric,
  is_demo boolean not null default false,
  recorded_at timestamptz not null default now()
);
create index price_history_sp_idx on public.price_history (store_product_id, recorded_at desc);
create index price_history_currency_idx on public.price_history (currency_code);

-- Converts every offer to BRL with the latest stored rate and records each price change.
create or replace function public.store_products_before_write()
returns trigger language plpgsql set search_path = public as $$
declare _rate numeric;
begin
  select rate_to_brl into _rate from public.exchange_rates
    where currency_code = new.currency_code order by reference_date desc limit 1;
  if _rate is not null then new.price_brl = round(new.price * _rate, 2); end if;
  if tg_op = 'UPDATE' and (new.price is distinct from old.price or new.currency_code is distinct from old.currency_code) then
    new.landed_remessa_brl = null; new.landed_bagagem_brl = null; new.computed_at = null;
  end if;
  return new;
end $$;
create trigger store_products_before_write before insert or update of price, currency_code on public.store_products
  for each row execute function public.store_products_before_write();

create or replace function public.store_products_record_history()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' or new.price is distinct from old.price or new.currency_code is distinct from old.currency_code then
    insert into public.price_history (store_product_id, price, currency_code, price_brl, is_demo, recorded_at)
    values (new.id, new.price, new.currency_code, new.price_brl, new.is_demo, new.fetched_at);
  end if;
  return new;
end $$;
revoke execute on function public.store_products_record_history() from public, anon, authenticated;
create trigger store_products_record_history after insert or update of price, currency_code on public.store_products
  for each row execute function public.store_products_record_history();

create table public.import_tax_rules (
  id uuid primary key default gen_random_uuid(),
  code text not null,
  modality text not null check (modality in ('remessa', 'bagagem', 'pagamento')),
  name text not null,
  description text,
  value numeric not null,
  unit text not null check (unit in ('percent', 'usd', 'brl', 'flag')),
  state_code text,
  product_type text,
  reference_date date not null,
  source_name text,
  source_url text,
  is_estimate boolean not null default true,
  is_active boolean not null default true,
  updated_at timestamptz not null default now()
);
create unique index import_tax_rules_key on public.import_tax_rules (code, coalesce(state_code, ''), coalesce(product_type, ''));
create trigger import_tax_rules_touch before update on public.import_tax_rules for each row execute function public.touch_updated_at();

create table public.shipping_estimates (
  id uuid primary key default gen_random_uuid(),
  origin_country_code text not null references public.countries(code) on delete cascade,
  method text not null check (method in ('expresso', 'economico')),
  cost_usd numeric not null,
  days_min integer,
  days_max integer,
  is_estimate boolean not null default true,
  is_demo boolean not null default false,
  reference_date date not null default current_date,
  unique (origin_country_code, method)
);

create table public.price_update_logs (
  id uuid primary key default gen_random_uuid(),
  data_source_id uuid references public.data_sources(id) on delete set null,
  job text not null,
  status text not null check (status in ('success', 'error', 'skipped')),
  message text,
  items_updated integer not null default 0,
  started_at timestamptz not null default now(),
  finished_at timestamptz
);
create index price_update_logs_started_idx on public.price_update_logs (started_at desc);
create index price_update_logs_source_idx on public.price_update_logs (data_source_id);

-- ============ User data ============
create table public.favorites (
  user_id uuid not null references public.profiles(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, product_id)
);
create index favorites_product_idx on public.favorites (product_id);

create table public.price_alerts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  target_price_brl numeric not null check (target_price_brl > 0),
  is_active boolean not null default true,
  last_triggered_at timestamptz,
  last_triggered_price_brl numeric,
  created_at timestamptz not null default now()
);
create index price_alerts_user_idx on public.price_alerts (user_id, created_at desc);
create index price_alerts_product_idx on public.price_alerts (product_id);

create table public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  title text not null,
  body text,
  link text,
  read_at timestamptz,
  created_at timestamptz not null default now()
);
create index notifications_user_idx on public.notifications (user_id, created_at desc);

create table public.product_reviews (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  rating integer not null check (rating between 1 and 5),
  comment text check (comment is null or char_length(comment) <= 2000),
  created_at timestamptz not null default now(),
  unique (product_id, user_id)
);
create index product_reviews_user_idx on public.product_reviews (user_id);

create table public.price_reports (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  store_product_id uuid not null references public.store_products(id) on delete cascade,
  reason text not null check (char_length(reason) between 3 and 1000),
  status text not null default 'open' check (status in ('open', 'resolved', 'dismissed')),
  created_at timestamptz not null default now(),
  resolved_at timestamptz
);
create index price_reports_user_idx on public.price_reports (user_id);
create index price_reports_sp_idx on public.price_reports (store_product_id);
create index price_reports_status_idx on public.price_reports (status, created_at desc);

create table public.contact_messages (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 120),
  email text not null check (char_length(email) between 3 and 255),
  subject text not null check (char_length(subject) between 1 and 200),
  message text not null check (char_length(message) between 1 and 4000),
  handled boolean not null default false,
  created_at timestamptz not null default now()
);
create index contact_messages_created_idx on public.contact_messages (created_at desc);

-- ============ Grants ============
grant select on public.currencies, public.countries, public.exchange_rates, public.brands, public.product_categories,
  public.data_sources, public.products, public.product_images, public.product_variants, public.stores,
  public.store_products, public.price_history, public.import_tax_rules, public.shipping_estimates, public.product_reviews
  to anon, authenticated;
grant insert, update, delete on public.currencies, public.countries, public.exchange_rates, public.brands, public.product_categories,
  public.data_sources, public.products, public.product_images, public.product_variants, public.stores,
  public.store_products, public.price_history, public.import_tax_rules, public.shipping_estimates, public.product_reviews
  to authenticated;
grant select, insert, update, delete on public.profiles, public.user_roles, public.favorites, public.price_alerts,
  public.notifications, public.price_reports, public.price_update_logs, public.contact_messages to authenticated;
grant insert on public.contact_messages to anon;
grant all on public.currencies, public.countries, public.exchange_rates, public.brands, public.product_categories,
  public.data_sources, public.products, public.product_images, public.product_variants, public.stores,
  public.store_products, public.price_history, public.import_tax_rules, public.shipping_estimates, public.product_reviews,
  public.profiles, public.user_roles, public.favorites, public.price_alerts, public.notifications, public.price_reports,
  public.price_update_logs, public.contact_messages to service_role;

-- ============ Row level security ============
-- Catalog tables: everyone reads, only admins write.
do $$
declare t text;
begin
  foreach t in array array['currencies','countries','exchange_rates','brands','product_categories','data_sources','products',
    'product_images','product_variants','stores','store_products','price_history','import_tax_rules','shipping_estimates'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy "Visitors can read" on public.%I for select to anon using (true)', t);
    execute format('create policy "Signed-in users can read" on public.%I for select to authenticated using (true)', t);
    execute format('create policy "Admins can insert" on public.%I for insert to authenticated with check ((select public.has_role((select auth.uid()), ''admin'')))', t);
    execute format('create policy "Admins can update" on public.%I for update to authenticated using ((select public.has_role((select auth.uid()), ''admin''))) with check ((select public.has_role((select auth.uid()), ''admin'')))', t);
    execute format('create policy "Admins can delete" on public.%I for delete to authenticated using ((select public.has_role((select auth.uid()), ''admin'')))', t);
  end loop;
end $$;

alter table public.profiles enable row level security;
create policy "Own profile or admin can read" on public.profiles for select to authenticated
  using (id = (select auth.uid()) or (select public.has_role((select auth.uid()), 'admin')));
create policy "Own profile can be created" on public.profiles for insert to authenticated with check (id = (select auth.uid()));
create policy "Own profile can be updated" on public.profiles for update to authenticated
  using (id = (select auth.uid())) with check (id = (select auth.uid()));

alter table public.user_roles enable row level security;
create policy "Own roles or admin can read" on public.user_roles for select to authenticated
  using (user_id = (select auth.uid()) or (select public.has_role((select auth.uid()), 'admin')));
create policy "Admins can grant roles" on public.user_roles for insert to authenticated
  with check ((select public.has_role((select auth.uid()), 'admin')));
create policy "Admins can revoke roles" on public.user_roles for delete to authenticated
  using ((select public.has_role((select auth.uid()), 'admin')));

alter table public.favorites enable row level security;
create policy "Own favorites read" on public.favorites for select to authenticated using (user_id = (select auth.uid()));
create policy "Own favorites insert" on public.favorites for insert to authenticated with check (user_id = (select auth.uid()));
create policy "Own favorites delete" on public.favorites for delete to authenticated using (user_id = (select auth.uid()));

alter table public.price_alerts enable row level security;
create policy "Own alerts read" on public.price_alerts for select to authenticated using (user_id = (select auth.uid()));
create policy "Own alerts insert" on public.price_alerts for insert to authenticated with check (user_id = (select auth.uid()));
create policy "Own alerts update" on public.price_alerts for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "Own alerts delete" on public.price_alerts for delete to authenticated using (user_id = (select auth.uid()));

alter table public.notifications enable row level security;
create policy "Own notifications read" on public.notifications for select to authenticated using (user_id = (select auth.uid()));
create policy "Own notifications update" on public.notifications for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "Own notifications delete" on public.notifications for delete to authenticated using (user_id = (select auth.uid()));

alter table public.product_reviews enable row level security;
create policy "Visitors can read reviews" on public.product_reviews for select to anon using (true);
create policy "Signed-in users can read reviews" on public.product_reviews for select to authenticated using (true);
create policy "Own review insert" on public.product_reviews for insert to authenticated with check (user_id = (select auth.uid()));
create policy "Own review update" on public.product_reviews for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "Own review or admin delete" on public.product_reviews for delete to authenticated
  using (user_id = (select auth.uid()) or (select public.has_role((select auth.uid()), 'admin')));

alter table public.price_reports enable row level security;
create policy "Own reports or admin read" on public.price_reports for select to authenticated
  using (user_id = (select auth.uid()) or (select public.has_role((select auth.uid()), 'admin')));
create policy "Own report insert" on public.price_reports for insert to authenticated with check (user_id = (select auth.uid()));
create policy "Admins update reports" on public.price_reports for update to authenticated
  using ((select public.has_role((select auth.uid()), 'admin'))) with check ((select public.has_role((select auth.uid()), 'admin')));
create policy "Admins delete reports" on public.price_reports for delete to authenticated
  using ((select public.has_role((select auth.uid()), 'admin')));

alter table public.price_update_logs enable row level security;
create policy "Admins read logs" on public.price_update_logs for select to authenticated
  using ((select public.has_role((select auth.uid()), 'admin')));

alter table public.contact_messages enable row level security;
create policy "Visitors can send a message" on public.contact_messages for insert to anon with check (not handled);
create policy "Signed-in users can send a message" on public.contact_messages for insert to authenticated with check (not handled);
create policy "Admins read messages" on public.contact_messages for select to authenticated
  using ((select public.has_role((select auth.uid()), 'admin')));
create policy "Admins update messages" on public.contact_messages for update to authenticated
  using ((select public.has_role((select auth.uid()), 'admin'))) with check ((select public.has_role((select auth.uid()), 'admin')));
create policy "Admins delete messages" on public.contact_messages for delete to authenticated
  using ((select public.has_role((select auth.uid()), 'admin')));

do $$
begin
  if exists (select 1 from pg_policies where roles && array['public', 'anon']::name[] and concat(qual, ' ', with_check) ~ '(^|[^A-Za-z0-9_.]|public\.)has_role\(') then
    raise exception 'a policy that calls has_role still applies to anon: add to authenticated before this revoke';
  end if;
end $$;
revoke execute on function public.has_role(uuid, public.app_role) from public, anon;
grant execute on function public.has_role(uuid, public.app_role) to authenticated, service_role;

-- ============ Views ============
create view public.price_comparisons with (security_invoker = true) as
select
  sp.id as store_product_id, sp.variant_id, v.product_id, v.name as variant_name,
  s.id as store_id, s.slug as store_slug, s.name as store_name, s.integration_status,
  c.code as country_code, c.name as country_name, c.flag, c.local_tax_note,
  sp.price, sp.currency_code, cur.symbol as currency_symbol, cur.decimals as currency_decimals,
  er.rate_to_brl, er.reference_date as rate_date, er.source as rate_source,
  sp.price_brl, sp.shipping_cost, sp.availability, sp.url, sp.is_demo, sp.is_sponsored, sp.fetched_at,
  sp.landed_remessa_brl, sp.landed_bagagem_brl, sp.computed_at,
  ds.name as source_name
from public.store_products sp
join public.product_variants v on v.id = sp.variant_id
join public.stores s on s.id = sp.store_id
join public.countries c on c.code = s.country_code
join public.currencies cur on cur.code = sp.currency_code
left join public.data_sources ds on ds.id = sp.data_source_id
left join lateral (
  select rate_to_brl, reference_date, source from public.exchange_rates e
  where e.currency_code = sp.currency_code order by e.reference_date desc limit 1
) er on true;

create view public.product_summaries with (security_invoker = true) as
select
  p.id, p.slug, p.name, p.model, p.model_code, p.gtin, p.product_type, p.image_url, p.image_is_illustrative,
  p.popularity, p.release_date, p.created_at,
  b.id as brand_id, b.name as brand_name, b.slug as brand_slug,
  c.id as category_id, c.name as category_name, c.slug as category_slug,
  dv.id as default_variant_id, dv.name as default_variant_name,
  coalesce(o.offers_count, 0) as offers_count, coalesce(o.countries_count, 0) as countries_count,
  o.min_price_brl, o.br_min_brl, o.intl_min_price_brl, o.intl_min_remessa_brl, o.intl_min_bagagem_brl,
  o.best_country_code, coalesce(o.has_demo, false) as has_demo, coalesce(o.in_stock, false) as in_stock, o.last_fetched_at,
  case when o.br_min_brl > 0 and o.intl_min_remessa_brl is not null
    then round((o.br_min_brl - o.intl_min_remessa_brl) / o.br_min_brl * 100, 1) end as savings_remessa_pct,
  case when o.br_min_brl > 0 and o.intl_min_bagagem_brl is not null
    then round((o.br_min_brl - o.intl_min_bagagem_brl) / o.br_min_brl * 100, 1) end as savings_bagagem_pct,
  r.rating_avg, coalesce(r.rating_count, 0) as rating_count
from public.products p
join public.brands b on b.id = p.brand_id
join public.product_categories c on c.id = p.category_id
left join lateral (
  select v.id, v.name from public.product_variants v where v.product_id = p.id
  order by v.is_default desc, v.created_at limit 1
) dv on true
left join lateral (
  select
    count(*) as offers_count,
    count(distinct s.country_code) as countries_count,
    min(sp.price_brl) filter (where sp.availability <> 'out_of_stock') as min_price_brl,
    min(sp.price_brl) filter (where sp.availability <> 'out_of_stock' and s.country_code = 'BR') as br_min_brl,
    min(sp.price_brl) filter (where sp.availability <> 'out_of_stock' and s.country_code <> 'BR') as intl_min_price_brl,
    min(sp.landed_remessa_brl) filter (where sp.availability <> 'out_of_stock' and s.country_code <> 'BR') as intl_min_remessa_brl,
    min(sp.landed_bagagem_brl) filter (where sp.availability <> 'out_of_stock' and s.country_code <> 'BR') as intl_min_bagagem_brl,
    (array_agg(s.country_code order by sp.price_brl) filter (where sp.availability <> 'out_of_stock' and sp.price_brl is not null))[1] as best_country_code,
    bool_or(sp.is_demo) as has_demo,
    bool_or(sp.availability = 'in_stock') as in_stock,
    max(sp.fetched_at) as last_fetched_at
  from public.store_products sp
  join public.stores s on s.id = sp.store_id
  where sp.variant_id = dv.id and not sp.is_sponsored
) o on true
left join lateral (
  select round(avg(pr.rating), 1) as rating_avg, count(*) as rating_count
  from public.product_reviews pr where pr.product_id = p.id
) r on true;

-- Price drops come only from stored history: the latest record compared with the one before it.
create view public.price_drops with (security_invoker = true) as
select h.store_product_id, pc.product_id, pc.store_name, pc.country_code, pc.flag, pc.is_demo,
  h.price_brl as current_brl, h.prev_brl, h.recorded_at,
  round((h.prev_brl - h.price_brl) / h.prev_brl * 100, 1) as drop_pct
from (
  select store_product_id, price_brl, recorded_at,
    lag(price_brl) over (partition by store_product_id order by recorded_at) as prev_brl,
    row_number() over (partition by store_product_id order by recorded_at desc) as rn
  from public.price_history
) h
join public.price_comparisons pc on pc.store_product_id = h.store_product_id
where h.rn = 1 and h.prev_brl > h.price_brl;

grant select on public.price_comparisons, public.product_summaries, public.price_drops to anon, authenticated, service_role;

-- ============ Search ============
create or replace function public.search_products(
  _q text default '', _category text default null, _brand text default null, _country text default null,
  _store text default null, _min numeric default null, _max numeric default null, _in_stock boolean default false,
  _new boolean default false, _savings boolean default false, _sort text default 'popular',
  _limit integer default 24, _offset integer default 0
) returns jsonb language sql stable security invoker set search_path = public as $$
  with tokens as (
    select tok from regexp_split_to_table(lower(trim(coalesce(_q, ''))), '\s+') as tok where tok <> ''
  ),
  f as (
    select s.* from public.product_summaries s
    where (
        not exists (
          select 1 from tokens t
          where position(t.tok in lower(s.name || ' ' || s.brand_name || ' ' || coalesce(s.model, '') || ' ' ||
            coalesce(s.model_code, '') || ' ' || coalesce(s.gtin, '') || ' ' || s.category_name)) = 0
        )
        or (
          char_length(regexp_replace(lower(coalesce(_q, '')), '[^a-z0-9]', '', 'g')) >= 3
          and position(regexp_replace(lower(_q), '[^a-z0-9]', '', 'g') in regexp_replace(lower(s.name), '[^a-z0-9]', '', 'g')) > 0
        )
      )
      and (_category is null or s.category_slug = _category)
      and (_brand is null or s.brand_slug = _brand)
      and (_country is null or exists (
        select 1 from public.store_products sp join public.stores st on st.id = sp.store_id
        where sp.variant_id = s.default_variant_id and st.country_code = _country))
      and (_store is null or exists (
        select 1 from public.store_products sp join public.stores st on st.id = sp.store_id
        where sp.variant_id = s.default_variant_id and st.slug = _store))
      and (_min is null or s.min_price_brl >= _min)
      and (_max is null or s.min_price_brl <= _max)
      and (not coalesce(_in_stock, false) or s.in_stock)
      and (not coalesce(_new, false) or s.release_date >= (current_date - interval '12 months'))
      and (not coalesce(_savings, false) or greatest(s.savings_remessa_pct, s.savings_bagagem_pct) > 0)
  )
  select jsonb_build_object(
    'total', (select count(*) from f),
    'items', coalesce((
      select jsonb_agg(to_jsonb(x)) from (
        select * from f order by
          case when _sort = 'price_asc' then min_price_brl end asc nulls last,
          case when _sort = 'price_desc' then min_price_brl end desc nulls last,
          case when _sort = 'newest' then release_date end desc nulls last,
          case when _sort = 'savings' then greatest(savings_remessa_pct, savings_bagagem_pct) end desc nulls last,
          case when _sort = 'rating' then rating_avg end desc nulls last,
          popularity desc, id
        limit least(greatest(coalesce(_limit, 24), 1), 60) offset greatest(coalesce(_offset, 0), 0)
      ) x
    ), '[]'::jsonb)
  )
$$;
grant execute on function public.search_products(text, text, text, text, text, numeric, numeric, boolean, boolean, boolean, text, integer, integer) to anon, authenticated, service_role;

-- ============ Price alerts ============
create or replace function public.check_price_alerts()
returns integer language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  with hit as (
    select a.id, a.user_id, a.target_price_brl, s.name, s.slug, s.min_price_brl, s.has_demo
    from public.price_alerts a
    join public.product_summaries s on s.id = a.product_id
    where a.is_active and s.min_price_brl is not null and s.min_price_brl <= a.target_price_brl
      and a.last_triggered_price_brl is distinct from s.min_price_brl
  ), ins as (
    insert into public.notifications (user_id, title, body, link)
    select user_id, 'Alerta de preço: ' || name,
      'O menor preço registrado (R$ ' || to_char(min_price_brl, 'FM999G999G990D00') || ') está no seu alvo de R$ ' ||
      to_char(target_price_brl, 'FM999G999G990D00') || '.' || case when has_demo then ' Inclui dados de demonstração.' else '' end,
      '/produto/' || slug
    from hit returning 1
  ), upd as (
    update public.price_alerts a set last_triggered_at = now(), last_triggered_price_brl = hit.min_price_brl
    from hit where a.id = hit.id returning 1
  )
  select count(*) into n from ins;
  return n;
end $$;
revoke execute on function public.check_price_alerts() from public, anon, authenticated;
grant execute on function public.check_price_alerts() to service_role;
