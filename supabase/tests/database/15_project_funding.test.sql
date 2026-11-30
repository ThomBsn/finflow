-- Hors budget financé par un projet d'épargne.
begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

insert into auth.users (id, email) values ('a1000000-0000-0000-0000-000000000001', 'fund@test.local');
update public.accounts set balance = 350
where user_id = 'a1000000-0000-0000-0000-000000000001' and type = 'courant';
insert into public.savings_projects (user_id, name, percentage, current_amount) values
  ('a1000000-0000-0000-0000-000000000001', 'Voiture', 0, 500),
  ('a1000000-0000-0000-0000-000000000001', 'Vacances', 50, 0);
update public.accounts set balance = 500
where user_id = 'a1000000-0000-0000-0000-000000000001' and type = 'epargne';
insert into public.monthly_settlements (user_id, month, salary, shared_transfer)
values ('a1000000-0000-0000-0000-000000000001', '2026-10-01', 2500, 600);
select set_config('request.jwt.claims',
  '{"sub":"a1000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;

create function pg_temp.saved(p_name text) returns numeric language sql as $$
  select current_amount from public.savings_projects where name = p_name
$$;
create function pg_temp.amounts(p jsonb) returns text language sql as $$
  select format('%s|%s|%s', (p ->> 'total_savings')::numeric(12,2),
    (p ->> 'funded')::numeric(12,2), (p ->> 'courant')::numeric(12,2))
$$;

insert into public.transactions (type, amount, label, category, date) values
  ('depense', 1000, 'Courses', 'Courses', '2026-10-05');
insert into public.transactions (type, amount, label, category, date, hors_budget, funded_by_project_id)
select 'depense', 750, 'Accessoires', 'Loisirs', '2026-10-06', true, id
from public.savings_projects where name = 'Voiture';

select throws_ok(
  $$insert into public.transactions (type, amount, category, funded_by_project_id)
    select 'depense', 10, 'Courses', id from public.savings_projects where name = 'Voiture'$$,
  '23514', null, 'seul un hors budget peut être financé par un projet');
select throws_ok(
  $$update public.transactions set funded_amount = 800 where label = 'Accessoires'$$,
  '23514', null, 'part financée : au plus le montant de la dépense');

select is(
  (select (unsettled_expenses, funded_from_projects, projected_savings)::text from public.current_month_summary),
  '(1750.00,500.00,800.00)', 'épargne prévue : 500 pris sur Voiture (plafonné), 250 de dépassement déduits');
select set_config('test.preview', public.preview_close_month(2500, 600)::text, true);
select is(pg_temp.amounts(current_setting('test.preview')::jsonb), '800.00|500.00|200.00',
  'aperçu : 500 financés par Voiture');
select is(pg_temp.amounts(public.close_month('2026-10-01', 2500, 600)),
  pg_temp.amounts(current_setting('test.preview')::jsonb), 'aperçu = clôture');

select is(pg_temp.saved('Voiture'), 0.00, 'Voiture vidé (500 sur 750)');
select is(pg_temp.saved('Vacances'), 400.00, 'les autres projets reçoivent leur part habituelle');
select is(pg_temp.saved('Épargne générale'), 400.00, 'Épargne générale : le complément');
select is(
  (select balance from public.accounts where type = 'epargne'),
  (select sum(current_amount) from public.savings_projects),
  'invariant : compte épargne = Σ projets');
select is(
  (select (t.amount, t.reimburses_id = d.id)::text from public.transactions t
   join public.transactions d on d.label = 'Accessoires'
   where t.type = 'retrait_epargne'),
  '(500.00,t)', 'financement : retrait relié à la dépense');
select is(
  (select amount from public.settlement_flows where kind = 'funded' and label = 'Voiture'),
  500.00, 'flux : financé par Voiture');
select is(
  (select sum(case side when 'in' then amount else -amount end) from public.settlement_flows),
  0.00, 'flux : entrées = sorties');

select * from finish();
rollback;
