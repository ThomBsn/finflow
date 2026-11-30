-- Modifier le remboursement d'une dépense au lieu d'en ajouter un second.
--
-- set_reimbursement fixe le montant remboursé depuis l'épargne pour une
-- dépense : les remboursements existants sont annulés (chaque projet est
-- recrédité, le courant débité d'autant), puis un remboursement du nouveau
-- montant est fait depuis le projet choisi (ou en cascade). 0 annule le
-- remboursement.

create function public.set_reimbursement(
  p_expense uuid,
  p_amount numeric,
  p_project_id uuid default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_previous record;
  v_cancelled numeric := 0;
begin
  if v_user is null then
    raise exception 'Non authentifié' using errcode = '42501';
  end if;
  if p_amount is null or p_amount < 0 then
    raise exception 'Montant invalide' using errcode = 'FF004';
  end if;
  if not exists (
    select 1 from public.transactions
    where id = p_expense and user_id = v_user and type = 'depense'
  ) then
    raise exception 'Dépense à rembourser inconnue' using errcode = 'FF004';
  end if;

  -- Annule les remboursements existants ; un projet supprimé depuis est
  -- remplacé par Épargne générale.
  for v_previous in
    delete from public.transactions
    where reimburses_id = p_expense and user_id = v_user and type = 'retrait_epargne'
    returning amount, savings_project_id
  loop
    update public.savings_projects
    set current_amount = current_amount + v_previous.amount
    where user_id = v_user
      and id = coalesce(v_previous.savings_project_id, (
        select id from public.savings_projects where user_id = v_user and is_default
      ));
    v_cancelled := v_cancelled + v_previous.amount;
  end loop;

  update public.accounts set balance = balance + v_cancelled
  where user_id = v_user and type = 'epargne';
  update public.accounts set balance = balance - v_cancelled
  where user_id = v_user and type = 'courant';

  if p_amount > 0 then
    perform public.withdraw_from_savings(p_amount, p_project_id, p_expense);
  end if;
end;
$$;

revoke execute on function public.set_reimbursement(uuid, numeric, uuid) from public, anon;
grant execute on function public.set_reimbursement(uuid, numeric, uuid) to authenticated;
