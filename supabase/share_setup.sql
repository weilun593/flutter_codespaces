create table if not exists public.note_shares (
  id uuid primary key default gen_random_uuid(),
  note_id uuid not null references public.notes(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  shared_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default timezone('utc', now()),
  unique (note_id, recipient_id)
);

alter table public.note_shares enable row level security;

drop policy if exists "Recipients can view their shares" on public.note_shares;
create policy "Recipients can view their shares"
on public.note_shares for select to authenticated
using (
  note_shares.recipient_id = auth.uid()
  or note_shares.shared_by = auth.uid()
);

drop function if exists public.share_note_to_email(text, text);
create or replace function public.share_note_to_email(
  share_note_id text,
  recipient_email text
)
returns table (shared_note_id text)
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  _recipient_id uuid;
begin
  if not exists (
    select 1
    from public.notes as n
    where n.id::text = share_note_id
      and n.user_id = auth.uid()
  ) then
    raise exception '筆記不存在或無權限分享';
  end if;

  select u.id
  into _recipient_id
  from auth.users as u
  where lower(coalesce(u.email, '')) =
        lower(trim(recipient_email))
  limit 1;

  if _recipient_id is null then
    raise exception '找不到此 Email 的 Notely 帳號';
  end if;

  if _recipient_id = auth.uid() then
    raise exception '不能把筆記分享給自己';
  end if;

  insert into public.note_shares (note_id, recipient_id, shared_by)
  select n.id, _recipient_id, auth.uid()
  from public.notes as n
  where n.id::text = share_note_id
    and n.user_id = auth.uid()
  on conflict on constraint note_shares_note_id_recipient_id_key do update
  set shared_by = excluded.shared_by;

  return query
  select share_note_id;
end;
$$;

revoke all on function public.share_note_to_email(text, text) from public;
grant execute on function public.share_note_to_email(text, text) to authenticated;

create or replace function public.fetch_visible_notes()
returns table (
  id text,
  user_id text,
  title text,
  content text,
  tag text,
  color text,
  is_pinned boolean,
  created_at timestamptz,
  updated_at timestamptz,
  is_shared boolean
)
language sql
security definer
set search_path = public, auth
stable
as $$
  select
    n.id::text,
    n.user_id::text,
    n.title,
    n.content,
    n.tag,
    n.color,
    n.is_pinned,
    n.created_at,
    n.updated_at,
    (n.user_id <> auth.uid()) as is_shared
  from public.notes as n
  where n.user_id = auth.uid()
     or exists (
       select 1
       from public.note_shares as s
       where s.note_id = n.id
         and s.recipient_id = auth.uid()
     )
  order by n.is_pinned desc, n.updated_at desc;
$$;

revoke all on function public.fetch_visible_notes() from public;
grant execute on function public.fetch_visible_notes() to authenticated;
