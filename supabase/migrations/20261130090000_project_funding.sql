-- Hors budget financés par un projet d'épargne (ADR 011), à la place des
-- remboursements.
--
-- Une dépense hors budget peut être financée par un projet, pour tout ou
-- partie de son montant (funded_amount, null = en entier). À la clôture, le
-- projet rembourse le courant dans la limite de ce qu'il contient (retrait
-- relié à la dépense, daté de M+1) avant le calcul de l'épargne virée : le
-- coût pèse sur ce projet et pas sur la répartition du mois ; le dépassement
-- reste à la charge de l'épargne du mois. L'épargne prévue redevient exacte :
-- elle ne retire que ce qu'aucun projet ne finance.
--
-- Les remboursements de dépenses non réglées sont convertis : annulés
-- (projet recrédité, courant débité) et remplacés par un financement du même
-- montant depuis le même projet. set_reimbursement disparaît.

alter table public.transactions
  add column funded_by_project_id uuid,
  add column funded_amount numeric(12,2),
  add constraint transactions_funded_by_project_id_user_id_fkey
    foreign key (funded_by_project_id, user_id)
    references public.savings_projects (id, user_id)
    on delete set null (funded_by_project_id),
  add constraint transactions_funded_check
    check (funded_by_project_id is null or (type = 'depense' and hors_budget)),
  add constraint transactions_funded_amount_check
    check (funded_amount is null or (funded_amount > 0 and funded_amount <= amount));

grant insert (funded_by_project_id, funded_amount),
      update (funded_by_project_id, funded_amount)
  on public.transactions to authenticated;

-- ---------------------------------------------------------------------------
-- Conversion des remboursements de dépenses non réglées
-- ---------------------------------------------------------------------------
do $$
declare
  r record;
begin
  for r in
    select d.id, d.user_id, d.amount as expense,
           sum(x.amount) as reimbursed,
           min(x.savings_project_id::text)::uuid as project,
           count(distinct x.savings_project_id) as projects
    from public.transactions d
    join public.transactions x on x.reimburses_id = d.id and x.type = 'retrait_epargne'
    where d.type = 'depense' and d.hors_budget and not d.settled
    group by d.id, d.user_id, d.amount
  loop
    update public.savings_projects p
    set current_amount = p.current_amount + x.amount
    from (
      select savings_project_id, sum(amount) as amount
      from public.transactions
      where reimburses_id = r.id and type = 'retrait_epargne'
      group by savings_project_id
    ) x
    where p.id = x.savings_project_id;
    update public.accounts set balance = balance + r.reimbursed
    where user_id = r.user_id and type = 'epargne';
    update public.accounts set balance = balance - r.reimbursed
    where user_id = r.user_id and type = 'courant';
    delete from public.transactions where reimburses_id = r.id and type = 'retrait_epargne';

    update public.transactions
    set funded_by_project_id = case when r.projects = 1 then r.project end,
        funded_amount = case when r.reimbursed < r.expense then r.reimbursed end
    where id = r.id;
  end loop;
end;
$$;

drop function public.set_reimbursement(uuid, numeric, uuid);

-- ---------------------------------------------------------------------------
-- close_month
-- ---------------------------------------------------------------------------
create or replace function public.close_month(
  p_month date,
  p_salary numeric,
  p_shared_transfer numeric,
  p_special_month boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_next date := (p_month + interval '1 month')::date;
  v_settlement uuid;
  v_courant_id uuid;
  v_courant numeric;
  v_margin numeric;
  v_expenses numeric;
  v_immediate numeric;
  v_savings numeric := 0;
  v_opening numeric;
  v_fund record;
  v_take numeric;
  v_funded numeric := 0;
begin
  if v_user is null then
    raise exception 'Non authentifié' using errcode = '42501';
  end if;
  if p_salary < 0 or p_shared_transfer < 0 then
    raise exception 'Montant invalide' using errcode = 'FF004';
  end if;

  -- Le mois passé en paramètre doit être le mois en cours : un second appel
  -- (double clic) est refusé au lieu de clôturer aussi le mois suivant.
  select id into v_settlement
  from public.monthly_settlements
  where user_id = v_user and month = p_month and status = 'pending'
  for update;
  if not found then
    raise exception 'Le mois % n''est pas en cours', to_char(p_month, 'MM/YYYY')
      using errcode = 'FF001';
  end if;
  if exists (
    select 1 from public.monthly_settlements
    where user_id = v_user and month = v_next
  ) then
    raise exception 'Le mois % existe déjà', to_char(v_next, 'MM/YYYY')
      using errcode = 'FF002';
  end if;

  select id, balance into v_courant_id, v_courant
  from public.accounts
  where user_id = v_user and type = 'courant'
  for update;
  select safety_margin into v_margin
  from public.settings where user_id = v_user;
  v_opening := v_courant;

  -- 1. Transactions de mois de débit M :
  --    a. immédiates (débits, revenus) : déjà passées sur le courant ;
  --       v_immediate est net (dépenses − revenus) ;
  with settled as (
    update public.transactions
    set settled = true, settlement_id = v_settlement, deducted = true
    where user_id = v_user and month = p_month and not settled
      and type in ('depense', 'revenu') and immediate
    returning type, amount
  )
  select coalesce(sum(case when type = 'depense' then amount else -amount end), 0)
  into v_immediate
  from settled;

  --    b. les autres (hors budget et échelonnées comprises, en entier),
  --       nettes des revenus saisis en cours de mois.
  with settled as (
    update public.transactions
    set settled = true, settlement_id = v_settlement, deducted = true
    where user_id = v_user and month = p_month and not settled
      and type in ('depense', 'revenu')
    returning type, amount
  )
  select coalesce(sum(case when type = 'depense' then amount else -amount end), 0)
  into v_expenses
  from settled;
  v_courant := v_courant - v_expenses;

  -- 2. Salaire de M+1.
  if p_salary > 0 then
    insert into public.transactions (user_id, date, type, amount, label, account_id, settled)
    values (v_user, v_next, 'salaire', p_salary, 'Salaire', v_courant_id, true);
    v_courant := v_courant + p_salary;
  end if;

  -- 3. Virement compte commun de M+1 (exclu de total_expenses).
  if p_shared_transfer > 0 then
    insert into public.transactions (user_id, date, type, amount, label, account_id, settled)
    values (v_user, v_next, 'transfert', p_shared_transfer, 'Virement compte commun',
            v_courant_id, true);
    v_courant := v_courant - p_shared_transfer;
  end if;

  -- 3 bis. Hors budget financés par un projet : le projet rembourse le
  --        courant, dans la limite de ce qu'il contient ; le dépassement
  --        reste à la charge de l'épargne du mois.
  for v_fund in
    select t.id, t.funded_by_project_id as project,
           coalesce(t.funded_amount, t.amount) as amount
    from public.transactions t
    where t.settlement_id = v_settlement and t.type = 'depense'
      and t.hors_budget and t.funded_by_project_id is not null
    order by t.date, t.created_at
  loop
    select least(v_fund.amount, current_amount) into v_take
    from public.savings_projects where id = v_fund.project
    for update;
    if v_take > 0 then
      update public.savings_projects
      set current_amount = current_amount - v_take where id = v_fund.project;
      insert into public.transactions (
        user_id, date, type, amount, label, account_id, target_account_id,
        settled, savings_project_id, reimburses_id
      )
      select v_user, v_next, 'retrait_epargne', v_take, p.name, e.id, v_courant_id,
             true, p.id, v_fund.id
      from public.savings_projects p, public.accounts e
      where p.id = v_fund.project and e.user_id = v_user and e.type = 'epargne';
      v_funded := v_funded + v_take;
    end if;
  end loop;
  update public.accounts set balance = balance - v_funded
  where user_id = v_user and type = 'epargne';
  v_courant := v_courant + v_funded;

  update public.accounts set balance = v_courant where id = v_courant_id;

  -- 4. Épargne : tout ce qui dépasse la marge de sécurité.
  if not p_special_month and v_courant > v_margin then
    v_savings := v_courant - v_margin;
    perform private.distribute_savings(v_user, v_savings, 'automatique', null, v_next);
  end if;

  -- Transactions créées par cette clôture (salaire, compte commun,
  -- financements, épargne).
  update public.transactions
  set settlement_id = v_settlement
  where user_id = v_user and settlement_id is null and created_at = now();

  -- 5. Clôture de M, ouverture de M+1.
  update public.monthly_settlements
  set status = 'settled',
      total_expenses = v_expenses + v_immediate,
      total_savings = v_savings,
      special_month = p_special_month,
      opening_balance = v_opening + v_immediate,
      closing_balance = (select balance from public.accounts where id = v_courant_id)
  where id = v_settlement;

  insert into public.monthly_settlements (user_id, month, salary, shared_transfer)
  values (v_user, v_next, p_salary, p_shared_transfer);

  return jsonb_build_object(
    'month', p_month,
    'total_expenses', v_expenses + v_immediate,
    'total_savings', v_savings,
    'funded', v_funded,
    'courant', (select balance from public.accounts where id = v_courant_id)
  );
end;
$$;


-- ---------------------------------------------------------------------------
-- Résumé du mois et aperçu de clôture (colonne hors_budget_pending remplacée
-- par funded_from_projects : vue et aperçu recréés)
-- ---------------------------------------------------------------------------
drop function public.preview_close_month(numeric, numeric, boolean);
drop view public.current_month_summary;

create view public.current_month_summary
with (security_invoker = true)
as
select
  m.user_id,
  m.month,
  c.balance as courant,
  e.balance as epargne,
  u.net as unsettled_expenses,
  s.safety_margin,
  k.salary as suggested_salary,
  k.shared_transfer as suggested_shared_transfer,
  r.remaining as budget_remaining,
  (c.balance + k.salary - k.shared_transfer - u.net + f.funded - s.safety_margin)::numeric(12,2)
    as projected_savings,
  (c.balance + k.salary - k.shared_transfer - u.net + f.funded - s.safety_margin
   - r.remaining)::numeric(12,2)
    as projected_savings_budgets,
  u.immediate as immediate_expenses,
  u.hors_budget as hors_budget_expenses,
  f.funded as funded_from_projects
from public.monthly_settlements m
join public.accounts c on c.user_id = m.user_id and c.type = 'courant'
join public.accounts e on e.user_id = m.user_id and e.type = 'epargne'
join public.settings s on s.user_id = m.user_id
cross join lateral (
  select
    coalesce(nullif(s.default_salary, 0), m.salary)::numeric(12,2) as salary,
    coalesce(nullif(s.default_shared_transfer, 0), m.shared_transfer)::numeric(12,2)
      as shared_transfer
) k
cross join lateral (
  select
    coalesce(sum(case when t.type = 'depense' then t.amount else -t.amount end)
             filter (where not t.immediate), 0)::numeric(12,2) as net,
    coalesce(sum(case when t.type = 'depense' then t.amount else -t.amount end)
             filter (where t.immediate), 0)::numeric(12,2) as immediate,
    coalesce(sum(case when t.type = 'depense' then t.amount else -t.amount end)
             filter (where t.hors_budget), 0)::numeric(12,2) as hors_budget
  from public.transactions t
  where t.user_id = m.user_id
    and t.month = m.month
    and not t.settled
    and t.type in ('depense', 'revenu')
) u
cross join lateral (
  -- Hors budget financés par les projets, plafonnés à ce que chacun contient.
  select coalesce(sum(least(x.amount, p.current_amount)), 0)::numeric(12,2) as funded
  from (
    select t.funded_by_project_id as project, sum(coalesce(t.funded_amount, t.amount)) as amount
    from public.transactions t
    where t.user_id = m.user_id
      and t.month = m.month
      and not t.settled
      and t.type = 'depense'
      and t.hors_budget
      and t.funded_by_project_id is not null
    group by t.funded_by_project_id
  ) x
  join public.savings_projects p on p.id = x.project
) f
cross join lateral (
  select coalesce(sum(greatest(b.remaining, b.reserved, 0)), 0)::numeric(12,2) as remaining
  from public.budget_status_current_month b
  where b.user_id = m.user_id and not b.hors_budget
) r
where m.status = 'pending';

revoke all on public.current_month_summary from anon;
grant select on public.current_month_summary to authenticated;

-- Mêmes formules que close_month (le test 15 vérifie la concordance).
create function public.preview_close_month(
  p_salary numeric,
  p_shared_transfer numeric,
  p_special_month boolean default false
)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  v_summary public.current_month_summary;
  v_courant numeric;
  v_savings numeric := 0;
begin
  select * into v_summary from public.current_month_summary;
  if not found then
    raise exception 'Aucun mois en cours' using errcode = 'FF001';
  end if;

  v_courant := v_summary.courant - v_summary.unsettled_expenses
             + coalesce(p_salary, 0) - coalesce(p_shared_transfer, 0)
             + v_summary.funded_from_projects;
  if not p_special_month and v_courant > v_summary.safety_margin then
    v_savings := v_courant - v_summary.safety_margin;
  end if;

  return jsonb_build_object(
    'month', v_summary.month,
    'total_expenses', v_summary.unsettled_expenses + v_summary.immediate_expenses,
    'total_savings', v_savings,
    'funded', v_summary.funded_from_projects,
    'courant', v_courant - v_savings
  );
end;
$$;

revoke execute on function public.preview_close_month(numeric, numeric, boolean) from public, anon;
grant execute on function public.preview_close_month(numeric, numeric, boolean) to authenticated;

-- ---------------------------------------------------------------------------
-- Flux : financement par projet en entrée
-- ---------------------------------------------------------------------------
create or replace view public.settlement_flows
with (security_invoker = true)
as
select s.id as settlement_id, s.user_id, s.month, f.side, f.kind, f.label,
       f.amount::numeric(12,2) as amount
from public.monthly_settlements s
cross join lateral (
  select 'in' as side, 'opening' as kind, 'Solde de départ' as label,
         greatest(s.opening_balance, 0) as amount
  union all
  select 'in', 'salary', 'Salaire', coalesce(sum(t.amount), 0)
  from public.transactions t
  where t.settlement_id = s.id and t.type = 'salaire'
  union all
  select 'in', 'income', 'Autres revenus', coalesce(sum(t.amount), 0)
  from public.transactions t
  where t.settlement_id = s.id and t.type = 'revenu' and t.month <= s.month and t.deducted
  union all
  select 'in', 'funded', coalesce(p.name, 'Épargne'), sum(t.amount)
  from public.transactions t
  left join public.savings_projects p on p.id = t.savings_project_id
  where t.settlement_id = s.id and t.type = 'retrait_epargne'
    and t.reimburses_id is not null
  group by p.name
  union all
  select 'in', 'overdraft', 'Découvert', greatest(-s.closing_balance, 0)
  union all
  select 'out', 'expense', coalesce(t.category, 'Sans catégorie'), sum(t.amount)
  from public.transactions t
  where t.settlement_id = s.id and t.type = 'depense' and t.month <= s.month and t.deducted
  group by t.category
  union all
  select 'out', 'shared', 'Compte commun', coalesce(sum(t.amount), 0)
  from public.transactions t
  where t.settlement_id = s.id and t.type = 'transfert'
  union all
  select 'out', 'savings', coalesce(p.name, 'Épargne'), sum(t.amount)
  from public.transactions t
  left join public.savings_projects p on p.id = t.savings_project_id
  where t.settlement_id = s.id and t.type = 'transfert_epargne'
  group by p.name
  union all
  select 'out', 'remaining', 'Courant restant', greatest(s.closing_balance, 0)
  union all
  select 'out', 'opening_overdraft', 'Découvert comblé',
         greatest(-s.opening_balance, 0)
) f
where s.status = 'settled'
  and s.opening_balance is not null
  and f.amount > 0;
