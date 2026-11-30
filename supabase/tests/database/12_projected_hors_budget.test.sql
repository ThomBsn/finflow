-- Épargne prévue : un hors budget non financé par un projet la diminue,
-- exactement comme la clôture.
begin;
create extension if not exists pgtap with schema extensions;
select plan(3);

insert into auth.users (id, email) values ('d0000000-0000-0000-0000-000000000001', 'hb@test.local');
update public.accounts set balance = 350
where user_id = 'd0000000-0000-0000-0000-000000000001' and type = 'courant';
insert into public.monthly_settlements (user_id, month, salary, shared_transfer)
values ('d0000000-0000-0000-0000-000000000001', '2026-10-01', 2500, 600);
select set_config('request.jwt.claims',
  '{"sub":"d0000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;

insert into public.transactions (type, amount, label, category, date) values
  ('depense', 1000, 'Courses', 'Courses', '2026-10-05');
insert into public.transactions (type, amount, label, category, date, hors_budget) values
  ('depense', 100, 'Cadeau', 'Loisirs', '2026-10-06', true);

select is(
  (select (unsettled_expenses, funded_from_projects, projected_savings)::text from public.current_month_summary),
  '(1100.00,0.00,950.00)', 'hors budget non financé : déduit de l''épargne prévue');
select is((public.preview_close_month(2500, 600) ->> 'total_savings')::numeric, 950.00,
  'aperçu = épargne prévue');
select is((public.close_month('2026-10-01', 2500, 600) ->> 'total_savings')::numeric, 950.00,
  'clôture = épargne prévue');

select * from finish();
rollback;
