begin;

create table if not exists public.ab_social_privacy (
  profile_id uuid primary key references public.profiles(id) on delete cascade,
  show_reposts boolean not null default true,
  updated_at timestamptz not null default now()
);

create table if not exists public.ab_post_media (
  id uuid primary key default gen_random_uuid(),
  post_id text not null,
  owner_id uuid not null references public.profiles(id) on delete cascade,
  storage_path text not null unique,
  preview_path text,
  mime_type text not null check (mime_type in ('image/jpeg','image/png','image/webp')),
  byte_size integer not null check (byte_size between 1 and 8388608),
  position smallint not null check (position between 0 and 9),
  created_at timestamptz not null default now(),
  unique(post_id, position)
);
alter table public.ab_post_media add column if not exists preview_path text;
create index if not exists ab_post_media_post_idx on public.ab_post_media(post_id, position);

create table if not exists public.ab_post_likes (
  post_id text not null,
  actor_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key(post_id, actor_id)
);
create index if not exists ab_post_likes_actor_idx on public.ab_post_likes(actor_id, created_at desc);

create table if not exists public.ab_post_reposts (
  id uuid primary key default gen_random_uuid(),
  post_id text not null,
  actor_id uuid not null references public.profiles(id) on delete cascade,
  quote text not null default '' check (char_length(quote) <= 1000),
  created_at timestamptz not null default now(),
  unique(post_id, actor_id)
);
create index if not exists ab_post_reposts_actor_idx on public.ab_post_reposts(actor_id, created_at desc);

create table if not exists public.ab_post_bookmarks (
  post_id text not null,
  actor_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key(post_id, actor_id)
);

create table if not exists public.ab_post_comments (
  id uuid primary key default gen_random_uuid(),
  post_id text not null,
  actor_id uuid not null references public.profiles(id) on delete cascade,
  parent_id uuid references public.ab_post_comments(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now()
);
create index if not exists ab_post_comments_post_idx on public.ab_post_comments(post_id, created_at);

insert into public.ab_social_privacy(profile_id) select id from public.profiles on conflict do nothing;

alter table public.ab_social_privacy enable row level security;
alter table public.ab_post_media enable row level security;
alter table public.ab_post_likes enable row level security;
alter table public.ab_post_reposts enable row level security;
alter table public.ab_post_bookmarks enable row level security;
alter table public.ab_post_comments enable row level security;

drop policy if exists ab_social_privacy_read on public.ab_social_privacy;
create policy ab_social_privacy_read on public.ab_social_privacy for select to authenticated using (profile_id = auth.uid());
drop policy if exists ab_social_privacy_write on public.ab_social_privacy;
create policy ab_social_privacy_write on public.ab_social_privacy for all to authenticated using (profile_id = auth.uid()) with check (profile_id = auth.uid());

drop policy if exists ab_post_media_read on public.ab_post_media;
create policy ab_post_media_read on public.ab_post_media for select to authenticated using (true);
drop policy if exists ab_post_media_insert on public.ab_post_media;
create policy ab_post_media_insert on public.ab_post_media for insert to authenticated with check (owner_id = auth.uid());
drop policy if exists ab_post_media_delete on public.ab_post_media;
create policy ab_post_media_delete on public.ab_post_media for delete to authenticated using (owner_id = auth.uid());

drop policy if exists ab_post_likes_read on public.ab_post_likes;
create policy ab_post_likes_read on public.ab_post_likes for select to authenticated using (true);
drop policy if exists ab_post_likes_insert on public.ab_post_likes;
create policy ab_post_likes_insert on public.ab_post_likes for insert to authenticated with check (actor_id = auth.uid());
drop policy if exists ab_post_likes_delete on public.ab_post_likes;
create policy ab_post_likes_delete on public.ab_post_likes for delete to authenticated using (actor_id = auth.uid());

create or replace function public.ab_can_view_reposts(p_profile_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_profile_id = auth.uid() or coalesce((select show_reposts from public.ab_social_privacy where profile_id=p_profile_id), true);
$$;
revoke all on function public.ab_can_view_reposts(uuid) from public;
grant execute on function public.ab_can_view_reposts(uuid) to authenticated;

drop policy if exists ab_post_reposts_read on public.ab_post_reposts;
create policy ab_post_reposts_read on public.ab_post_reposts for select to authenticated using (public.ab_can_view_reposts(actor_id));
drop policy if exists ab_post_reposts_insert on public.ab_post_reposts;
create policy ab_post_reposts_insert on public.ab_post_reposts for insert to authenticated with check (actor_id = auth.uid());
drop policy if exists ab_post_reposts_delete on public.ab_post_reposts;
create policy ab_post_reposts_delete on public.ab_post_reposts for delete to authenticated using (actor_id = auth.uid());

drop policy if exists ab_post_bookmarks_read on public.ab_post_bookmarks;
create policy ab_post_bookmarks_read on public.ab_post_bookmarks for select to authenticated using (actor_id = auth.uid());
drop policy if exists ab_post_bookmarks_write on public.ab_post_bookmarks;
create policy ab_post_bookmarks_write on public.ab_post_bookmarks for all to authenticated using (actor_id = auth.uid()) with check (actor_id = auth.uid());

drop policy if exists ab_post_comments_read on public.ab_post_comments;
create policy ab_post_comments_read on public.ab_post_comments for select to authenticated using (true);
drop policy if exists ab_post_comments_insert on public.ab_post_comments;
create policy ab_post_comments_insert on public.ab_post_comments for insert to authenticated with check (actor_id = auth.uid());
drop policy if exists ab_post_comments_delete on public.ab_post_comments;
create policy ab_post_comments_delete on public.ab_post_comments for delete to authenticated using (actor_id = auth.uid());

-- Atomic toggles: primary/unique keys are the final anti-duplicate guarantee.
create or replace function public.ab_toggle_post_like(p_post_id text)
returns boolean language plpgsql security invoker set search_path = public as $$
declare removed integer;
begin
  delete from public.ab_post_likes where post_id = p_post_id and actor_id = auth.uid();
  get diagnostics removed = row_count;
  if removed > 0 then return false; end if;
  insert into public.ab_post_likes(post_id, actor_id) values(p_post_id, auth.uid()) on conflict do nothing;
  return exists(select 1 from public.ab_post_likes where post_id=p_post_id and actor_id=auth.uid());
end; $$;

create or replace function public.ab_toggle_post_repost(p_post_id text, p_quote text default '')
returns boolean language plpgsql security invoker set search_path = public as $$
declare removed integer;
begin
  delete from public.ab_post_reposts where post_id=p_post_id and actor_id=auth.uid();
  get diagnostics removed = row_count;
  if removed > 0 then return false; end if;
  insert into public.ab_post_reposts(post_id, actor_id, quote) values(p_post_id, auth.uid(), left(coalesce(p_quote,''),1000)) on conflict do nothing;
  return exists(select 1 from public.ab_post_reposts where post_id=p_post_id and actor_id=auth.uid());
end; $$;

create or replace function public.ab_get_post_counts(p_post_ids text[])
returns table(post_id text, like_count bigint, repost_count bigint)
language sql stable security invoker set search_path = public as $$
  select ids.post_id, coalesce(l.cnt,0), coalesce(r.cnt,0)
  from unnest(coalesce(p_post_ids,'{}'::text[])) as ids(post_id)
  left join (select post_id,count(*) cnt from public.ab_post_likes where post_id=any(coalesce(p_post_ids,'{}'::text[])) group by post_id) l using(post_id)
  left join (select post_id,count(*) cnt from public.ab_post_reposts where post_id=any(coalesce(p_post_ids,'{}'::text[])) group by post_id) r using(post_id);
$$;

create or replace function public.ab_set_repost_visibility(p_visible boolean)
returns boolean language plpgsql security invoker set search_path = public as $$
begin
  insert into public.ab_social_privacy(profile_id,show_reposts,updated_at) values(auth.uid(),p_visible,now())
  on conflict(profile_id) do update set show_reposts=excluded.show_reposts,updated_at=now();
  return p_visible;
end; $$;

create or replace function public.ab_get_profile_reposts(p_profile_id uuid)
returns table(id uuid, post_id text, actor_id uuid, quote text, created_at timestamptz)
language plpgsql security definer set search_path = public as $$
declare allowed boolean;
begin
  select (p_profile_id=auth.uid()) or coalesce(s.show_reposts,true) into allowed
  from (select 1) x left join public.ab_social_privacy s on s.profile_id=p_profile_id;
  if not coalesce(allowed,false) then return; end if;
  return query select r.id,r.post_id,r.actor_id,r.quote,r.created_at from public.ab_post_reposts r
    where r.actor_id=p_profile_id order by r.created_at desc limit 100;
end; $$;
revoke all on function public.ab_get_profile_reposts(uuid) from public;
grant execute on function public.ab_get_profile_reposts(uuid) to authenticated;
grant execute on function public.ab_toggle_post_like(text) to authenticated;
grant execute on function public.ab_toggle_post_repost(text,text) to authenticated;
grant execute on function public.ab_set_repost_visibility(boolean) to authenticated;
revoke all on function public.ab_get_post_counts(text[]) from public;
grant execute on function public.ab_get_post_counts(text[]) to authenticated;

grant select,insert,delete on public.ab_post_media,public.ab_post_likes,public.ab_post_reposts,public.ab_post_comments to authenticated;
grant select,insert,update,delete on public.ab_post_bookmarks,public.ab_social_privacy to authenticated;

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('post-media','post-media',false,8388608,array['image/jpeg','image/png','image/webp'])
on conflict(id) do update set public=false,file_size_limit=8388608,allowed_mime_types=excluded.allowed_mime_types;
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('message-audio','message-audio',false,10485760,array['audio/webm','audio/ogg','audio/mp4','audio/mpeg','audio/wav'])
on conflict(id) do update set public=false,file_size_limit=10485760,allowed_mime_types=excluded.allowed_mime_types;

drop policy if exists ab_post_media_storage_read on storage.objects;
create policy ab_post_media_storage_read on storage.objects for select to authenticated using(bucket_id='post-media');
drop policy if exists ab_post_media_storage_insert on storage.objects;
create policy ab_post_media_storage_insert on storage.objects for insert to authenticated with check(bucket_id='post-media' and (storage.foldername(name))[1]=auth.uid()::text);
drop policy if exists ab_post_media_storage_delete on storage.objects;
create policy ab_post_media_storage_delete on storage.objects for delete to authenticated using(bucket_id='post-media' and (storage.foldername(name))[1]=auth.uid()::text);
drop policy if exists ab_message_audio_read on storage.objects;
create policy ab_message_audio_read on storage.objects for select to authenticated using(
  bucket_id='message-audio' and (
    (storage.foldername(name))[1]=auth.uid()::text or exists(
      select 1 from public.messages m where m.content like '%[[ABVOICEPATH:%' and m.content like '%' || name || '%'
      and (m.sender_id=auth.uid() or m.receiver_id=auth.uid())
    )
  )
);
drop policy if exists ab_message_audio_insert on storage.objects;
create policy ab_message_audio_insert on storage.objects for insert to authenticated with check(bucket_id='message-audio' and (storage.foldername(name))[1]=auth.uid()::text);
drop policy if exists ab_message_audio_delete on storage.objects;
create policy ab_message_audio_delete on storage.objects for delete to authenticated using(bucket_id='message-audio' and (storage.foldername(name))[1]=auth.uid()::text);

commit;
